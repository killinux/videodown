import Foundation

/// Extracts TikTok videos from the data the video page embeds for its own JavaScript
/// (`__UNIVERSAL_DATA_FOR_REHYDRATION__` → `webapp.video-detail`).
///
/// The media links only answer with the cookies the page sets (`tt_chain_token` and friends)
/// plus a TikTok Referer. Page requests and downloads share the app's cookie storage, so the
/// cookies travel with the download automatically.
struct TikTokExtractor: Extractor {
    let platform = SourcePlatform.tiktok

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    private static let hosts: Set<String> = ["tiktok.com", "www.tiktok.com", "m.tiktok.com", "vm.tiktok.com", "vt.tiktok.com"]
    private static let shortLinkHosts: Set<String> = ["vm.tiktok.com", "vt.tiktok.com"]

    func canHandle(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), Self.hosts.contains(host) else { return false }
        return Self.videoID(from: url) != nil || Self.isShortLink(url)
    }

    func isSiteURL(_ url: URL) -> Bool {
        url.host.map { Self.hosts.contains($0.lowercased()) } ?? false
    }

    static func isShortLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return shortLinkHosts.contains(host) || (hosts.contains(host) && url.path.hasPrefix("/t/"))
    }

    /// `/@user/video/<id>`, `/@user/photo/<id>`, `/video/<id>`, `/embed/v2/<id>` and the old `/v/<id>.html`.
    static func videoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), hosts.contains(host), !shortLinkHosts.contains(host) else { return nil }
        return url.path.firstMatch(#"^/(?:@[^/]+/(?:video|photo)|video|embed(?:/v2)?|v)/(\d{6,})"#)?[1]
    }

    func extract(_ url: URL, client: HTTPClient) async throws -> [MediaItem] {
        var url = url
        if Self.videoID(from: url) == nil {
            url = await client.finalURL(for: url) // vm.tiktok.com, vt.tiktok.com and /t/ short links
        }
        guard let id = Self.videoID(from: url) else { throw ExtractorError.unsupportedPage("TikTok") }

        // The username in the path is not checked; "@_" works for every video.
        let page = Self.videoID(from: url) != nil && url.path.contains("/video/")
            ? URL(string: "https://www.tiktok.com\(url.path)")!
            : URL(string: "https://www.tiktok.com/@_/video/\(id)")!
        var lastError: Error = ExtractorError.parsing("TikTok page data")
        // A first visit sometimes only sets cookies; the second request carries them.
        for attempt in 1...2 {
            let (html, response) = try await client.text(page, headers: ["User-Agent": Self.userAgent, "Referer": "https://www.tiktok.com/"])
            guard response.statusCode == 200 else {
                throw response.statusCode == 404 ? ExtractorError.notFound : ExtractorError.upstream("TikTok returned HTTP \(response.statusCode).")
            }
            do {
                return [try Self.item(fromPage: html, id: id, sourceURL: url)]
            } catch let error as ExtractorError {
                if case .parsing = error, attempt == 1 {
                    lastError = error
                    try await Task.sleep(nanoseconds: 300_000_000)
                    continue
                }
                throw error
            }
        }
        throw lastError
    }

    static func item(fromPage html: String, id: String, sourceURL: URL) throws -> MediaItem {
        guard let raw = html.firstMatch(#"<script[^>]+id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>(.*?)</script>"#, options: [.dotMatchesLineSeparators])?[1],
              let data = try? JSON(data: Data(raw.utf8)) else {
            throw ExtractorError.parsing("TikTok page data")
        }
        let detail = data.__DEFAULT_SCOPE__["webapp.video-detail"]
        guard detail.exists else { throw ExtractorError.parsing("TikTok page data") }
        switch detail.statusCode.int ?? 0 {
        case 0:
            break
        case 10204:
            throw ExtractorError.notFound
        case 10216, 10222:
            throw ExtractorError.loginRequired
        case let code:
            throw ExtractorError.upstream("TikTok could not show this post (\(detail.statusMsg.string ?? "status \(code)")).")
        }
        let post = detail.itemInfo.itemStruct
        guard post.exists else { throw ExtractorError.notFound }
        if post.imagePost.exists {
            throw ExtractorError.noVideoInPost(platform: "TikTok", content: "photos")
        }
        return try item(from: post, id: id, sourceURL: sourceURL)
    }

    static func item(from post: JSON, id: String, sourceURL: URL) throws -> MediaItem {
        let video = post.video
        let headers = ["User-Agent": userAgent, "Referer": "https://www.tiktok.com/"]
        var formats: [MediaFormat] = []
        var seen: Set<String> = []

        for rate in video.bitrateInfo.array {
            let address = rate.PlayAddr
            guard let url = preferredURL(address.UrlList.array.compactMap(\.string)) else { continue }
            let width = address.Width.int, height = address.Height.int
            let codec = rate.CodecType.string ?? ""
            let hevc = codec.lowercased().contains("265") || codec.lowercased().contains("hvc")
            let key = "\(width ?? 0)x\(height ?? 0)-\(hevc)-\(rate.Bitrate.int ?? 0)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            var label = shortSide(width, height).map { "\($0)p" } ?? "MP4"
            label += hevc ? " · HEVC" : " · H.264"
            if let bitrate = rate.Bitrate.int, bitrate > 0 { label += " · \(bitrate / 1000) kbps" }
            formats.append(MediaFormat(
                id: "tiktok-\(id)-\(rate.GearName.string ?? key)", label: label, url: url,
                width: width, height: height, bitrate: rate.Bitrate.int, contentLength: address.DataSize.int64, headers: headers
            ))
        }
        if formats.isEmpty, let url = video.playAddr.urlValue {
            let label = shortSide(video.width.int, video.height.int).map { "\($0)p" } ?? "MP4"
            formats.append(MediaFormat(id: "tiktok-\(id)-play", label: label, url: url, width: video.width.int, height: video.height.int, headers: headers))
        }
        if formats.isEmpty, let url = video.downloadAddr.urlValue {
            formats.append(MediaFormat(id: "tiktok-\(id)-download", label: "MP4 · watermarked", url: url, headers: headers))
        }
        guard !formats.isEmpty else { throw ExtractorError.noVideo }

        formats.sort { lhs, rhs in
            let ls = shortSide(lhs.width, lhs.height) ?? 0, rs = shortSide(rhs.width, rhs.height) ?? 0
            if ls != rs { return ls > rs }
            let lHEVC = lhs.label.contains("HEVC"), rHEVC = rhs.label.contains("HEVC")
            if lHEVC != rHEVC { return !lHEVC } // H.264 first: plays and shares everywhere
            return (lhs.bitrate ?? 0) > (rhs.bitrate ?? 0)
        }

        let author = post.author.uniqueId.string
        let description = post.desc.string?
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return MediaItem(
            id: "tiktok-\(id)",
            platform: .tiktok,
            sourceURL: sourceURL,
            title: description.isEmpty ? (author.map { "TikTok video by @\($0)" } ?? "TikTok video") : description.truncated(to: 80),
            author: author.map { "@\($0)" },
            thumbnailURL: video.cover.urlValue ?? video.originCover.urlValue,
            duration: video.duration.double,
            formats: formats
        )
    }

    /// The first of TikTok's mirror links, preferring the web player's CDN.
    private static func preferredURL(_ candidates: [String]) -> URL? {
        let usable = candidates.filter { $0.hasPrefix("https://") || $0.hasPrefix("http://") }
        return (usable.first { $0.contains("webapp") } ?? usable.first).flatMap(URL.init(string:))
    }

    private static func shortSide(_ width: Int?, _ height: Int?) -> Int? {
        guard let width, let height, width > 0, height > 0 else { return height ?? width }
        return min(width, height)
    }
}
