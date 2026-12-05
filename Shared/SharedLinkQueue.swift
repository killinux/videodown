import Foundation

/// Links handed over by the Share Extension, stored in the App Group so the main app can pick them up.
enum SharedLinkQueue {
    static let urlScheme = "videodown"
    private static let key = "pendingLinks"

    /// `group.<app bundle id>`; the extension's bundle id is the app's plus `.share`.
    static var suiteName: String {
        var identifier = Bundle.main.bundleIdentifier ?? "com.zappy.videodown"
        if identifier.hasSuffix(".share") { identifier.removeLast(".share".count) }
        return "group." + identifier
    }

    private static var defaults: UserDefaults? { UserDefaults(suiteName: suiteName) }

    static func enqueue(_ link: String) {
        guard let defaults else { return }
        var links = defaults.stringArray(forKey: key) ?? []
        links.removeAll { $0 == link }
        links.append(link)
        defaults.set(Array(links.suffix(10)), forKey: key)
    }

    /// Returns and clears the queued links, oldest first.
    static func drain() -> [String] {
        guard let defaults else { return [] }
        let links = defaults.stringArray(forKey: key) ?? []
        defaults.removeObject(forKey: key)
        return links
    }

    /// The URL that opens the main app with a link: `videodown://open?url=...`.
    static func openURL(for link: String) -> URL? {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "url", value: link)]
        return components.url
    }

    static func link(fromOpenURL url: URL) -> String? {
        guard url.scheme?.lowercased() == urlScheme else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "url" }?.value
    }
}
