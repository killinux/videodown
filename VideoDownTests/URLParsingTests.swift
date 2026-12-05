import XCTest
@testable import VideoDown

final class URLParsingTests: XCTestCase {
    func testYouTubeIDs() {
        let cases = [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=RD123",
            "https://youtu.be/dQw4w9WgXcQ?si=abc",
            "https://m.youtube.com/shorts/dQw4w9WgXcQ",
            "https://www.youtube.com/embed/dQw4w9WgXcQ",
            "https://www.youtube.com/live/dQw4w9WgXcQ",
            "https://music.youtube.com/watch?v=dQw4w9WgXcQ",
        ]
        for url in cases {
            XCTAssertEqual(YouTubeExtractor.videoID(from: URL(string: url)!), "dQw4w9WgXcQ", url)
        }
        XCTAssertNil(YouTubeExtractor.videoID(from: URL(string: "https://www.youtube.com/@channel")!))
        XCTAssertNil(YouTubeExtractor.videoID(from: URL(string: "https://example.com/watch?v=dQw4w9WgXcQ")!))
    }

    func testXStatusIDs() {
        XCTAssertEqual(XExtractor.statusID(from: URL(string: "https://x.com/user/status/1577855540407197696?s=20")!), "1577855540407197696")
        XCTAssertEqual(XExtractor.statusID(from: URL(string: "https://twitter.com/i/web/status/910031516746514432")!), "910031516746514432")
        XCTAssertEqual(XExtractor.statusID(from: URL(string: "https://mobile.twitter.com/user/status/123/video/1")!), "123")
        XCTAssertNil(XExtractor.statusID(from: URL(string: "https://x.com/user")!))
    }

    func testInstagramShortcodes() {
        XCTAssertEqual(InstagramExtractor.shortcode(from: URL(string: "https://www.instagram.com/p/Chunk8-jurw/?igsh=1")!), "Chunk8-jurw")
        XCTAssertEqual(InstagramExtractor.shortcode(from: URL(string: "https://www.instagram.com/reel/Chunk8-jurw/")!), "Chunk8-jurw")
        XCTAssertEqual(InstagramExtractor.shortcode(from: URL(string: "https://www.instagram.com/someone/reel/Chunk8-jurw")!), "Chunk8-jurw")
        XCTAssertEqual(InstagramExtractor.shortcode(from: URL(string: "https://instagram.com/tv/Chunk8-jurw")!), "Chunk8-jurw")
        XCTAssertNil(InstagramExtractor.shortcode(from: URL(string: "https://www.instagram.com/someone/")!))
    }

    func testTumblrReferences() {
        let a = TumblrExtractor.postReference(from: URL(string: "https://tatianamaslanydaily.tumblr.com/post/54196191430/orphan-black")!)
        XCTAssertEqual(a?.blog, "tatianamaslanydaily")
        XCTAssertEqual(a?.id, "54196191430")
        let b = TumblrExtractor.postReference(from: URL(string: "https://www.tumblr.com/alienstookmyfux/830155943179370496/1nicdar")!)
        XCTAssertEqual(b?.blog, "alienstookmyfux")
        XCTAssertEqual(b?.id, "830155943179370496")
        let c = TumblrExtractor.postReference(from: URL(string: "https://www.tumblr.com/blog/view/staff/123456")!)
        XCTAssertEqual(c?.blog, "staff")
        XCTAssertNil(TumblrExtractor.postReference(from: URL(string: "https://www.tumblr.com/dashboard")!))
    }

    func testRegistryDetectsPlatformsInsideSharedText() {
        let registry = ExtractorRegistry.shared
        XCTAssertEqual(registry.platform(for: "Look at this https://youtu.be/dQw4w9WgXcQ !"), .youtube)
        XCTAssertEqual(registry.platform(for: "x.com/foo/status/123"), .x)
        XCTAssertEqual(registry.platform(for: "https://www.instagram.com/reel/Chunk8-jurw/"), .instagram)
        XCTAssertEqual(registry.platform(for: "https://www.tumblr.com/staff/123"), .tumblr)
        XCTAssertNil(registry.platform(for: "hello world"))
    }

    func testSyndicationTokenMatchesJavaScript() {
        // Expected values computed with Node: ((Number(id)/1e15)*Math.PI).toString(36).replace(/(0+|\.)/g,'')
        XCTAssertEqual(XExtractor.syndicationToken(for: "700207533655363584"), "1p3rltuzbzn")
        XCTAssertEqual(XExtractor.syndicationToken(for: "665052190608723968"), "1m1bmpg2m2t")
        XCTAssertEqual(XExtractor.jsRadixString(255, radix: 16), "ff")
        XCTAssertEqual(XExtractor.jsRadixString(0.5, radix: 2), "0.1")
    }

    func testFormEncoding() {
        XCTAssertEqual(HTTPClient.formEncode([("a b", "c&d=e"), ("x", "~1")]), "a%20b=c%26d%3De&x=~1")
    }

    func testDouyinIDs() {
        XCTAssertEqual(DouyinExtractor.awemeID(from: URL(string: "https://www.douyin.com/video/7126745726494821640")!), "7126745726494821640")
        XCTAssertEqual(DouyinExtractor.awemeID(from: URL(string: "https://www.iesdouyin.com/share/video/6914948781100338440/?region=CN&mid=1")!), "6914948781100338440")
        XCTAssertEqual(DouyinExtractor.awemeID(from: URL(string: "https://www.douyin.com/jingxuan?modal_id=7660875690212492466")!), "7660875690212492466")
        XCTAssertEqual(DouyinExtractor.awemeID(from: URL(string: "https://www.douyin.com/note/7126745726494821640")!), "7126745726494821640")
        XCTAssertNil(DouyinExtractor.awemeID(from: URL(string: "https://v.douyin.com/L4NpDJ6/")!))
        XCTAssertTrue(DouyinExtractor().canHandle(URL(string: "https://v.douyin.com/L4NpDJ6/")!))
        XCTAssertEqual(ExtractorRegistry.shared.platform(for: "8.63 复制打开抖音，看看【作品】 https://v.douyin.com/L4NpDJ6/ 复制此链接，打开Dou音搜索"), .douyin)
    }

    func testInstagramMediaID() {
        XCTAssertEqual(InstagramExtractor.mediaID(fromShortcode: "BsOGulcndj-"), "1949525278281554174")
        XCTAssertNil(InstagramExtractor.mediaID(fromShortcode: "bad code!"))
    }

    func testBalancedJSON() {
        let text = #"prefix "xdt_shortcode_media": {"a": {"b": "}"}, "c": [1, 2, {"d": "\"}"}]} trailing {"other": 1}"#
        XCTAssertEqual(text.balancedJSON(after: "\"xdt_shortcode_media\""), #"{"a": {"b": "}"}, "c": [1, 2, {"d": "\"}"}]}"#)
        XCTAssertNil(#""xdt_shortcode_media": null, {"x": 1}"#.balancedJSON(after: "\"xdt_shortcode_media\""))
    }

    func testInstagramEmbedFixtureYieldsVideo() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "instagram-embed", withExtension: "html"))
        let html = try String(contentsOf: url, encoding: .utf8)
        let items = try InstagramExtractor.itemsFromEmbedHTML(html, code: "aye83DjauH", sourceURL: URL(string: "https://www.instagram.com/p/aye83DjauH/")!)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].author, "@naomipq")
        XCTAssertTrue(items[0].formats[0].url.host?.contains("cdninstagram.com") == true, items[0].formats[0].url.absoluteString)
        XCTAssertTrue(items[0].formats[0].url.absoluteString.contains(".mp4"))
    }

    func testSharedLinkRoundTrip() throws {
        let link = "https://v.douyin.com/L4NpDJ6/?a=1&b=中文"
        let url = try XCTUnwrap(SharedLinkQueue.openURL(for: link))
        XCTAssertEqual(url.scheme, "videodown")
        XCTAssertEqual(SharedLinkQueue.link(fromOpenURL: url), link)
        XCTAssertNil(SharedLinkQueue.link(fromOpenURL: URL(string: "https://example.com/open?url=x")!))
    }

    // MARK: - Picking the link from what was pasted

    func testNewLinkPastedAfterOldOneWins() {
        let registry = ExtractorRegistry.shared
        let old = "https://youtu.be/dQw4w9WgXcQ"
        let next = "https://x.com/i/status/1577855540407197696"
        // Glued together, as when the new link is pasted at the end of a field that still holds the old one.
        XCTAssertEqual(registry.preferredURL(in: old + next)?.absoluteString, next)
        XCTAssertEqual(registry.platform(for: old + next), .x)
        XCTAssertEqual(registry.platform(for: old + " " + next), .x)
    }

    func testCaptionTextAroundLink() {
        let registry = ExtractorRegistry.shared
        XCTAssertEqual(registry.platform(for: "Look https://youtu.be/dQw4w9WgXcQ via https://example.com/app"), .youtube)
        XCTAssertEqual(registry.preferredURL(in: "https://v.douyin.com/L4NpDJ6/复制此链接，打开Dou音搜索")?.absoluteString, "https://v.douyin.com/L4NpDJ6/")
        XCTAssertEqual(registry.preferredURL(in: "see https://youtu.be/dQw4w9WgXcQ.")?.absoluteString, "https://youtu.be/dQw4w9WgXcQ")
        XCTAssertEqual(registry.preferredURL(in: "https://t.co/abc123")?.absoluteString, "https://t.co/abc123")
        XCTAssertNil(registry.preferredURL(in: "no links here"))
    }

    func testContentRangeTotal() {
        XCTAssertEqual(MediaDownloader.totalLength(fromContentRange: "bytes 0-1023/146515"), 146515)
        XCTAssertEqual(MediaDownloader.totalLength(fromContentRange: "bytes */80911999"), 80911999)
        XCTAssertNil(MediaDownloader.totalLength(fromContentRange: "bytes 0-1023/*"))
    }

    func testProgressThrottleForwardsCoarseStepsAndTheEnd() {
        let throttle = ProgressThrottle(step: 0.01)
        var forwarded: [Double] = []
        for step in 0...10_000 {
            let value = Double(step) / 10_000
            if throttle.shouldForward(value) { forwarded.append(value) }
        }
        XCTAssertLessThanOrEqual(forwarded.count, 102)
        XCTAssertGreaterThanOrEqual(forwarded.count, 99)
        XCTAssertEqual(forwarded.last, 1)
    }

    // MARK: - YouTube community posts

    func testYouTubePostLinks() {
        let shared = URL(string: "http://youtube.com/post/Ugkxsz1yg1_djcHwDYicDMS99W4pN0Ds2uIU?si=BHKlu-sgT_mOsv3D")!
        XCTAssertEqual(YouTubeExtractor.postID(from: shared), "Ugkxsz1yg1_djcHwDYicDMS99W4pN0Ds2uIU")
        XCTAssertNil(YouTubeExtractor.videoID(from: shared))
        XCTAssertTrue(YouTubeExtractor().canHandle(shared))
        XCTAssertEqual(ExtractorRegistry.shared.platform(for: shared.absoluteString), .youtube)
        let legacy = URL(string: "https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ/community?lb=UgkxWw9Nf4Kb453wM6hA2d9pySxjBixo0fXT")!
        XCTAssertEqual(YouTubeExtractor.postID(from: legacy), "UgkxWw9Nf4Kb453wM6hA2d9pySxjBixo0fXT")
        XCTAssertNil(YouTubeExtractor.postID(from: URL(string: "https://www.youtube.com/@mkbhd/posts")!))
    }

    func testPostContentDescription() throws {
        func post(_ text: String) throws -> JSON { try JSON(data: Data(text.utf8)) }
        XCTAssertEqual(YouTubeExtractor.describePostContent(try post(#"{"backstagePostRenderer":{"backstageAttachment":{"backstageImageRenderer":{}}}}"#)), "an image")
        XCTAssertEqual(YouTubeExtractor.describePostContent(try post(#"{"backstagePostRenderer":{"backstageAttachment":{"postMultiImageRenderer":{"images":[{"backstageImageRenderer":{}}]}}}}"#)), "images")
        XCTAssertEqual(YouTubeExtractor.describePostContent(try post(#"{"backstagePostRenderer":{"backstageAttachment":{"pollRenderer":{}}}}"#)), "a poll")
        XCTAssertEqual(YouTubeExtractor.describePostContent(try post(#"{"backstagePostRenderer":{"contentText":{}}}"#)), "text")
    }

    func testPagesThatAreNotVideosGetASpecificMessage() async {
        for (link, site) in [("https://www.youtube.com/@mkbhd", "YouTube"), ("https://x.com/someone", "X"), ("https://www.instagram.com/someone/", "Instagram")] {
            do {
                _ = try await ExtractorRegistry.shared.extract(link)
                XCTFail("\(link) is not a video")
            } catch let error as ExtractorError {
                XCTAssertEqual(error, .unsupportedPage(site), link)
            } catch {
                XCTFail("\(link): \(error)")
            }
        }
    }

    // MARK: - Refused downloads

    func testRefusalErrors() {
        XCTAssertTrue(DownloadError.httpStatus(403).isRefusal)
        XCTAssertTrue(DownloadError.httpStatus(410).isRefusal)
        XCTAssertFalse(DownloadError.httpStatus(404).isRefusal)
        let message = DownloadError.refusedByYouTube(address: "1.2.3.4", client: "IOS").localizedDescription
        XCTAssertTrue(message.contains("1.2.3.4") && message.contains("another VPN server") && message.contains("IOS"), message)
        let clientLink = URL(string: "https://rr1.googlevideo.com/videoplayback?c=ANDROID_VR&ip=1.2.3.4")!
        XCTAssertEqual(MediaDownloader.issuingClient(of: clientLink), "ANDROID_VR")
        let link = URL(string: "https://rr1.googlevideo.com/videoplayback?expire=1&ip=2408%3A8000%3A%3A1&id=o-A")!
        XCTAssertEqual(MediaDownloader.issuedAddress(of: link), "2408:8000::1")
        XCTAssertNil(MediaDownloader.issuedAddress(of: URL(string: "https://example.com/a.mp4")!))
    }

    func testMatchingFormatAfterRefresh() {
        func format(_ id: String, _ label: String, _ height: Int?, _ path: String) -> MediaFormat {
            MediaFormat(id: id, label: label, url: URL(string: "https://example.com/\(path)")!, height: height)
        }
        let original = format("yt-136+140", "720p", 720, "old")
        let fresh = MediaItem(id: "youtube-x", platform: .youtube, sourceURL: URL(string: "https://youtu.be/x")!, title: "x",
                              author: nil, thumbnailURL: nil, duration: nil,
                              formats: [format("yt-137+140", "1080p", 1080, "a"), format("yt-136+140", "720p", 720, "b")])
        XCTAssertEqual(DownloadManager.matchingFormat(original, in: [fresh], itemID: "youtube-x")?.url.lastPathComponent, "b")
        let relabelled = format("other", "720p", 720, "old")
        XCTAssertEqual(DownloadManager.matchingFormat(relabelled, in: [fresh], itemID: "youtube-x")?.url.lastPathComponent, "b")
        let unknown = format("other", "4K", 2160, "old")
        XCTAssertEqual(DownloadManager.matchingFormat(unknown, in: [fresh], itemID: "youtube-x")?.url.lastPathComponent, "a")
        XCTAssertNil(DownloadManager.matchingFormat(original, in: [], itemID: "youtube-x"))
    }

    // MARK: - TikTok

    func testTikTokLinks() {
        let id = "6984138651336838402"
        for link in ["https://www.tiktok.com/@barudakhb_/video/\(id)?is_from_webapp=1&sender_device=pc",
                     "https://m.tiktok.com/v/\(id).html",
                     "https://www.tiktok.com/embed/v2/\(id)",
                     "https://tiktok.com/@someone/photo/\(id)"] {
            XCTAssertEqual(TikTokExtractor.videoID(from: URL(string: link)!), id, link)
            XCTAssertTrue(TikTokExtractor().canHandle(URL(string: link)!), link)
        }
        for short in ["https://vm.tiktok.com/ZMabcdef/", "https://vt.tiktok.com/ZSabcdef/", "https://www.tiktok.com/t/ZTabcdef/"] {
            XCTAssertNil(TikTokExtractor.videoID(from: URL(string: short)!), short)
            XCTAssertTrue(TikTokExtractor().canHandle(URL(string: short)!), short)
        }
        XCTAssertFalse(TikTokExtractor().canHandle(URL(string: "https://www.tiktok.com/@someone")!))
        XCTAssertTrue(TikTokExtractor().isSiteURL(URL(string: "https://www.tiktok.com/@someone")!))
        XCTAssertEqual(ExtractorRegistry.shared.platform(for: "Check out this video https://vm.tiktok.com/ZMabcdef/ #fyp"), .tiktok)
    }

    private func tikTokPage(_ detail: String) -> String {
        #"<html><script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">{"__DEFAULT_SCOPE__":{"webapp.video-detail":"# + detail + "}}</script></html>"
    }

    func testTikTokPageParsing() throws {
        let page = tikTokPage(#"{"statusCode":0,"itemInfo":{"itemStruct":{"id":"1","desc":"Hello\nworld","author":{"uniqueId":"maker"},"video":{"duration":18,"cover":"https://p16.tiktokcdn.com/c.jpg","bitrateInfo":[{"GearName":"adapt_540_1","CodecType":"h265_hvc1","Bitrate":331608,"PlayAddr":{"Width":540,"Height":960,"DataSize":779569,"UrlList":["https://v16-webapp-prime.tiktok.com/h265.mp4"]}},{"GearName":"normal_540_0","CodecType":"h264","Bitrate":989516,"PlayAddr":{"Width":540,"Height":960,"DataSize":2326230,"UrlList":["https://v19.tiktokcdn.com/a.mp4","https://v16-webapp-prime.tiktok.com/h264.mp4"]}}]}}}}"#)
        let item = try TikTokExtractor.item(fromPage: page, id: "1", sourceURL: URL(string: "https://www.tiktok.com/@maker/video/1")!)
        XCTAssertEqual(item.title, "Hello")
        XCTAssertEqual(item.author, "@maker")
        XCTAssertEqual(item.duration, 18)
        XCTAssertEqual(item.formats.count, 2)
        XCTAssertEqual(item.formats[0].url.absoluteString, "https://v16-webapp-prime.tiktok.com/h264.mp4", "H.264 first, web player CDN preferred")
        XCTAssertEqual(item.formats[0].headers["Referer"], "https://www.tiktok.com/")
        XCTAssertTrue(item.formats[0].label.hasPrefix("540p"))

        let cases: [(String, ExtractorError)] = [
            (#"{"statusCode":10204,"statusMsg":"author_invalid,status_deleted"}"#, .notFound),
            (#"{"statusCode":10216}"#, .loginRequired),
            (#"{"statusCode":0,"itemInfo":{"itemStruct":{"id":"1","imagePost":{"images":[]},"video":{}}}}"#, .noVideoInPost(platform: "TikTok", content: "photos")),
        ]
        for (detail, expected) in cases {
            XCTAssertThrowsError(try TikTokExtractor.item(fromPage: tikTokPage(detail), id: "1", sourceURL: URL(string: "https://www.tiktok.com/@x/video/1")!)) { error in
                XCTAssertEqual(error as? ExtractorError, expected, detail)
            }
        }
    }
}

