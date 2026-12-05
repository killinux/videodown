import XCTest
@testable import VideoDown

/// Reading X posts from x.com pages, and which failure is reported. Offline: saved pages and hand-written results.
final class XPageTests: XCTestCase {
    private let source = URL(string: "https://x.com/oshtru/status/1577855540407197696")!

    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "html"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func result(_ text: String) throws -> JSON {
        try JSON(data: Data(text.utf8))
    }

    private func assertThrows(_ expected: ExtractorError, _ expression: @autoclosure () throws -> some Any, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            XCTAssertEqual(error as? ExtractorError, expected, file: file, line: line)
        }
    }

    // MARK: - Embedded responses

    func testJavaScriptStringLiterals() throws {
        let page = #"<script>$R[1]={key:"pyHCkM{\"restId\":\"1\"}",value:"{\"data\":{\"s\":\"\x3Cb> \\u00e9 \u{1F600}😀 it\'s\\n\"}}"};x="{\"data\":2}"</script>"#
        let literals = page.javaScriptStringLiterals(beginningWith: #"{\"data\":"#)
        XCTAssertEqual(literals.count, 2, "the key literal does not start with the prefix")
        XCTAssertEqual(try result(literals[0]).data.s.string, "<b> é 😀😀 it's\n")
        XCTAssertEqual(literals[1], #"{"data":2}"#)
        XCTAssertEqual(#"x="{\"data\":1"#.javaScriptStringLiterals(beginningWith: #"{\"data\":"#), [], "an unterminated literal is ignored")
    }

    // MARK: - Saved pages (guest)

    func testPostWithPhotoAndVideo() throws {
        let items = try XExtractor.items(fromPage: try fixture("x-status-video"), status: 200, id: "1577855540407197696", sourceURL: source, loggedIn: false)
        XCTAssertEqual(items.count, 1, "only the video becomes an item, not the photo next to it")
        let item = items[0]
        XCTAssertEqual(item.id, "x-1577855540407197696-0", "same id as from the syndication API")
        XCTAssertEqual(item.author, "@oshtru")
        XCTAssertEqual(item.title, "gm ✨️ now I can post image and video. nice update.")
        XCTAssertEqual(item.duration ?? 0, 30.03, accuracy: 0.01)
        XCTAssertEqual(item.formats.map(\.bitrate), [2_176_000, 950_000, 632_000])
        XCTAssertEqual(item.formats.first?.label, "720×900 · 2176 kbps")
        XCTAssertTrue(item.formats.allSatisfy { $0.url.host == "video.twimg.com" && $0.url.path.hasSuffix(".mp4") })
        XCTAssertEqual(item.thumbnailURL?.host, "pbs.twimg.com")
    }

    func testAgeRestrictedPost() throws {
        let html = try fixture("x-status-age-restricted")
        assertThrows(.loginRequired, try XExtractor.items(fromPage: html, status: 200, id: "1575199173472927762", sourceURL: source, loggedIn: false))
        // A request with session cookies that still gets the guest notice means X no longer accepts the session.
        assertThrows(.upstream(XExtractor.expiredLoginMessage),
                     try XExtractor.items(fromPage: html, status: 200, id: "1575199173472927762", sourceURL: source, loggedIn: true))
    }

    func testMissingPost() throws {
        assertThrows(.notFound, try XExtractor.items(fromPage: try fixture("x-status-missing"), status: 404, id: "1234567890123456789", sourceURL: source, loggedIn: false))
        assertThrows(.notFound, try XExtractor.items(fromPage: "<html></html>", status: 404, id: "1", sourceURL: source, loggedIn: true))
        assertThrows(.parsing("X page data"), try XExtractor.items(fromPage: "<html></html>", status: 200, id: "1", sourceURL: source, loggedIn: true))
    }

    // MARK: - Results for a logged-in account

    private let video = #"{"type":"video","media_url_https":"https://pbs.twimg.com/t.jpg","original_info":{"width":1280,"height":720},"video_info":{"duration_millis":5000,"variants":[{"content_type":"application/x-mpegURL","url":"https://video.twimg.com/pl/a.m3u8"},{"bitrate":256000,"content_type":"video/mp4","url":"https://video.twimg.com/vid/480x270/a.mp4"},{"bitrate":2176000,"content_type":"video/mp4","url":"https://video.twimg.com/vid/1280x720/b.mp4"}]}}"#

    func testPostWithLimitedVisibility() throws {
        let wrapped = try result(#"{"__typename":"TweetWithVisibilityResults","tweet":{"rest_id":"9","core":{"user_results":{"result":{"core":{"screen_name":"maker"}}}},"details":{"full_text":"Look https://t.co/x"},"media_entities2":[\#(video)]}}"#)
        let items = try XExtractor.items(fromTweetResult: wrapped, id: "9", sourceURL: source, loggedIn: true)
        XCTAssertEqual(items.map(\.title), ["Look"])
        XCTAssertEqual(items[0].author, "@maker")
        XCTAssertEqual(items[0].duration, 5)
        XCTAssertEqual(items[0].formats.map(\.label), ["1280×720 · 2176 kbps", "480×270 · 256 kbps"], "MP4 only, best first")
    }

    func testVideoInQuotedPost() throws {
        let quoting = try result(#"{"__typename":"Tweet","rest_id":"9","details":{"full_text":"so good"},"media_entities2":[],"quoted_tweet_results":{"result":{"__typename":"Tweet","media_entities2":[\#(video)]}}}"#)
        XCTAssertEqual(try XExtractor.items(fromTweetResult: quoting, id: "9", sourceURL: source, loggedIn: true).map(\.title), ["so good"])
        let photos = try result(#"{"__typename":"Tweet","rest_id":"9","media_entities2":[{"type":"photo","media_url_https":"https://pbs.twimg.com/p.jpg"}]}"#)
        assertThrows(.noVideo, try XExtractor.items(fromTweetResult: photos, id: "9", sourceURL: source, loggedIn: true))
        let withheld = try result(#"{"__typename":"Tweet","rest_id":"9","media_entities2":[{"type":"video","video_info":{"variants":[{"content_type":"application/x-mpegURL","url":"https://video.twimg.com/pl/a.m3u8"}]}}]}"#)
        XCTAssertThrowsError(try XExtractor.items(fromTweetResult: withheld, id: "9", sourceURL: source, loggedIn: true)) { error in
            guard case .upstream = error as? ExtractorError else { return XCTFail("\(error)") }
        }
    }

    func testNoticesInPlaceOfPosts() throws {
        let protected = try result(#"{"__typename":"TweetTombstone","tombstone":{"text":{"text":"You’re unable to view this Post because this account owner limits who can view their Posts. Learn more"}}}"#)
        assertThrows(.upstream("X: You’re unable to view this Post because this account owner limits who can view their Posts."),
                     try XExtractor.items(fromTweetResult: protected, id: "9", sourceURL: source, loggedIn: true))
        assertThrows(.loginRequired, try XExtractor.items(fromTweetResult: protected, id: "9", sourceURL: source, loggedIn: false))

        let deleted = try result(#"{"__typename":"TweetTombstone","tombstone":{"text":{"text":"This Post was deleted by the Post author. Learn more"}}}"#)
        assertThrows(.notFound, try XExtractor.items(fromTweetResult: deleted, id: "9", sourceURL: source, loggedIn: true))

        let unavailable = try result(#"{"__typename":"TweetUnavailable","unavailable_reason":"Protected"}"#)
        assertThrows(.loginRequired, try XExtractor.items(fromTweetResult: unavailable, id: "9", sourceURL: source, loggedIn: false))
        XCTAssertThrowsError(try XExtractor.items(fromTweetResult: unavailable, id: "9", sourceURL: source, loggedIn: true)) { error in
            guard case .upstream(let message) = error as? ExtractorError else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("protected"), message)
        }
        let loggedOut = try result(#"{"__typename":"TweetUnavailable","reason":"NsfwLoggedOut"}"#)
        assertThrows(.upstream(XExtractor.expiredLoginMessage), try XExtractor.items(fromTweetResult: loggedOut, id: "9", sourceURL: source, loggedIn: true))
    }

    // MARK: - Reporting

    func testWhichFailureIsReported() {
        XCTAssertEqual(XExtractor.explanation(for: [.loginRequired, .noVideo, .loginRequired], accountAnswer: nil), .noVideo,
                       "a source that saw the post without a video settles it")
        XCTAssertEqual(XExtractor.explanation(for: [.notFound, .upstream("fxtwitter returned HTTP 500."), .loginRequired], accountAnswer: nil), .loginRequired)
        XCTAssertEqual(XExtractor.explanation(for: [.notFound, .notFound], accountAnswer: nil), .notFound)
        let told = ExtractorError.upstream("X: You’re unable to view this Post because this account owner limits who can view their Posts.")
        XCTAssertEqual(XExtractor.explanation(for: [.loginRequired, told, .loginRequired], accountAnswer: told), told,
                       "what X told the logged-in account beats the guest sources")
        XCTAssertEqual(XExtractor.explanation(for: [.upstream("a"), .upstream("b")], accountAnswer: nil), .upstream("a"))
    }

    // MARK: - Sessions

    func testSessionCookiesBelongToTheSite() throws {
        func cookie(_ name: String, _ domain: String) throws -> HTTPCookie {
            try XCTUnwrap(HTTPCookie(properties: [.name: name, .value: "v", .domain: domain, .path: "/"]))
        }
        XCTAssertTrue(SiteSession.x.isSessionCookie(try cookie("auth_token", ".x.com")))
        XCTAssertTrue(SiteSession.x.isSessionCookie(try cookie("auth_token", "twitter.com")))
        XCTAssertFalse(SiteSession.x.isSessionCookie(try cookie("auth_token", ".netflix.com")), "a domain that merely ends in x.com")
        XCTAssertFalse(SiteSession.x.isSessionCookie(try cookie("ct0", ".x.com")))
        XCTAssertTrue(SiteSession.instagram.isSessionCookie(try cookie("sessionid", ".instagram.com")))
        XCTAssertFalse(SiteSession.instagram.isSessionCookie(try cookie("sessionid", ".cdninstagram.com")))
        XCTAssertEqual(SiteSession.session(for: .x)?.sessionCookie, "auth_token")
        XCTAssertNil(SiteSession.session(for: .youtube))
    }
}
