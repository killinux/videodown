import Foundation

/// Extracts videos from X (Twitter) posts.
///
/// Primary source is the public syndication endpoint that powers embedded tweets.
/// If it does not return the media (sensitive or restricted posts), the open
/// fxtwitter API is used as a fallback.
struct XExtractor: Extractor {
    let platform = SourcePlatform.x

    private static let hosts: Set<String> = [
        "x.com", "www.x.com", "mobile.x.com",
        "twitter.com", "www.twitter.com", "mobile.twitter.com", "m.twitter.com",
        "fxtwitter.com", "vxtwitter.com", "fixupx.com", "fixvx.com",
    ]

    func canHandle(_ url: URL) -> Bool {
        Self.statusID(from: url) != nil
    }

    func isSiteURL(_ url: URL) -> Bool {
        url.host.map { Self.hosts.contains($0.lowercased()) } ?? false
    }

    static func statusID(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), hosts.contains(host) else { return nil }
        return url.path.firstMatch(#"/status(?:es)?/(\d+)"#)?[1]
    }

    func extract(_ url: URL, client: HTTPClient) async throws -> [MediaItem] {
        guard let id = Self.statusID(from: url) else { throw ExtractorError.unsupportedURL }
        let primaryError: Error
        do {
            return try await syndication(id: id, sourceURL: url, client: client)
        } catch {
            primaryError = error
        }
        do {
            return try await fxTwitter(id: id, sourceURL: url, client: client)
        } catch {
            throw primaryError
        }
    }

    // MARK: - Syndication API

    private func syndication(id: String, sourceURL: URL, client: HTTPClient) async throws -> [MediaItem] {
        var components = URLComponents(string: "https://cdn.syndication.twimg.com/tweet-result")!
        components.queryItems = [
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "lang", value: "en"),
            URLQueryItem(name: "token", value: Self.syndicationToken(for: id)),
        ]
        let (data, response) = try await client.data(components.url!, headers: ["Accept": "application/json"])
        if response.statusCode == 404 { throw ExtractorError.notFound }
        guard response.statusCode == 200, let json = try? JSON(data: data) else {
            throw ExtractorError.upstream("X returned HTTP \(response.statusCode).")
        }
        if json.__typename.string == "TweetTombstone" {
            let message = json.tombstone.text.text.string ?? ""
            if message.localizedCaseInsensitiveContains("deleted") || message.localizedCaseInsensitiveContains("exist") {
                throw ExtractorError.notFound
            }
            throw ExtractorError.loginRequired
        }

        let author = json.user.screen_name.string
        let text = json.text.string ?? ""
        var media = json.mediaDetails.array.filter(Self.isVideo)
        if media.isEmpty {
            media = json.quoted_tweet.mediaDetails.array.filter(Self.isVideo)
        }
        guard !media.isEmpty else { throw ExtractorError.noVideo }

        let title = Self.title(from: text, author: author)
        return media.enumerated().compactMap { index, detail -> MediaItem? in
            let formats = detail.video_info.variants.array
                .filter { $0.content_type.string == "video/mp4" }
                .compactMap { variant -> MediaFormat? in
                    guard let url = variant.url.urlValue else { return nil }
                    return Self.format(id: "x-\(id)-\(index)-\(variant.bitrate.int ?? 0)", url: url, bitrate: variant.bitrate.int,
                                       width: detail.original_info.width.int, height: detail.original_info.height.int)
                }
                .sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
            guard !formats.isEmpty else { return nil }
            return MediaItem(
                id: "x-\(id)-\(index)",
                platform: .x,
                sourceURL: sourceURL,
                title: media.count > 1 ? "\(title) (\(index + 1))" : title,
                author: author.map { "@\($0)" },
                thumbnailURL: detail.media_url_https.urlValue,
                duration: detail.video_info.duration_millis.double.map { $0 / 1000 },
                formats: formats
            )
        }
    }

    private static func isVideo(_ detail: JSON) -> Bool {
        ["video", "animated_gif"].contains(detail.type.string ?? "")
    }

    // MARK: - fxtwitter fallback

    private func fxTwitter(id: String, sourceURL: URL, client: HTTPClient) async throws -> [MediaItem] {
        let url = URL(string: "https://api.fxtwitter.com/status/\(id)")!
        let (json, response) = try await client.json(url, headers: ["Accept": "application/json"])
        guard response.statusCode == 200 else {
            throw response.statusCode == 404 ? ExtractorError.notFound : ExtractorError.upstream("fxtwitter returned HTTP \(response.statusCode).")
        }
        let tweet = json.tweet
        let videos = tweet.media.videos.array
        guard !videos.isEmpty else { throw ExtractorError.noVideo }
        let author = tweet.author.screen_name.string
        let title = Self.title(from: tweet.text.string ?? "", author: author)

        return videos.enumerated().compactMap { index, video -> MediaItem? in
            var formats = video.variants.array
                .compactMap { variant -> MediaFormat? in
                    guard variant.content_type.string == "video/mp4", let url = variant.url.urlValue else { return nil }
                    return Self.format(id: "x-\(id)-\(index)-\(variant.bitrate.int ?? 0)", url: url, bitrate: variant.bitrate.int,
                                       width: video.width.int, height: video.height.int)
                }
                .sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
            if formats.isEmpty, let url = video.url.urlValue {
                formats = [Self.format(id: "x-\(id)-\(index)", url: url, bitrate: nil, width: video.width.int, height: video.height.int)]
            }
            guard !formats.isEmpty else { return nil }
            return MediaItem(
                id: "x-\(id)-\(index)",
                platform: .x,
                sourceURL: sourceURL,
                title: videos.count > 1 ? "\(title) (\(index + 1))" : title,
                author: author.map { "@\($0)" },
                thumbnailURL: video.thumbnail_url.urlValue,
                duration: video.duration.double,
                formats: formats
            )
        }
    }

    // MARK: - Helpers

    /// Builds a format, reading the rendition size from the CDN path (`/vid/1280x720/...`) when present.
    private static func format(id: String, url: URL, bitrate: Int?, width: Int?, height: Int?) -> MediaFormat {
        var width = width, height = height
        if let dims = url.path.firstMatch(#"/(\d+)x(\d+)/"#), let w = Int(dims[1]), let h = Int(dims[2]) {
            width = w
            height = h
        }
        var label: String
        if let width, let height {
            label = "\(width)×\(height)"
        } else {
            label = "MP4"
        }
        if let bitrate, bitrate > 0 {
            label += " · \(bitrate / 1000) kbps"
        }
        return MediaFormat(id: id, label: label, url: url, width: width, height: height, bitrate: bitrate)
    }

    static func title(from text: String, author: String?) -> String {
        var cleaned = text.replacingOccurrences(of: #"https?://t\.co/\S+"#, with: "", options: .regularExpression)
        cleaned = cleaned.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        if cleaned.isEmpty {
            return author.map { "Video by @\($0)" } ?? "X video"
        }
        return cleaned.truncated(to: 80)
    }

    /// The `token` query parameter of the syndication endpoint, as computed by X's embed script:
    /// `((Number(id) / 1e15) * Math.PI).toString(36).replace(/(0+|\.)/g, '')`.
    static func syndicationToken(for id: String) -> String {
        guard let number = Double(id) else { return "0" }
        let value = number / 1e15 * Double.pi
        return jsRadixString(value, radix: 36).filter { $0 != "0" && $0 != "." }
    }

    /// Port of V8's `DoubleToRadixCString`, so the output matches JavaScript's `Number.prototype.toString(radix)`.
    static func jsRadixString(_ value: Double, radix: Int) -> String {
        precondition((2...36).contains(radix), "radix must be between 2 and 36")
        let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        guard value.isFinite, value >= 0 else { return "0" }

        var integer = value.rounded(.down)
        var fraction = value - integer
        var delta = max(0.5 * (value.nextUp - value), Double.leastNonzeroMagnitude)
        var fractionDigits: [Int] = []

        if fraction >= delta {
            repeat {
                fraction *= Double(radix)
                delta *= Double(radix)
                let digit = Int(fraction)
                fractionDigits.append(digit)
                fraction -= Double(digit)
                if fraction > 0.5 || (fraction == 0.5 && (digit & 1) == 1) {
                    if fraction + delta > 1 {
                        // Round up and propagate the carry towards the integer part.
                        while true {
                            guard let last = fractionDigits.popLast() else {
                                integer += 1
                                break
                            }
                            if last + 1 < radix {
                                fractionDigits.append(last + 1)
                                break
                            }
                        }
                        break
                    }
                }
            } while fraction >= delta
        }

        let base = Double(radix)
        var integerDigits: [Int] = []
        while integer / base >= 9_007_199_254_740_992 { // 2^53: lower digits are not representable
            integer /= base
            integerDigits.append(0)
        }
        repeat {
            let remainder = integer.truncatingRemainder(dividingBy: base)
            integerDigits.append(Int(remainder))
            integer = (integer - remainder) / base
        } while integer > 0

        var result = String(integerDigits.reversed().map { digits[$0] })
        if !fractionDigits.isEmpty {
            result += "." + String(fractionDigits.map { digits[$0] })
        }
        return result
    }
}
