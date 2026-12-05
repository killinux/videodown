import XCTest

/// Drives the real UI with the default settings: fetch a link, download it, then do what a person
/// does next (play, share, open the Library) and make sure the app keeps responding throughout.
final class DownloadFlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launchApp(arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += arguments
        addUIInterruptionMonitor(withDescription: "Permission alert") { alert in
            // Some system alerts label more than one button the same way; any of them will do.
            for title in ["Allow Full Access", "Allow", "OK", "允许完全访问", "允许", "好"] where alert.buttons[title].firstMatch.exists {
                alert.buttons[title].firstMatch.tap()
                return true
            }
            return false
        }
        app.launch()
        return app
    }

    /// Saves a screenshot and the element tree when the runner has VIDEODOWN_ARTIFACTS set
    /// (pass TEST_RUNNER_VIDEODOWN_ARTIFACTS=<dir> to xcodebuild).
    private func record(_ app: XCUIApplication, _ label: String) {
        guard let directory = ProcessInfo.processInfo.environment["VIDEODOWN_ARTIFACTS"] else { return }
        let testName = name.components(separatedBy: " ").last?.trimmingCharacters(in: CharacterSet(charactersIn: "]")) ?? "test"
        let base = URL(fileURLWithPath: directory).appendingPathComponent("\(testName)-\(label)")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: base.appendingPathExtension("png"))
        try? app.debugDescription.write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
    }

    /// Scrolls back to the top so the input field is not hidden under the navigation bar.
    private func scrollToTop(_ app: XCUIApplication) {
        app.swipeDown()
        app.swipeDown()
        // A tap while the scroll view is still bouncing only stops the scrolling.
        Thread.sleep(forTimeInterval: 1)
    }

    /// Fetches a link and waits for the result card. YouTube's per-IP bot check is outside the
    /// app's control, so it skips the test instead of failing it.
    private func fetch(_ link: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) throws {
        scrollToTop(app)
        let field = app.textFields["urlField"]
        XCTAssertTrue(field.waitForExistence(timeout: 15), file: file, line: line)
        if app.buttons["clearButton"].exists { app.buttons["clearButton"].tap() }
        field.tap()
        field.typeText(link)
        app.buttons["getVideoButton"].tap()
        // Get Video hides the keyboard first thing; if the keyboard stays, the tap never reached the button.
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3), "Get Video did not respond to the tap", file: file, line: line)
        let botCheck = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "not a bot")).firstMatch
        let verification = app.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "human verification")).firstMatch
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            if app.buttons["downloadButton"].exists { return }
            if botCheck.exists { throw XCTSkip("YouTube asked this network for a bot check") }
            if verification.exists { throw XCTSkip("The site asked this network for a human verification") }
            Thread.sleep(forTimeInterval: 0.5)
        }
        record(app, "fetch")
        XCTFail("the video info never loaded", file: file, line: line)
    }

    private func downloadAndWait(in app: XCUIApplication, timeout: TimeInterval = 300, file: StaticString = #filePath, line: UInt = #line) {
        app.buttons["downloadButton"].tap()
        let completed = app.descendants(matching: .any)["downloadCompleted"]
        if !completed.waitForExistence(timeout: timeout) { record(app, "download") }
        XCTAssertTrue(completed.exists, "the download never completed", file: file, line: line)
    }

    /// Typing must reach the field quickly.
    private func assertResponsive(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let started = Date()
        scrollToTop(app)
        let field = app.textFields["urlField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the input field is gone", file: file, line: line)
        XCTAssertTrue(field.isHittable, "the input field cannot be tapped", file: file, line: line)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), "tapping the input field did not bring up the keyboard", file: file, line: line)
        field.typeText("abc")
        XCTAssertEqual(field.value as? String, "abc", "typing did not reach the field", file: file, line: line)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        // Return on the now empty field hides the keyboard, which would otherwise cover the tab bar.
        field.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard did not go away", file: file, line: line)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20, "the app responded too slowly", file: file, line: line)
    }

    private func closePlayer(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let done = app.buttons["playerDoneButton"]
        XCTAssertTrue(done.waitForExistence(timeout: 15), "the player did not open", file: file, line: line)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 10), "the player did not close", file: file, line: line)
    }

    /// Play, share, and open the file from the Library, as a person would right after a download.
    private func useDownloadedVideo(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let play = app.buttons["playButton"]
        XCTAssertTrue(play.waitForExistence(timeout: 10), file: file, line: line)
        play.tap()
        closePlayer(app, file: file, line: line)

        // The share sheet runs out of process and has no close button: dismiss it by tapping above it.
        app.buttons["shareButton"].tap()
        Thread.sleep(forTimeInterval: 2)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        XCTAssertTrue(play.waitForExistence(timeout: 10), file: file, line: line)
        play.tap()
        closePlayer(app, file: file, line: line)

        let libraryTab = app.tabBars.buttons["Library"].exists ? app.tabBars.buttons["Library"] : app.buttons["Library"]
        libraryTab.tap()
        let entry = app.descendants(matching: .any)["libraryRecord"].firstMatch
        if !entry.waitForExistence(timeout: 10) { record(app, "library") }
        XCTAssertTrue(entry.exists, "the download is missing from the Library", file: file, line: line)
        entry.tap()
        closePlayer(app, file: file, line: line)
        let downloadTab = app.tabBars.buttons["Download"].exists ? app.tabBars.buttons["Download"] : app.buttons["Download"]
        downloadTab.tap()
    }

    private func runFullFlow(_ link: String, arguments: [String] = []) throws {
        let app = launchApp(arguments: arguments)
        try fetch(link, in: app)
        assertResponsive(app)
        downloadAndWait(in: app)
        assertResponsive(app)
        XCTAssertTrue(app.descendants(matching: .any)["downloadCompleted"].exists, "the completed card was reset")
        useDownloadedVideo(app)
        assertResponsive(app)
    }

    func testX() throws { try runFullFlow("https://x.com/i/status/1577855540407197696") }

    func testYouTube() throws { try runFullFlow("https://youtu.be/dQw4w9WgXcQ") }

    func testYouTubePostWithVideo() throws { try runFullFlow("https://www.youtube.com/post/UgkxWw9Nf4Kb453wM6hA2d9pySxjBixo0fXT") }

    func testDouyin() throws { try runFullFlow("https://v.douyin.com/L4NpDJ6/") }

    func testDouyinThroughWebView() throws {
        try runFullFlow("https://www.douyin.com/video/7660875690212492466", arguments: ["-VideoDownForceDouyinWebView", "YES"])
    }

    func testInstagram() throws { try runFullFlow("https://www.instagram.com/p/aye83DjauH/") }

    func testTikTok() throws { try runFullFlow("https://www.tiktok.com/@barudakhb_/video/6984138651336838402") }

    func testTumblrLargeFile() throws {
        try runFullFlow("https://tatianamaslanydaily.tumblr.com/post/54196191430/orphan-black-dvd-extra-behind-the-scenes")
    }

    /// The ⚙ menu opens X's own login page in a sheet; cancelling it leaves the app usable.
    func testXLoginSheet() throws {
        let app = launchApp()
        let menu = app.buttons["settingsMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        let login = app.buttons["Log in to X…"]
        XCTAssertTrue(login.waitForExistence(timeout: 5), "the menu has no X login")
        XCTAssertTrue(app.buttons["Log in to Instagram…"].exists, "the menu lost the Instagram login")
        login.tap()
        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 15), "the login sheet did not open")
        let usernameField = webView.textFields.firstMatch
        if !usernameField.waitForExistence(timeout: 30) { record(app, "x-login") }
        XCTAssertTrue(usernameField.exists, "X's login form did not load")
        app.navigationBars.buttons["Cancel"].tap()
        XCTAssertTrue(webView.waitForNonExistence(timeout: 10), "the login sheet did not close")
        assertResponsive(app)
    }

    func testTwoDownloadsBackToBack() throws {
        let app = launchApp()
        try fetch("https://x.com/i/status/1577855540407197696", in: app)
        downloadAndWait(in: app)
        assertResponsive(app)
        try fetch("https://youtu.be/dQw4w9WgXcQ", in: app)
        downloadAndWait(in: app)
        assertResponsive(app)
        app.buttons["againButton"].tap()
        XCTAssertTrue(app.buttons["downloadButton"].waitForExistence(timeout: 10), "tapping Again had no effect")
    }
}
