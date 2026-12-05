import Foundation

/// Instagram login state. Guest endpoints are rate-limited per IP address; with a logged-in
/// session the limits apply per account and private posts the account can see also work.
enum InstagramSession {
    static let homeURL = URL(string: "https://www.instagram.com/")!

    static var isLoggedIn: Bool {
        HTTPCookieStorage.shared.cookies(for: homeURL)?.contains { $0.name == "sessionid" && !$0.value.isEmpty } ?? false
    }

    @MainActor
    static func logOut() async {
        await CookieSync.clearCookies(matchingHost: "instagram.com")
    }
}

/// Extracts videos from Instagram posts and reels.
///
/// Strategies, in order:
/// 1. With a logged-in session: the web app's `api/v1/media/{id}/info/` endpoint (all renditions, private posts).
/// 2. The public embed page, which is server-rendered when requested like an iframe and inlines the post data.
/// 3. The post page itself, which sometimes inlines the post data for guests.
/// 4. The GraphQL endpoints, which Instagram rate-limits per IP for guests.
struct InstagramExtractor: Extractor {
    let platform = SourcePlatform.instagram

    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    private static let hosts: Set<String> = ["instagram.com", "www.instagram.com", "m.instagram.com", "instagr.am", "www.instagr.am"]
    private static let appID = "936619743392459"
    private static let friendlyName = "PolarisPostActionLoadPostQueryQuery"
    private static let docIDs = ["8845758582119845", "10015901848480474"]

    func canHandle(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), Self.hosts.contains(host) else { return false }
        return Self.shortcode(from: url) != nil || url.path.hasPrefix("/share/")
    }

    func isSiteURL(_ url: URL) -> Bool {
        url.host.map { Self.hosts.contains($0.lowercased()) } ?? false
    }

    static func shortcode(from url: URL) -> String? {
        url.path.firstMatch(#"/(?:p|reel|reels|tv)/([A-Za-z0-9_-]{5,})"#)?[1]
    }

    /// Instagram media IDs are the shortcode read as a base-64 number.
    static func mediaID(fromShortcode code: String) -> String? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        var value: UInt64 = 0
        for character in code.prefix(11) {
            guard let digit = alphabet.firstIndex(of: character) else { return nil }
            let (shifted, overflow1) = value.multipliedReportingOverflow(by: 64)
            let (sum, overflow2) = shifted.addingReportingOverflow(UInt64(digit))
            guard !overflow1, !overflow2 else { return nil }
            value = sum
        }
        return String(value)
    }

    func extract(_ url: URL, client: HTTPClient) async throws -> [MediaItem] {
        var url = url
        if url.path.hasPrefix("/share/") {
            url = await client.finalURL(for: url)
        }
        guard let code = Self.shortcode(from: url) else { throw ExtractorError.unsupportedPage("Instagram") }
        let canonical = URL(string: "https://www.instagram.com/p/\(code)/")!
        var errors: [ExtractorError] = []

        /// Runs one strategy; definitive answers end the search, other failures are recorded.
        func attempt(_ strategy: () async throws -> [MediaItem]) async throws -> [MediaItem]? {
            do {
                return try await strategy()
            } catch let error as ExtractorError {
                if error == .noVideo || error == .notFound { throw error }
                errors.append(error)
            } catch {
                errors.append(.upstream(error.localizedDescription))
            }
            return nil
        }

        if InstagramSession.isLoggedIn,
           let items = try await attempt({ try await mediaInfo(code: code, sourceURL: url, client: client) }) {
            return items
        }
        if let items = try await attempt({ try await embed(code: code, sourceURL: url, client: client) }) {
            return items
        }

        // The post page doubles as the source of the LSD / CSRF tokens the GraphQL endpoints expect.
        let pageHTML = (try? await client.text(canonical, headers: ["User-Agent": Self.mobileUserAgent]))?.0
        if let pageHTML, let items = try await attempt({ try Self.itemsFromPostPage(pageHTML, code: code, sourceURL: url) }) {
            return items
        }
        let lsd = pageHTML?.firstMatch(#""LSD",\[\],\{"token":"([^"]+)""#)?[1] ?? Self.randomToken()
        let csrf = client.cookieValue(named: "csrftoken", for: canonical) ?? ""

        var rateLimited = false
        for docID in Self.docIDs where !rateLimited {
            if let items = try await attempt({
                let media = try await webGraphQL(code: code, docID: docID, lsd: lsd, csrf: csrf, referer: canonical, client: client)
                return try Self.items(from: media, code: code, sourceURL: url)
            }) {
                return items
            }
            if case .rateLimited = errors.last { rateLimited = true }
        }
        if !rateLimited, let items = try await attempt({
            let media = try await legacyGraphQL(code: code, csrf: csrf, referer: canonical, client: client)
            return try Self.items(from: media, code: code, sourceURL: url)
        }) {
            return items
        }

        if errors.contains(.probablyNoVideo) { throw ExtractorError.noVideo }
        if let rateLimit = errors.first(where: { if case .rateLimited = $0 { return true }; return false }) { throw rateLimit }
        if errors.contains(.loginRequired) { throw ExtractorError.loginRequired }
        throw errors.first ?? ExtractorError.noVideo
    }

    // MARK: - Logged-in API

    private func mediaInfo(code: String, sourceURL: URL, client: HTTPClient) async throws -> [MediaItem] {
        guard let mediaID = Self.mediaID(fromShortcode: code) else { throw ExtractorError.parsing("shortcode") }
        let url = URL(string: "https://www.instagram.com/api/v1/media/\(mediaID)/info/")!
        let headers = [
            "X-IG-App-ID": Self.appID,
            "X-CSRFToken": client.cookieValue(named: "csrftoken", for: url) ?? "",
            "X-Requested-With": "XMLHttpRequest",
            "X-ASBD-ID": "129477",
            "X-IG-WWW-Claim": "0",
            "Referer": "https://www.instagram.com/p/\(code)/",
            "Accept": "*/*",
        ]
        let (data, response) = try await client.data(url, headers: headers)
        guard response.statusCode == 200, let json = try? JSON(data: data) else {
            switch response.statusCode {
            case 404: throw ExtractorError.notFound
            case 401, 403: throw ExtractorError.loginRequired
            default: throw ExtractorError.upstream("Instagram returned HTTP \(response.statusCode).")
            }
        }
        let item = json.items[0]
        guard item.exists else { throw ExtractorError.notFound }
        return try Self.items(fromAppMedia: item, code: code, sourceURL: sourceURL)
    }

    private static func items(fromAppMedia media: JSON, code: String, sourceURL: URL) throws -> [MediaItem] {
        let author = media.user.username.string
        let title = Self.title(caption: media.caption.text.string, author: author)
        let nodes = media.carousel_media.array.isEmpty ? [media] : media.carousel_media.array
        let videoNodes = nodes.filter { $0.media_type.int == 2 && !$0.video_versions.array.isEmpty }
        guard !videoNodes.isEmpty else { throw ExtractorError.noVideo }

        return videoNodes.enumerated().compactMap { index, node -> MediaItem? in
            var seen: Set<String> = []
            let formats = node.video_versions.array.compactMap { version -> MediaFormat? in
                guard let url = version.url.urlValue else { return nil }
                let width = version.width.int ?? 0, height = version.height.int ?? 0
                let key = "\(width)x\(height)"
                guard !seen.contains(key) else { return nil }
                seen.insert(key)
                return MediaFormat(id: "ig-\(code)-\(index)-\(key)", label: "\(width)×\(height)", url: url, width: width, height: height)
            }.sorted { ($0.height ?? 0) > ($1.height ?? 0) }
            guard !formats.isEmpty else { return nil }
            return MediaItem(
                id: "instagram-\(code)-\(index)",
                platform: .instagram,
                sourceURL: sourceURL,
                title: videoNodes.count > 1 ? "\(title) (\(index + 1))" : title,
                author: author.map { "@\($0)" },
                thumbnailURL: node.image_versions2.candidates[0].url.urlValue,
                duration: node.video_duration.double,
                formats: formats
            )
        }
    }

    // MARK: - Embed page

    private func embed(code: String, sourceURL: URL, client: HTTPClient) async throws -> [MediaItem] {
        let url = URL(string: "https://www.instagram.com/p/\(code)/embed/captioned/")!
        // Requested the way a browser loads an embed iframe, Instagram renders the post server-side.
        let headers = [
            "User-Agent": Self.mobileUserAgent,
            "Referer": "https://www.google.com/",
            "Sec-Fetch-Dest": "iframe",
            "Sec-Fetch-Mode": "navigate",
            "Sec-Fetch-Site": "cross-site",
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        ]
        let (html, response) = try await client.text(url, headers: headers)
        guard response.statusCode == 200 else {
            throw ExtractorError.upstream("Instagram embed page returned HTTP \(response.statusCode).")
        }
        return try Self.itemsFromEmbedHTML(html, code: code, sourceURL: sourceURL)
    }

    static func itemsFromEmbedHTML(_ html: String, code: String, sourceURL: URL) throws -> [MediaItem] {
        if html.contains("EmbedIsBroken") { throw ExtractorError.notFound }

        // Image posts embed without the JSON context: Instagram only inlines it for video ("rich") embeds.
        if html.contains("\"contextJSON\":null"), html.contains("\"isSidecar\":false"), html.contains("EmbeddedMediaImage"), !html.contains("<video") {
            throw ExtractorError.probablyNoVideo
        }
        if let raw = html.firstMatch(#""contextJSON":"((?:[^"\\]|\\.)*)""#)?[1],
           let context = try? JSON(data: Data(raw.jsonStringUnescaped.utf8)) {
            let media = context.gql_data.shortcode_media
            if media.exists {
                if media.is_video.bool == false, media.edge_sidecar_to_children.edges.array.isEmpty {
                    throw ExtractorError.noVideo
                }
                if let items = try? Self.items(from: media, code: code, sourceURL: sourceURL) {
                    return items
                }
                // The post is a video but the embed withholds its URL (e.g. copyright-blocked); other strategies may still work.
                throw ExtractorError.upstream("Instagram withholds this video from embeds.")
            }
        }
        if let raw = html.firstMatch(#""video_url":"((?:\\.|[^"\\])*)""#)?[1], let videoURL = URL(string: raw.jsonStringUnescaped) {
            return [Self.singleItem(code: code, sourceURL: sourceURL, videoURL: videoURL, html: html)]
        }
        if let src = html.firstMatch(#"<video[^>]+src="([^"]+)""#)?[1], let videoURL = URL(string: src.htmlUnescaped) {
            return [Self.singleItem(code: code, sourceURL: sourceURL, videoURL: videoURL, html: html)]
        }
        throw ExtractorError.upstream("Instagram did not include the post data in the embed page.")
    }

    private static func singleItem(code: String, sourceURL: URL, videoURL: URL, html: String) -> MediaItem {
        let author = html.firstMatch(#""username":"([^"]+)""#)?[1]
            ?? html.firstMatch(#"class="UsernameText"[^>]*>([^<]+)<"#)?[1]
        let thumbnail = html.firstMatch(#""display_url":"((?:\\.|[^"\\])*)""#)?[1].jsonStringUnescaped
        return MediaItem(
            id: "instagram-\(code)-0",
            platform: .instagram,
            sourceURL: sourceURL,
            title: title(caption: nil, author: author),
            author: author.map { "@\($0)" },
            thumbnailURL: thumbnail.flatMap(URL.init(string:)),
            duration: nil,
            formats: [MediaFormat(id: "ig-\(code)-embed", label: "MP4", url: videoURL)]
        )
    }

    // MARK: - Post page

    private static func itemsFromPostPage(_ html: String, code: String, sourceURL: URL) throws -> [MediaItem] {
        guard let raw = html.balancedJSON(after: "\"xdt_shortcode_media\""), let media = try? JSON(data: Data(raw.utf8)), media.exists else {
            throw ExtractorError.upstream("Instagram did not include the post data in the page.")
        }
        return try items(from: media, code: code, sourceURL: sourceURL)
    }

    // MARK: - GraphQL

    private func webGraphQL(code: String, docID: String, lsd: String, csrf: String, referer: URL, client: HTTPClient) async throws -> JSON {
        let variables: [String: Any] = [
            "shortcode": code,
            "fetch_tagged_user_count": NSNull(),
            "hoisted_comment_id": NSNull(),
            "hoisted_reply_id": NSNull(),
        ]
        let variablesJSON = String(decoding: try JSONSerialization.data(withJSONObject: variables, options: [.sortedKeys]), as: UTF8.self)
        let fields: [(String, String)] = [
            ("av", "0"), ("__d", "www"), ("__user", "0"), ("__a", "1"), ("__req", "3"), ("__comet_req", "7"),
            ("lsd", lsd), ("jazoest", Self.jazoest(for: lsd)),
            ("fb_api_caller_class", "RelayModern"), ("fb_api_req_friendly_name", Self.friendlyName),
            ("server_timestamps", "true"), ("variables", variablesJSON), ("doc_id", docID),
        ]
        var headers = Self.apiHeaders(csrf: csrf, referer: referer)
        headers["X-FB-LSD"] = lsd
        headers["X-FB-Friendly-Name"] = Self.friendlyName
        let (data, response) = try await client.postForm(URL(string: "https://www.instagram.com/api/graphql")!, fields: fields, headers: headers)
        return try Self.media(fromGraphQLResponse: data, status: response.statusCode)
    }

    private func legacyGraphQL(code: String, csrf: String, referer: URL, client: HTTPClient) async throws -> JSON {
        let variables: [String: Any] = [
            "shortcode": code,
            "child_comment_count": 3,
            "fetch_comment_count": 40,
            "parent_comment_count": 24,
            "has_threaded_comments": true,
        ]
        let variablesJSON = String(decoding: try JSONSerialization.data(withJSONObject: variables, options: [.sortedKeys]), as: UTF8.self)
        var headers = Self.apiHeaders(csrf: csrf, referer: referer)
        headers["X-Requested-With"] = "XMLHttpRequest"
        let fields: [(String, String)] = [("variables", variablesJSON), ("doc_id", Self.docIDs[0])]
        let (data, response) = try await client.postForm(URL(string: "https://www.instagram.com/graphql/query")!, fields: fields, headers: headers)
        return try Self.media(fromGraphQLResponse: data, status: response.statusCode)
    }

    private static func apiHeaders(csrf: String, referer: URL) -> [String: String] {
        [
            "X-IG-App-ID": appID,
            "X-ASBD-ID": "129477",
            "X-IG-WWW-Claim": "0",
            "X-CSRFToken": csrf,
            "Origin": "https://www.instagram.com",
            "Referer": referer.absoluteString,
            "Accept": "*/*",
            "Sec-Fetch-Site": "same-origin",
            "Sec-Fetch-Mode": "cors",
            "Sec-Fetch-Dest": "empty",
        ]
    }

    private static func media(fromGraphQLResponse data: Data, status: Int) throws -> JSON {
        guard let json = try? JSON(data: data) else {
            if status == 401 || status == 403 || String(decoding: data.prefix(32), as: UTF8.self).contains("<") {
                throw ExtractorError.loginRequired
            }
            throw ExtractorError.upstream("Instagram returned HTTP \(status).")
        }
        if let message = json.errors[0].message.string ?? json.message.string {
            if message.localizedCaseInsensitiveContains("rate limit") || message.localizedCaseInsensitiveContains("wait a few minutes") {
                throw ExtractorError.rateLimited("Instagram")
            }
            if message.localizedCaseInsensitiveContains("login") || json.require_login.bool == true {
                throw ExtractorError.loginRequired
            }
            throw ExtractorError.upstream("Instagram: \(message)")
        }
        let media = json.data.xdt_shortcode_media
        guard media.exists else { throw ExtractorError.notFound }
        return media
    }

    /// Builds items from GraphQL-shaped media (`xdt_shortcode_media` / `shortcode_media`).
    static func items(from media: JSON, code: String, sourceURL: URL) throws -> [MediaItem] {
        let author = media.owner.username.string
        let caption = media.edge_media_to_caption.edges[0].node.text.string
        let title = Self.title(caption: caption, author: author)

        var nodes = [media]
        let children = media.edge_sidecar_to_children.edges.array.map { $0.node }
        if !children.isEmpty { nodes = children }
        let videoNodes = nodes.filter { $0.is_video.bool == true && $0.video_url.urlValue != nil }
        guard !videoNodes.isEmpty else { throw ExtractorError.noVideo }

        return videoNodes.enumerated().map { index, node in
            let width = node.dimensions.width.int
            let height = node.dimensions.height.int
            var label = "MP4"
            if let width, let height { label = "\(width)×\(height)" }
            let format = MediaFormat(id: "ig-\(code)-\(index)", label: label, url: node.video_url.urlValue!, width: width, height: height)
            return MediaItem(
                id: "instagram-\(code)-\(index)",
                platform: .instagram,
                sourceURL: sourceURL,
                title: videoNodes.count > 1 ? "\(title) (\(index + 1))" : title,
                author: author.map { "@\($0)" },
                thumbnailURL: node.display_url.urlValue ?? media.display_url.urlValue,
                duration: node.video_duration.double ?? media.video_duration.double,
                formats: [format]
            )
        }
    }

    // MARK: - Helpers

    private static func title(caption: String?, author: String?) -> String {
        let firstLine = caption?.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        if let firstLine, !firstLine.isEmpty { return firstLine.truncated(to: 80) }
        return author.map { "Instagram video by @\($0)" } ?? "Instagram video"
    }

    private static func randomToken() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        return String((0..<27).map { _ in alphabet.randomElement()! })
    }

    /// Meta's `jazoest` form field: "2" followed by the sum of the LSD token's character codes.
    private static func jazoest(for lsd: String) -> String {
        "2" + String(lsd.utf8.reduce(0) { $0 + Int($1) })
    }
}
