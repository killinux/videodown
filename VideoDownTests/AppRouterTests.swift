import XCTest
@testable import VideoDown

@MainActor
final class AppRouterTests: XCTestCase {
    func testOpenURLDeliversLinkAndSwitchesTab() {
        let router = AppRouter()
        router.selectedTab = .library
        router.handle(openURL: URL(string: "videodown://open?url=https%3A%2F%2Fyoutu.be%2FdQw4w9WgXcQ")!)
        XCTAssertEqual(router.pendingLink, "https://youtu.be/dQw4w9WgXcQ")
        XCTAssertEqual(router.selectedTab, .download)
    }

    func testForeignURLIsIgnored() {
        let router = AppRouter()
        router.handle(openURL: URL(string: "https://example.com/open?url=x")!)
        XCTAssertNil(router.pendingLink)
    }

    func testSharedQueueRoundTrip() {
        _ = SharedLinkQueue.drain()
        SharedLinkQueue.enqueue("https://x.com/i/status/1")
        SharedLinkQueue.enqueue("https://x.com/i/status/2")
        SharedLinkQueue.enqueue("https://x.com/i/status/1")
        XCTAssertEqual(SharedLinkQueue.drain(), ["https://x.com/i/status/2", "https://x.com/i/status/1"])
        XCTAssertEqual(SharedLinkQueue.drain(), [])
    }
}
