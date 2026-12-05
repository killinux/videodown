import Foundation

/// Extracts YouTube videos through the InnerTube player API.
///
/// Only clients that return plain (unciphered) stream URLs are used, so no JavaScript
/// player code has to be executed. Those clients expose one low-resolution progressive
/// stream plus separate video-only / audio-only streams; the latter are merged on device.
struct YouTubeExtractor: Extractor {
    let platform = SourcePlatform.youtube

    private static let hosts: Set<String> = [
        "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com",
        "youtu.be", "www.youtu.be", "youtube-nocookie.com", "www.youtube-nocookie.com",
    ]

    struct Client: Sendable {
        let name: String
        let version: String
        let nameID: Int
        let userAgent: String
        let deviceMake: String
        let deviceModel: String
        let osName: String
        let osVersion: String
        let androidSdkVersion: Int?

        static let androidVR = Client(
            name: "ANDROID_VR", version: "1.62.27", nameID: 28,
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            deviceMake: "Oculus", deviceModel: "Quest 3", osName: "Android", osVersion: "12L", androidSdkVersion: 32
        )

        static let ios = Client(
            name: "IOS", version: "20.10.4", nameID: 5,
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            deviceMake: "Apple", deviceModel: "iPhone16,2", osName: "iPhone", osVersion: "18.3.2.22D82", androidSdkVersion: nil
        )

        var context: [String: Any] {
            var client: [String: Any] = [
                "clientName": name,
                "clientVersion": version,
                "deviceMake": deviceMake,
                "deviceModel": deviceModel,
                "osName": osName,
                "osVersion": osVersion,
                "userAgent": userAgent,
                "hl": "en",
                "gl": "US",
                "utcOffsetMinutes": 0,
            ]
            if let androidSdkVersion {
                client["androidSdkVersion"] = androidSdkVersion
            }
            return client
        }
    }

    /// Tried in order; the first client that yields downloadable streams wins.
    static let clients: [Client] = [.androidVR, .ios]

    /// The web client version used for the browse API (community posts). YouTube accepts
    /// versions that are months old, so this only needs an occasional bump.
    static let webClientVersion = "2.20261009.01.00"

    func canHandle(_ url: URL) -> Bool {
        Self.videoID(from: url) != nil || Self.postID(from: url) != nil
    }

    func isSiteURL(_ url: URL) -> Bool {
        url.host.map { Self.hosts.contains($0.lowercased()) } ?? false
    }

    /// Community posts: `/post/<id>`, or the older `/channel/<id>/community?lb=<id>`.
    static func postID(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), hosts.contains(host) else { return nil }
        if let id = url.path.firstMatch(#"^/post/([A-Za-z0-9_-]{10,})"#)?[1] {
            return id
        }
        if url.path.hasSuffix("/community") || url.path.hasSuffix("/posts"),
           let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "lb" })?.value,
           id.firstMatch(#"^[A-Za-z0-9_-]{10,}$"#) != nil {
            return id
        }
        return nil
    }

    static func videoID(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), hosts.contains(host) else { return nil }
        let idPattern = "[A-Za-z0-9_-]{11}"
        if host.hasSuffix("youtu.be") {
            return url.path.firstMatch("^/(\(idPattern))")?[1]
        }
        if let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value,
           value.firstMatch("^\(idPattern)$") != nil {
            return value
        }
        return url.path.firstMatch("^/(?:shorts|embed|live|v|e)/(\(idPattern))")?[1]
    }

    func extract(_ url: URL, client: HTTPClient) async throws -> [MediaItem] {
        let (videoID, sourceURL) = try await resolveVideo(url, client: client)
        return try await extractVideo(videoID, sourceURL: sourceURL, client: client)
    }

    /// A watch link or a community post link, resolved to the video id.
    private func resolveVideo(_ url: URL, client: HTTPClient) async throws -> (String, URL) {
        if Self.videoID(from: url) == nil, let postID = Self.postID(from: url) {
            let videoID = try await videoID(inPost: postID, client: client)
            return (videoID, URL(string: "https://www.youtube.com/watch?v=\(videoID)")!)
        }
        guard let videoID = Self.videoID(from: url) else { throw ExtractorError.unsupportedPage("YouTube") }
        return (videoID, url)
    }

    private func extractVideo(_ videoID: String, sourceURL url: URL, client: HTTPClient) async throws -> [MediaItem] {
        var lastError: Error = ExtractorError.noVideo
        for ytClient in Self.clients {
            do {
                let response = try await player(videoID: videoID, client: ytClient, http: client)
                let item = try Self.buildItem(from: response, videoID: videoID, sourceURL: url, client: ytClient)
                if !item.formats.isEmpty { return [item] }
                lastError = ExtractorError.noVideo
            } catch {
                lastError = error
                // Definitive answers are not worth retrying with another client.
                if let known = error as? ExtractorError, known == .notFound || known == .liveNotSupported {
                    throw known
                }
            }
        }
        throw lastError
    }

    // MARK: - Community posts

    private func webAPI(_ path: String, body: [String: Any], client: HTTPClient) async throws -> (JSON, Int) {
        let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/\(path)?prettyPrint=false")!
        var payload = body
        payload["context"] = ["client": ["clientName": "WEB", "clientVersion": Self.webClientVersion, "hl": "en", "gl": "US"]]
        let headers = [
            "X-Youtube-Client-Name": "1",
            "X-Youtube-Client-Version": Self.webClientVersion,
            "Origin": "https://www.youtube.com",
        ]
        let (data, response) = try await client.postJSON(endpoint, body: payload, headers: headers)
        return ((try? JSON(data: data)) ?? JSON(nil), response.statusCode)
    }

    /// Finds the video attached to a community post. Post pages are rendered in the browser, so
    /// the post URL is first resolved to its browse request, the same way youtube.com does it.
    private func videoID(inPost postID: String, client: HTTPClient) async throws -> String {
        let (resolved, status) = try await webAPI("navigation/resolve_url", body: ["url": "https://www.youtube.com/post/\(postID)"], client: client)
        if status == 404 { throw ExtractorError.notFound }
        let endpoint = resolved.endpoint.browseEndpoint
        guard status == 200, let browseID = endpoint.browseId.string else {
            throw ExtractorError.upstream("YouTube returned HTTP \(status) for this post.")
        }
        var body: [String: Any] = ["browseId": browseID]
        if let params = endpoint.params.string { body["params"] = params }
        let (page, browseStatus) = try await webAPI("browse", body: body, client: client)
        guard browseStatus == 200 else {
            throw ExtractorError.upstream("YouTube returned HTTP \(browseStatus) for this post.")
        }
        guard let post = page.firstValue(forKey: "backstagePostThreadRenderer")?.post ?? page.firstValue(forKey: "backstagePostRenderer") else {
            throw ExtractorError.notFound
        }
        if let videoID = post.firstValue(forKey: "videoRenderer")?.videoId.string {
            return videoID
        }
        throw ExtractorError.noVideoInPost(platform: "YouTube", content: Self.describePostContent(post))
    }

    /// Names what a post without a video holds, for the error message.
    static func describePostContent(_ post: JSON) -> String {
        if post.firstValue(forKey: "postMultiImageRenderer") != nil { return "images" }
        if post.firstValue(forKey: "backstageImageRenderer") != nil { return "an image" }
        if post.firstValue(forKey: "pollRenderer") != nil { return "a poll" }
        if post.firstValue(forKey: "quizRenderer") != nil { return "a quiz" }
        if post.firstValue(forKey: "playlistRenderer") != nil { return "a playlist" }
        return "text"
    }

    private func player(videoID: String, client: Client, http: HTTPClient) async throws -> JSON {
        let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false")!
        let body: [String: Any] = [
            "context": ["client": client.context],
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "playbackContext": ["contentPlaybackContext": ["html5Preference": "HTML5_PREF_WANTS"]],
        ]
        let headers = [
            "User-Agent": client.userAgent,
            "X-Youtube-Client-Name": String(client.nameID),
            "X-Youtube-Client-Version": client.version,
            "Origin": "https://www.youtube.com",
        ]
        let (data, response) = try await http.postJSON(endpoint, body: body, headers: headers)
        guard response.statusCode == 200 else {
            throw ExtractorError.upstream("YouTube returned HTTP \(response.statusCode).")
        }
        return try JSON(data: data)
    }

    static func buildItem(from json: JSON, videoID: String, sourceURL: URL, client: Client) throws -> MediaItem {
        let status = json.playabilityStatus.status.string ?? "UNKNOWN"
        let reason = json.playabilityStatus.reason.string
        switch status {
        case "OK":
            break
        case "LOGIN_REQUIRED":
            if (reason ?? "").localizedCaseInsensitiveContains("bot") { throw ExtractorError.botCheck }
            throw ExtractorError.loginRequired
        case "LIVE_STREAM_OFFLINE":
            throw ExtractorError.liveNotSupported
        case "ERROR":
            if (reason ?? "").localizedCaseInsensitiveContains("unavailable") { throw ExtractorError.notFound }
            throw ExtractorError.upstream(reason ?? "YouTube reported an error.")
        default:
            throw ExtractorError.upstream(reason ?? "YouTube refused playback (\(status)).")
        }

        let details = json.videoDetails
        if details.isLive.bool == true {
            throw ExtractorError.liveNotSupported
        }

        let headers = ["User-Agent": client.userAgent]
        let streaming = json.streamingData
        var formats: [MediaFormat] = []

        // Best AAC audio stream, paired with every H.264 video-only stream below.
        let audio = streaming.adaptiveFormats.array
            .filter { ($0.mimeType.string ?? "").hasPrefix("audio/mp4") && $0.url.urlValue != nil }
            .max { ($0.bitrate.int ?? 0) < ($1.bitrate.int ?? 0) }

        // One H.264 stream per resolution; AVFoundation can remux these without re-encoding.
        var videoByHeight: [Int: JSON] = [:]
        for format in streaming.adaptiveFormats.array {
            let mime = format.mimeType.string ?? ""
            guard mime.hasPrefix("video/mp4"), mime.contains("avc1"), format.url.urlValue != nil, let height = format.height.int else { continue }
            if let existing = videoByHeight[height], (existing.bitrate.int ?? 0) >= (format.bitrate.int ?? 0) { continue }
            videoByHeight[height] = format
        }

        if let audio, let audioURL = audio.url.urlValue {
            for (height, format) in videoByHeight.sorted(by: { $0.key > $1.key }) {
                guard let videoURL = format.url.urlValue else { continue }
                var length: Int64?
                if let video = format.contentLength.int64, let audioLength = audio.contentLength.int64 {
                    length = video + audioLength
                }
                formats.append(MediaFormat(
                    id: "yt-\(format.itag.int ?? height)+\(audio.itag.int ?? 0)",
                    label: format.qualityLabel.string ?? "\(height)p",
                    url: videoURL,
                    audioURL: audioURL,
                    fileExtension: "mp4",
                    width: format.width.int,
                    height: height,
                    bitrate: (format.bitrate.int ?? 0) + (audio.bitrate.int ?? 0),
                    contentLength: length,
                    headers: headers,
                    chunked: true
                ))
            }
        }

        // Progressive streams are already muxed: lower quality, but no merge step.
        for format in streaming.formats.array {
            guard let url = format.url.urlValue, (format.mimeType.string ?? "").hasPrefix("video/mp4") else { continue }
            let quality = format.qualityLabel.string ?? "\(format.height.int ?? 0)p"
            formats.append(MediaFormat(
                id: "yt-\(format.itag.int ?? 0)",
                label: "\(quality) · no merge needed",
                url: url,
                fileExtension: "mp4",
                width: format.width.int,
                height: format.height.int,
                bitrate: format.bitrate.int,
                contentLength: format.contentLength.int64,
                headers: headers,
                chunked: true
            ))
        }

        formats.sort { lhs, rhs in
            let lh = lhs.height ?? 0, rh = rhs.height ?? 0
            if lh != rh { return lh > rh }
            return lhs.needsMux && !rhs.needsMux
        }

        if formats.isEmpty, streaming.hlsManifestUrl.exists {
            throw ExtractorError.liveNotSupported
        }

        let thumbnail = details.thumbnail.thumbnails.array.last?.url.urlValue
            ?? URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg")

        return MediaItem(
            id: "youtube-\(videoID)",
            platform: .youtube,
            sourceURL: sourceURL,
            title: details.title.string ?? "YouTube video",
            author: details.author.string,
            thumbnailURL: thumbnail,
            duration: details.lengthSeconds.double,
            formats: formats
        )
    }
}
