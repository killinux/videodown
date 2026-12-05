import Foundation

/// Extracts Douyin (抖音) videos.
///
/// Douyin's web API requires signed parameters and an anti-bot challenge, so after trying the
/// plain share page the extractor loads the video page in an off-screen web view, lets Douyin's
/// own JavaScript make the signed `aweme/v1/web/aweme/detail` request, and reads the response.
struct DouyinExtractor: Extractor {
    let platform = SourcePlatform.douyin

    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
    static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    private static let hosts: Set<String> = ["douyin.com", "www.douyin.com", "v.douyin.com", "m.douyin.com", "iesdouyin.com", "www.iesdouyin.com"]

    func canHandle(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return Self.hosts.contains(host)
    }

    func isSiteURL(_ url: URL) -> Bool {
        canHandle(url)
    }

    static func awemeID(from url: URL) -> String? {
        if let match = url.path.firstMatch(#"/(?:share/)?(?:video|note|slides)/(\d{5,})"#) {
            return match[1]
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let id = query.first(where: { ["modal_id", "vid", "aweme_id"].contains($0.name) })?.value, id.firstMatch(#"^\d{5,}$"#) != nil {
            return id
        }
        return nil
    }

    func extract(_ url: URL, client: HTTPClient) async throws -> [MediaItem] {
        var url = url
        if Self.awemeID(from: url) == nil {
            url = await client.finalURL(for: url) // v.douyin.com short links redirect to the share page
        }
        guard let id = Self.awemeID(from: url) else { throw ExtractorError.unsupportedPage(SourcePlatform.douyin.displayName) }

        #if DEBUG
        // UI tests use this to exercise the web view path, which the flaky share page often hides.
        let forceWebView = UserDefaults.standard.bool(forKey: "VideoDownForceDouyinWebView")
        #else
        let forceWebView = false
        #endif
        if !forceWebView {
            // The first visit to the share page often only sets the cookies it needs; the next
            // request sends them back and gets the data. Measured: 0 of 8 without, 7 of 8 with cookies.
            for attempt in 1...3 {
                if let item = try? await viaSharePage(id: id, sourceURL: url, client: client) {
                    return [item]
                }
                if attempt < 3 { try await Task.sleep(nanoseconds: 300_000_000) }
            }
        }
        return [try await viaWebView(id: id, sourceURL: url)]
    }

    // MARK: - Share page (server-rendered JSON, no JavaScript needed)

    private func viaSharePage(id: String, sourceURL: URL, client: HTTPClient) async throws -> MediaItem {
        let page = URL(string: "https://www.iesdouyin.com/share/video/\(id)/")!
        let (html, response) = try await client.text(page, headers: ["User-Agent": Self.mobileUserAgent])
        guard response.statusCode == 200 else { throw ExtractorError.upstream("Douyin returned HTTP \(response.statusCode).") }
        guard let raw = html.firstMatch(#"window\._ROUTER_DATA\s*=\s*(\{.*?\})\s*;?\s*</script>"#, options: [.dotMatchesLineSeparators])?[1] else {
            throw ExtractorError.parsing("Douyin share page")
        }
        let detail = try Self.detail(fromPageData: try JSON(data: Data(raw.utf8)))
        return try Self.mediaItem(from: detail, id: id, sourceURL: sourceURL, userAgent: Self.mobileUserAgent)
    }

    // MARK: - Web view (runs Douyin's challenge and signed API call)

    @MainActor
    private func viaWebView(id: String, sourceURL: URL) async throws -> MediaItem {
        let page = URL(string: "https://www.douyin.com/video/\(id)")!
        let notFoundSentinel = "__VIDEODOWN_NOT_FOUND__"
        let verifySentinel = "__VIDEODOWN_VERIFY__"
        let expression = """
        (function () {
            try {
                var text = document.body ? (document.body.innerText || '') : '';
                if (/视频不存在|作品不存在|该视频已被删除|该作品已删除|内容不存在|该内容已失效|无法观看/.test(text)) { return '\(notFoundSentinel)'; }
                if (/请完成下列验证|拖动.{0,4}滑块|安全验证|验证码/.test(text)) { return '\(verifySentinel)'; }
                var data = window._ROUTER_DATA;
                if (!data) { return null; }
                var json = JSON.stringify(data);
                return json.indexOf('"play_addr"') !== -1 ? json : null;
            } catch (e) { return null; }
        })()
        """
        let text: String
        do {
            text = try await WebViewFetcher.fetch(page, userAgent: Self.desktopUserAgent, responsePattern: "/aweme/v1/web/aweme/detail", pageExpression: expression, timeout: 25) { candidate in
                candidate == notFoundSentinel || candidate == verifySentinel || candidate.contains("\"play_addr\"") || candidate.contains("\"aweme_detail\"")
            }
        } catch is WebViewFetchError {
            // Without a detail response the page was most likely held back by Douyin's risk check.
            throw ExtractorError.verificationRequired(SourcePlatform.douyin.displayName)
        }
        if text == notFoundSentinel { throw ExtractorError.notFound }
        if text == verifySentinel { throw ExtractorError.verificationRequired(SourcePlatform.douyin.displayName) }
        let json = try JSON(data: Data(text.utf8))
        let detail: JSON
        if json.dictionary.keys.contains("aweme_detail") {
            guard json.aweme_detail.exists else { throw ExtractorError.notFound }
            detail = json.aweme_detail
        } else {
            detail = try Self.detail(fromPageData: json)
        }
        await CookieSync.copyWebViewCookies(matchingHost: "douyin")
        return try Self.mediaItem(from: detail, id: id, sourceURL: sourceURL, userAgent: Self.desktopUserAgent)
    }

    // MARK: - Parsing

    private static func detail(fromPageData json: JSON) throws -> JSON {
        for route in json.loaderData.dictionary.values {
            let info = route.videoInfoRes
            if let item = info.item_list.array.first { return item }
            if info.exists, info.item_list.array.isEmpty { throw ExtractorError.notFound }
        }
        throw ExtractorError.parsing("Douyin page data")
    }

    static func mediaItem(from detail: JSON, id: String, sourceURL: URL, userAgent: String) throws -> MediaItem {
        let video = detail.video
        let headers = ["User-Agent": userAgent, "Referer": "https://www.douyin.com/"]
        var formats: [MediaFormat] = []

        for (index, rate) in video.bit_rate.array.enumerated() {
            if let container = rate.format.string, container.lowercased() == "dash" { continue }
            guard let url = Self.playURL(from: rate.play_addr) else { continue }
            let width = rate.play_addr.width.int ?? video.width.int
            let height = rate.play_addr.height.int ?? video.height.int
            let hevc = rate.is_h265.int == 1 || rate.is_bytevc1.int == 1
            var label = height.map { "\($0)p" } ?? "MP4"
            label += hevc ? " · HEVC" : " · H.264"
            if let bitrate = rate.bit_rate.int, bitrate > 0 { label += " · \(bitrate / 1000) kbps" }
            formats.append(MediaFormat(
                id: "douyin-\(id)-\(index)", label: label, url: url, width: width, height: height,
                bitrate: rate.bit_rate.int, contentLength: rate.play_addr.data_size.int64, headers: headers
            ))
        }
        if formats.isEmpty, let url = Self.playURL(from: video.play_addr) {
            var label = video.height.int.map { "\($0)p" } ?? "MP4"
            if let width = video.width.int, let height = video.height.int { label = "\(width)×\(height)" }
            formats.append(MediaFormat(id: "douyin-\(id)", label: label, url: url, width: video.width.int, height: video.height.int,
                                       contentLength: video.play_addr.data_size.int64, headers: headers))
        }
        guard !formats.isEmpty else { throw ExtractorError.noVideo }

        formats.sort { lhs, rhs in
            let lh = lhs.height ?? 0, rh = rhs.height ?? 0
            if lh != rh { return lh > rh }
            let lHEVC = lhs.label.contains("HEVC"), rHEVC = rhs.label.contains("HEVC")
            if lHEVC != rHEVC { return !lHEVC } // H.264 first: plays everywhere
            return (lhs.bitrate ?? 0) > (rhs.bitrate ?? 0)
        }

        let author = detail.author.nickname.string
        let description = detail.desc.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = description.isEmpty ? (author.map { "抖音视频 · \($0)" } ?? "抖音视频") : description.truncated(to: 80)
        return MediaItem(
            id: "douyin-\(id)",
            platform: .douyin,
            sourceURL: sourceURL,
            title: title,
            author: author,
            thumbnailURL: video.cover.url_list[0].urlValue ?? video.origin_cover.url_list[0].urlValue,
            duration: video.duration.double.map { $0 / 1000 },
            formats: formats
        )
    }

    /// Picks a playable URL from a `play_addr` object, dropping the watermark variant.
    private static func playURL(from playAddr: JSON) -> URL? {
        let candidates = playAddr.url_list.array.compactMap(\.string).filter { $0.hasPrefix("http") }
        guard let chosen = candidates.first(where: { $0.contains("douyinvod.com") }) ?? candidates.first else { return nil }
        return URL(string: chosen.replacingOccurrences(of: "/playwm/", with: "/play/"))
    }
}
