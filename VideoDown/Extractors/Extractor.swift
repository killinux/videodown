import Foundation

enum ExtractorError: LocalizedError, Equatable {
    case unsupportedURL
    /// A page on a supported site that is not a single video or post, such as a channel or profile.
    case unsupportedPage(String)
    /// A post that holds no video, for example only an image or a poll.
    case noVideoInPost(platform: String, content: String)
    case notFound
    case loginRequired
    /// The site wants the current network to prove it is not a bot (YouTube's "Sign in to confirm you're not a bot").
    case botCheck
    case noVideo
    /// Evidence suggests the post has no video, but the source could not say for certain.
    case probablyNoVideo
    case rateLimited(String)
    /// The site wants a human to solve a check (slider captcha) before it shows the video.
    case verificationRequired(String)
    case liveNotSupported
    case parsing(String)
    case upstream(String)
    /// The post embeds a video hosted elsewhere (e.g. a YouTube link inside a Tumblr post).
    case externalVideo(URL)

    var errorDescription: String? {
        switch self {
        case .unsupportedURL:
            return "This link is not supported. Paste a YouTube, Instagram, X, Tumblr, Douyin or TikTok video link."
        case .unsupportedPage(let site):
            return "This \(site) link is not a single video or post. Open the video itself, then copy or share its link."
        case .noVideoInPost(let platform, let content):
            return "This \(platform) post has no video, only \(content)."
        case .notFound:
            return "The post could not be found. It may have been deleted."
        case .loginRequired:
            return "This content is not available without logging in (private, age-restricted or blocked for guests)."
        case .botCheck:
            return "YouTube is asking this network to sign in to confirm it's not a bot. Try again later or switch networks (e.g. to cellular)."
        case .noVideo, .probablyNoVideo:
            return "No video was found in this post."
        case .rateLimited(let site):
            if site == "Instagram" {
                return "Instagram is rate-limiting guest requests from this network. Log in to Instagram from the ⚙ menu (most reliable), or try again later from another network such as cellular."
            }
            return "\(site) is rate-limiting requests from this network. Wait a few minutes or switch networks (e.g. to cellular)."
        case .verificationRequired(let site):
            return "\(site) is asking for a human verification on this network. Try again in a few minutes, or switch networks (e.g. to cellular)."
        case .liveNotSupported:
            return "Live streams are not supported."
        case .parsing(let detail):
            return "Could not read the site's response (\(detail)). The site may have changed."
        case .upstream(let message):
            return message
        case .externalVideo(let url):
            return "This post embeds a video hosted at \(url.host ?? "another site")."
        }
    }
}

/// Site-specific logic that turns a page URL into downloadable video URLs.
protocol Extractor: Sendable {
    var platform: SourcePlatform { get }
    /// Whether the extractor recognizes the URL by host and path, without network access.
    func canHandle(_ url: URL) -> Bool
    /// Whether the URL belongs to the extractor's site at all, even if it is not a video page.
    func isSiteURL(_ url: URL) -> Bool
    func extract(_ url: URL, client: HTTPClient) async throws -> [MediaItem]
}
