import Foundation

/// A site the user can log in to inside the app. The login happens in a web view; its session
/// cookies are then copied to the store URLSession uses, so extraction sees what the account sees.
struct SiteSession: Identifiable, Sendable {
    let platform: SourcePlatform
    let loginURL: URL
    /// Domains whose cookies make up the session; logging out clears all of them.
    let domains: [String]
    /// The cookie that exists only while the user is logged in.
    let sessionCookie: String
    /// The browser the web view presents itself as. Extractors use the same one with the session.
    let userAgent: String

    var id: SourcePlatform { platform }

    /// With an account, Instagram's limits apply per account instead of per IP address, and private posts the account can see work.
    static let instagram = SiteSession(
        platform: .instagram,
        loginURL: URL(string: "https://www.instagram.com/accounts/login/")!,
        domains: ["instagram.com"],
        sessionCookie: "sessionid",
        userAgent: InstagramExtractor.mobileUserAgent
    )

    /// With an account, X shows age-restricted posts and the posts of protected accounts the account follows.
    static let x = SiteSession(
        platform: .x,
        loginURL: URL(string: "https://x.com/i/flow/login")!,
        domains: ["x.com", "twitter.com"],
        sessionCookie: "auth_token",
        userAgent: XExtractor.mobileUserAgent
    )

    static let all = [instagram, x]

    static func session(for platform: SourcePlatform) -> SiteSession? {
        all.first { $0.platform == platform }
    }

    static func loggedInPlatforms() -> Set<SourcePlatform> {
        Set(all.filter(\.isLoggedIn).map(\.platform))
    }

    var isLoggedIn: Bool {
        (HTTPCookieStorage.shared.cookies ?? []).contains(where: isSessionCookie)
    }

    func isSessionCookie(_ cookie: HTTPCookie) -> Bool {
        cookie.name == sessionCookie && !cookie.value.isEmpty && CookieSync.isCookie(cookie, inDomains: domains)
    }

    /// Hands the session the login web view established to the app's HTTP client.
    @MainActor
    func adoptWebViewSession() async {
        await CookieSync.copyWebViewCookies(inDomains: domains)
    }

    @MainActor
    func logOut() async {
        await CookieSync.clearCookies(inDomains: domains)
    }
}
