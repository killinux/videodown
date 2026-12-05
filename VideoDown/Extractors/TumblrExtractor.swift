import Foundation

/// Caches the public API token scraped from tumblr.com's web client.
actor TumblrTokenCache {
    static let shared = TumblrTokenCache()
    private var token: String?

    func get() -> String? { token }
    func set(_ value: String?) { token = value }
}

/// Extracts videos from Tumblr posts via the web client's API, falling back to scraping the post page.
struct TumblrExtractor: Extractor {
    let platform = SourcePlatform.tumblr

    func canHandle(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "tumblr.com" || host.hasSuffix(".tumblr.com") || host == "tmblr.co"
    }

    func isSiteURL(_ url: URL) -> Bool {
        canHandle(url)
    }

    static func postReference(from url: URL) -> (blog: String, id: String)? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path
        if ["tumblr.com", "www.tumblr.com", "m.tumblr.com"].contains(host) {
            if let match = path.firstMatch(#"^/(?:blog/view/|dashboard/blog/)?([A-Za-z0-9_.-]+)/(\d+)(?:/|$)"#) {
                return (match[1], match[2])
            }
            return nil
        }
        if host.hasSuffix(".tumblr.com"), host != "at.tumblr.com", host != "embed.tumblr.com" {
            let blog = String(host.dropLast(".tumblr.com".count))
            if let match = path.firstMatch(#"^/(?:post|image)/(\d+)(?:/|$)"#) {
                return (blog, match[1])
            }
        }
        return nil
    }

    func extract(_ url: URL, client: HTTPClient) async throws -> [MediaItem] {
        var url = url
        if Self.postReference(from: url) == nil {
            url = await client.finalURL(for: url) // at.tumblr.com / tmblr.co share links
        }
        guard let reference = Self.postReference(from: url) else { throw ExtractorError.unsupportedPage("Tumblr") }

        let apiError: Error
        do {
            let token = try await Self.apiToken(client: client)
            return try await viaAPI(reference: reference, token: token, sourceURL: url, client: client)
        } catch let error as ExtractorError {
            switch error {
            case .externalVideo, .noVideo, .notFound:
                throw error
            default:
                apiError = error
            }
        } catch {
            apiError = error
        }
        do {
            return try await viaPage(reference: reference, sourceURL: url, client: client)
        } catch {
            throw apiError
        }
    }

    // MARK: - API

    static func apiToken(client: HTTPClient) async throws -> String {
        if let cached = await TumblrTokenCache.shared.get() { return cached }
        let (html, _) = try await client.text(URL(string: "https://www.tumblr.com/login")!)
        guard let token = html.firstMatch(#""API_TOKEN":\s*"([A-Za-z0-9]+)""#)?[1] else {
            throw ExtractorError.parsing("Tumblr API token")
        }
        await TumblrTokenCache.shared.set(token)
        return token
    }

    private func viaAPI(reference: (blog: String, id: String), token: String, sourceURL: URL, client: HTTPClient) async throws -> [MediaItem] {
        var components = URLComponents(string: "https://www.tumblr.com/api/v2/blog/\(reference.blog)/posts/\(reference.id)/permalink")!
        components.queryItems = [URLQueryItem(name: "reblog_info", value: "true")]
        let (json, response) = try await client.json(components.url!, headers: ["Authorization": "Bearer \(token)", "Accept": "application/json"])
        switch response.statusCode {
        case 200:
            break
        case 401, 403:
            await TumblrTokenCache.shared.set(nil)
            throw ExtractorError.loginRequired
        case 404:
            throw ExtractorError.notFound
        default:
            throw ExtractorError.upstream("Tumblr returned HTTP \(response.statusCode).")
        }

        let elements = json.response.timeline.elements.array
        guard let post = elements.first(where: { ($0.object_type.string ?? $0.objectType.string) == "post" }) ?? elements.first else {
            throw ExtractorError.notFound
        }
        let blogName = post.blog_name.string ?? post.blogName.string ?? reference.blog
        var blocks = post.content.array
        for trail in post.trail.array {
            blocks += trail.content.array
        }
        let title = Self.title(summary: post.summary.string, blocks: blocks, blog: blogName)

        var items: [MediaItem] = []
        var seen: Set<URL> = []
        var external: URL?
        for block in blocks where block.type.string == "video" {
            let provider = block.provider.string ?? "tumblr"
            let mediaURL = block.media.url.urlValue ?? (provider == "tumblr" ? block.url.urlValue : nil)
            guard let mediaURL else {
                if external == nil { external = block.url.urlValue }
                continue
            }
            guard !seen.contains(mediaURL) else { continue }
            seen.insert(mediaURL)
            items.append(Self.item(reference: reference, index: items.count, mediaURL: mediaURL, title: title, blog: blogName,
                                   width: block.media.width.int, height: block.media.height.int,
                                   poster: block.poster[0].url.urlValue, sourceURL: sourceURL))
        }
        // Legacy video posts expose a flat video_url.
        if items.isEmpty, let legacy = post.video_url.urlValue {
            items.append(Self.item(reference: reference, index: 0, mediaURL: legacy, title: title, blog: blogName,
                                   width: nil, height: nil, poster: post.thumbnail_url.urlValue, sourceURL: sourceURL))
        }
        if items.isEmpty, let external {
            throw ExtractorError.externalVideo(external)
        }
        guard !items.isEmpty else { throw ExtractorError.noVideo }
        if items.count > 1 {
            items = items.enumerated().map { index, item in
                var copy = item
                copy.title = "\(item.title) (\(index + 1))"
                return copy
            }
        }
        return items
    }

    // MARK: - Page scrape fallback

    private func viaPage(reference: (blog: String, id: String), sourceURL: URL, client: HTTPClient) async throws -> [MediaItem] {
        let url = URL(string: "https://www.tumblr.com/\(reference.blog)/\(reference.id)")!
        let (html, response) = try await client.text(url)
        guard response.statusCode == 200 else {
            throw ExtractorError.upstream("Tumblr returned HTTP \(response.statusCode).")
        }
        let pattern = #"https?:(?:\\/\\/|//)(?:va|\d+)\.media\.tumblr\.com(?:\\/|/)[^"'\\<>\s]+?\.(?:mp4|mov)"#
        var urls: [URL] = []
        for match in html.allMatches(pattern) {
            guard let url = URL(string: match[0].replacingOccurrences(of: "\\/", with: "/")), !urls.contains(url) else { continue }
            urls.append(url)
        }
        guard !urls.isEmpty else { throw ExtractorError.noVideo }

        let pageTitle = html.firstMatch(#"<meta property="og:title" content="([^"]*)""#)?[1].htmlUnescaped
        let poster = html.firstMatch(#"<meta property="og:image" content="([^"]*)""#)?[1].htmlUnescaped
        let title = pageTitle?.isEmpty == false ? pageTitle!.truncated(to: 80) : "Tumblr video by \(reference.blog)"
        return urls.enumerated().map { index, mediaURL in
            Self.item(reference: reference, index: index, mediaURL: mediaURL,
                      title: urls.count > 1 ? "\(title) (\(index + 1))" : title, blog: reference.blog,
                      width: nil, height: nil, poster: poster.flatMap(URL.init(string:)), sourceURL: sourceURL)
        }
    }

    // MARK: - Helpers

    private static func item(reference: (blog: String, id: String), index: Int, mediaURL: URL, title: String, blog: String,
                             width: Int?, height: Int?, poster: URL?, sourceURL: URL) -> MediaItem {
        let ext = mediaURL.pathExtension.isEmpty ? "mp4" : mediaURL.pathExtension.lowercased()
        var label = ext.uppercased()
        if let width, let height { label = "\(width)×\(height)" }
        let format = MediaFormat(id: "tumblr-\(reference.id)-\(index)", label: label, url: mediaURL, fileExtension: ext, width: width, height: height)
        return MediaItem(
            id: "tumblr-\(reference.id)-\(index)",
            platform: .tumblr,
            sourceURL: sourceURL,
            title: title,
            author: blog,
            thumbnailURL: poster,
            duration: nil,
            formats: [format]
        )
    }

    private static func title(summary: String?, blocks: [JSON], blog: String) -> String {
        let firstLine = summary?.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        if let firstLine, !firstLine.isEmpty { return firstLine.truncated(to: 80) }
        if let text = blocks.first(where: { $0.type.string == "text" })?.text.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return text.truncated(to: 80)
        }
        return "Tumblr video by \(blog)"
    }
}
