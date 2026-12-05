import Foundation

/// Extracts videos from X (Twitter) posts.
///
/// Sources, in order:
/// 1. The public syndication endpoint that powers embedded posts. Fast and needs no account.
/// 2. When the user logged in to X (`SiteSession.x`): the post's page on x.com, requested with the
///    account's cookies. X renders the page on its server and embeds its web app's GraphQL responses,
///    so the page holds whatever the account can see, including age-restricted posts and posts of
///    protected accounts it follows.
/// 3. The open fxtwitter API, which also covers many sensitive posts.
/// 4. Without a login, the page as a guest: a last resort that also gives X's own reason a post is hidden.
struct XExtractor: Extractor {
    let platform = SourcePlatform.x

    /// Used for x.com pages, both in the login web view and for the requests that carry its session.
    static let mobileUserAgent = HTTPClient.mobileUserAgent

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
        let loggedIn = SiteSession.x.isLoggedIn
        var errors: [ExtractorError] = []

        /// Runs one source; failures are kept so the most telling one can be reported.
        func attempt(_ source: () async throws -> [MediaItem]) async -> [MediaItem]? {
            do {
                return try await source()
            } catch let error as ExtractorError {
                errors.append(error)
            } catch {
                errors.append(.upstream(error.localizedDescription))
            }
            return nil
        }

        if let items = await attempt({ try await syndication(id: id, sourceURL: url, client: client) }) {
            return items
        }
        var accountAnswer: ExtractorError?
        if loggedIn {
            if let items = await attempt({ try await page(id: id, sourceURL: url, client: client, loggedIn: true) }) {
                return items
            }
            accountAnswer = errors.last
            // Gone, or no video, for the account itself: no other source can do better.
            if let accountAnswer, accountAnswer == .notFound || accountAnswer == .noVideo { throw accountAnswer }
        }
        if let items = await attempt({ try await fxTwitter(id: id, sourceURL: url, client: client) }) {
            return items
        }
        if !loggedIn, !errors.contains(.noVideo),
           let items = await attempt({ try await page(id: id, sourceURL: url, client: client, loggedIn: false) }) {
            return items
        }
        throw Self.explanation(for: errors, accountAnswer: accountAnswer)
    }

    /// The error to report when no source produced the video. `accountAnswer` is what X's page said to the
    /// logged-in account; it explains more than the guest sources do.
    static func explanation(for errors: [ExtractorError], accountAnswer: ExtractorError?) -> ExtractorError {
        // A source that saw the post and found no video settles it; an account would not change that.
        if errors.contains(where: { $0 == .noVideo || $0 == .probablyNoVideo }) { return .noVideo }
        if let accountAnswer { return accountAnswer }
        if errors.contains(.loginRequired) { return .loginRequired }
        if errors.contains(.notFound) { return .notFound }
        return errors.first ?? .noVideo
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

        var media = json.mediaDetails.array.filter(Self.isVideo)
        if media.isEmpty {
            media = json.quoted_tweet.mediaDetails.array.filter(Self.isVideo)
        }
        return try Self.items(fromVideos: media, id: id, text: json.text.string ?? "", author: json.user.screen_name.string, sourceURL: sourceURL)
    }

    private static func isVideo(_ detail: JSON) -> Bool {
        ["video", "animated_gif"].contains(detail.type.string ?? "")
    }

    /// One item per video, from X's media entities (`mediaDetails` of the syndication API, `media_entities2`
    /// of the web app; both have `type`, `video_info.variants`, `original_info` and `media_url_https`).
    static func items(fromVideos videos: [JSON], id: String, text: String, author: String?, sourceURL: URL) throws -> [MediaItem] {
        guard !videos.isEmpty else { throw ExtractorError.noVideo }
        let title = Self.title(from: text, author: author)
        let items = videos.enumerated().compactMap { index, detail -> MediaItem? in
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
                title: videos.count > 1 ? "\(title) (\(index + 1))" : title,
                author: author.map { "@\($0)" },
                thumbnailURL: detail.media_url_https.urlValue,
                duration: detail.video_info.duration_millis.double.map { $0 / 1000 },
                formats: formats
            )
        }
        guard !items.isEmpty else {
            throw ExtractorError.upstream("X lists a video in this post but no file to download. It may be unavailable or still processing.")
        }
        return items
    }

    // MARK: - x.com page

    /// Reads the post from its page on x.com, with the session cookies when the user logged in to X.
    private func page(id: String, sourceURL: URL, client: HTTPClient, loggedIn: Bool) async throws -> [MediaItem] {
        let url = URL(string: "https://x.com/i/status/\(id)")!
        let headers = [
            "User-Agent": Self.mobileUserAgent,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        ]
        let (html, response) = try await client.text(url, headers: headers)
        return try Self.items(fromPage: html, status: response.statusCode, id: id, sourceURL: sourceURL, loggedIn: loggedIn)
    }

    /// Parses a post page. The server-rendered page carries the web app's GraphQL responses as JavaScript
    /// string literals (`"{\"data\":{\"tweet_result_by_rest_id\":…}}"`).
    static func items(fromPage html: String, status: Int, id: String, sourceURL: URL, loggedIn: Bool) throws -> [MediaItem] {
        let responses = html.javaScriptStringLiterals(beginningWith: #"{\"data\":"#).compactMap { try? JSON(data: Data($0.utf8)) }
        guard let results = tweetResults(in: responses, id: id) else {
            switch status {
            case 404: throw ExtractorError.notFound
            case 429: throw ExtractorError.rateLimited(SourcePlatform.x.displayName)
            case 200: throw ExtractorError.parsing("X page data")
            default: throw ExtractorError.upstream("X returned HTTP \(status).")
            }
        }
        // Posts that were deleted or never existed come back without a result.
        guard results.result.exists else { throw ExtractorError.notFound }
        return try items(fromTweetResult: results.result, id: id, sourceURL: sourceURL, loggedIn: loggedIn)
    }

    /// The post's `TweetResults` object: the page's `TweetResultByRestId` response, or the post inside another
    /// response such as the conversation (`TweetDetail`).
    private static func tweetResults(in responses: [JSON], id: String) -> JSON? {
        for response in responses where response.data.tweet_result_by_rest_id.rest_id.string == id {
            return response.data.tweet_result_by_rest_id
        }
        for response in responses {
            if let found = response.firstObject(where: { $0.rest_id.string == id && $0.result.exists }) {
                return found
            }
        }
        return nil
    }

    static func items(fromTweetResult result: JSON, id: String, sourceURL: URL, loggedIn: Bool) throws -> [MediaItem] {
        switch result.__typename.string {
        case "TweetTombstone":
            throw refusal(notice: result.tombstone.text.text.string, loggedIn: loggedIn)
        case "TweetUnavailable":
            throw refusal(reason: result.unavailable_reason.string ?? result.reason.string, loggedIn: loggedIn)
        default:
            break
        }
        let tweet = unwrapped(result)
        var videos = videoEntities(of: tweet)
        if videos.isEmpty {
            videos = videoEntities(of: unwrapped(tweet.quoted_tweet_results.result))
        }
        let user = tweet.core.user_results.result
        let author = user.core.screen_name.string ?? user.legacy.screen_name.string
        let text = tweet.note_tweet.note_tweet_results.result.text.string ?? tweet.details.full_text.string ?? tweet.legacy.full_text.string ?? ""
        return try items(fromVideos: videos, id: id, text: text, author: author, sourceURL: sourceURL)
    }

    /// Posts with limited visibility come wrapped as `TweetWithVisibilityResults { tweet }`.
    private static func unwrapped(_ result: JSON) -> JSON {
        result.__typename.string == "TweetWithVisibilityResults" ? result.tweet : result
    }

    private static func videoEntities(of tweet: JSON) -> [JSON] {
        let lists = [tweet.media_entities2.array, tweet.media_entities.array, tweet.legacy.extended_entities.media.array]
        return (lists.first { !$0.isEmpty } ?? []).filter(isVideo)
    }

    /// What X's notice in place of a post ("Age-restricted adult content…", "…limits who can view their Posts")
    /// means for the user.
    static func refusal(notice: String?, loggedIn: Bool) -> ExtractorError {
        let text = (notice ?? "")
            .replacingOccurrences(of: #"\s*Learn more\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = text.lowercased()
        if ["deleted", "doesn’t exist", "doesn't exist", "does not exist", "no longer exists"].contains(where: lowered.contains) {
            return .notFound
        }
        guard loggedIn else {
            // Guests do not see age-restricted posts or posts of accounts that limit who can see them.
            return lowered.contains("suspended") ? .upstream("X: \(text)") : .loginRequired
        }
        if lowered.contains("log in") || lowered.contains("sign in") { return .upstream(expiredLoginMessage) }
        return .upstream(text.isEmpty ? "X does not show this post to your account." : "X: \(text)")
    }

    /// The same for `TweetUnavailable` results, which give a reason code instead of a notice.
    static func refusal(reason: String?, loggedIn: Bool) -> ExtractorError {
        let reason = reason ?? ""
        if reason == "Suspended" { return .upstream("X: The account that posted this is suspended.") }
        guard loggedIn else { return .loginRequired }
        if reason.hasSuffix("LoggedOut") { return .upstream(expiredLoginMessage) }
        if reason == "Protected" { return .upstream("X: This account's posts are protected. Your X account has to follow it to see them.") }
        return .upstream("X does not show this post to your account" + (reason.isEmpty ? "." : " (\(reason))."))
    }

    /// X answered a request that carried the session as if nobody were logged in. It also deletes the
    /// rejected `auth_token` cookie in that response, so the app shows X as logged out afterwards.
    static let expiredLoginMessage = "Your X login has expired, so X showed this post as it does to logged-out visitors. Log in to X again."

    // MARK: - fxtwitter fallback

    private func fxTwitter(id: String, sourceURL: URL, client: HTTPClient) async throws -> [MediaItem] {
        let url = URL(string: "https://api.fxtwitter.com/status/\(id)")!
        let (json, response) = try await client.json(url, headers: ["Accept": "application/json"])
        guard response.statusCode == 200 else {
            switch response.statusCode {
            case 404: throw ExtractorError.notFound
            case 401: throw ExtractorError.loginRequired // PRIVATE_TWEET: the account is protected
            default: throw ExtractorError.upstream("fxtwitter returned HTTP \(response.statusCode).")
            }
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
