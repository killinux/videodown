import UIKit
import XCTest
@testable import VideoDown

/// Runs the Douyin web view path inside the app (with a real window), then checks that the
/// window is left exactly as it was.
@MainActor
final class WebViewPathTests: XCTestCase {
    private func windowSnapshot() -> [String] {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .map { window in
                let subviews = window.subviews.map { String(describing: type(of: $0)) }.joined(separator: ",")
                return "\(type(of: window)) key=\(window.isKeyWindow) hidden=\(window.isHidden) level=\(window.windowLevel.rawValue) subviews=[\(subviews)]"
            }
    }

    func testDouyinWebViewPathLeavesWindowUntouched() async throws {
        UserDefaults.standard.set(true, forKey: "VideoDownForceDouyinWebView")
        UserDefaults.standard.set(true, forKey: "VideoDownWebViewLog")
        defer {
            UserDefaults.standard.removeObject(forKey: "VideoDownForceDouyinWebView")
            UserDefaults.standard.removeObject(forKey: "VideoDownWebViewLog")
        }
        let before = windowSnapshot()
        print("[WebViewPathTests] windows before:\n  " + before.joined(separator: "\n  "))

        let started = Date()
        do {
            let items = try await ExtractorRegistry.shared.extract("https://www.douyin.com/video/7660875690212492466")
            print("[WebViewPathTests] extracted \(items.first?.title ?? "-") formats=\(items.first?.formats.count ?? 0) in \(Int(Date().timeIntervalSince(started)))s")
        } catch {
            print("[WebViewPathTests] failed after \(Int(Date().timeIntervalSince(started)))s: \(error)")
        }

        try await Task.sleep(nanoseconds: 1_000_000_000)
        let after = windowSnapshot()
        print("[WebViewPathTests] windows after:\n  " + after.joined(separator: "\n  "))
        XCTAssertEqual(before, after, "the web view path changed the app's windows")
    }
}
