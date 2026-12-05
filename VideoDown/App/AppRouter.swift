import Foundation
import Observation

/// Links arriving from the Share Extension or the `videodown://` URL scheme, waiting for the Download tab.
@Observable
@MainActor
final class AppRouter {
    enum Tab: Hashable { case download, library }

    var selectedTab: Tab = .download
    var pendingLink: String?

    func handle(openURL url: URL) {
        guard let link = SharedLinkQueue.link(fromOpenURL: url) else { return }
        deliver(link)
    }

    /// Picks up links the Share Extension queued while the app was not running.
    func drainSharedQueue() {
        if let link = SharedLinkQueue.drain().last {
            deliver(link)
        }
    }

    private func deliver(_ link: String) {
        pendingLink = link
        selectedTab = .download
    }
}
