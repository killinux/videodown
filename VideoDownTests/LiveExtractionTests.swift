import AVFoundation
import XCTest
@testable import VideoDown

/// These tests hit the real sites. They document which extraction paths work today.
final class LiveExtractionTests: XCTestCase {
    func testYouTube() async throws {
        let items = try await ExtractorRegistry.shared.extract("https://youtu.be/dQw4w9WgXcQ")
        XCTAssertEqual(items.count, 1)
        let item = items[0]
        XCTAssertTrue(item.title.contains("Never Gonna Give You Up"), item.title)
        XCTAssertFalse(item.formats.isEmpty)
        XCTAssertTrue(item.formats.contains { $0.needsMux }, "expected adaptive (video+audio) formats")
        XCTAssertNotNil(item.thumbnailURL)
        XCTAssertEqual(item.duration ?? 0, 213, accuracy: 1)
    }

    func testX() async throws {
        let items = try await ExtractorRegistry.shared.extract("https://x.com/i/status/1577855540407197696")
        XCTAssertEqual(items.count, 1)
        XCTAssertFalse(items[0].formats.isEmpty)
        XCTAssertTrue(items[0].formats[0].url.host?.contains("video.twimg.com") == true)
        XCTAssertNotNil(items[0].duration)
    }

    /// What x.com's own page gives a guest: the video for a public post, a login requirement for an age-restricted one.
    /// The logged-in path reads the same kind of page, sent with the account's cookies.
    func testXPostPageAsGuest() async throws {
        func page(_ id: String) async throws -> (String, Int) {
            let (html, response) = try await HTTPClient.shared.text(URL(string: "https://x.com/i/status/\(id)")!, headers: ["User-Agent": XExtractor.mobileUserAgent])
            return (html, response.statusCode)
        }
        let source = URL(string: "https://x.com/i/status/1")!
        let (html, status) = try await page("1577855540407197696")
        let items = try XExtractor.items(fromPage: html, status: status, id: "1577855540407197696", sourceURL: source, loggedIn: false)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].formats.first?.url.host, "video.twimg.com")

        let (restricted, restrictedStatus) = try await page("1575199173472927762")
        XCTAssertThrowsError(try XExtractor.items(fromPage: restricted, status: restrictedStatus, id: "1575199173472927762", sourceURL: source, loggedIn: false)) { error in
            XCTAssertEqual(error as? ExtractorError, .loginRequired)
        }
    }

    func testTumblr() async throws {
        let items = try await ExtractorRegistry.shared.extract("https://tatianamaslanydaily.tumblr.com/post/54196191430/orphan-black-dvd-extra-behind-the-scenes")
        XCTAssertEqual(items.count, 1)
        XCTAssertTrue(items[0].formats[0].url.host?.contains("media.tumblr.com") == true)
        XCTAssertEqual(items[0].author, "tatianamaslanydaily")
    }

    func testInstagramImagePostReportsNoVideo() async throws {
        // The world-record egg is an image post, so the expected outcome is `.noVideo`.
        do {
            _ = try await ExtractorRegistry.shared.extract("https://www.instagram.com/p/BsOGulcndj-/")
            XCTFail("an image post should not yield a video")
        } catch let error as ExtractorError {
            if case .rateLimited = error { throw XCTSkip("Instagram blocks guests on this network: \(error)") }
            if error == .loginRequired { throw XCTSkip("Instagram blocks guests on this network: \(error)") }
            XCTAssertEqual(error, .noVideo)
        }
    }

    func testInstagramVideoPost() async throws {
        do {
            let items = try await ExtractorRegistry.shared.extract("https://www.instagram.com/p/aye83DjauH/")
            XCTAssertEqual(items.count, 1)
            XCTAssertFalse(items[0].formats.isEmpty)
            XCTAssertTrue(items[0].formats[0].url.absoluteString.contains(".mp4"))
        } catch let error as ExtractorError {
            if case .rateLimited = error { throw XCTSkip("Instagram blocks guests on this network: \(error)") }
            if error == .loginRequired { throw XCTSkip("Instagram blocks guests on this network: \(error)") }
            throw error
        }
    }

    func testDouyin() async throws {
        let items = try await ExtractorRegistry.shared.extract("https://v.douyin.com/L4NpDJ6/")
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "让你在几秒钟之内记住我")
        XCTAssertFalse(items[0].formats.isEmpty)
        let host = items[0].formats[0].url.host ?? ""
        XCTAssertTrue(host.contains("douyin") || host.contains("snssdk"), items[0].formats[0].url.absoluteString)
        XCTAssertEqual(items[0].duration ?? 0, 7.5, accuracy: 0.5)
    }

    func testDouyinDeletedVideoFailsFast() async throws {
        let start = Date()
        do {
            _ = try await ExtractorRegistry.shared.extract("https://www.douyin.com/video/7126745726494821640")
            XCTFail("expected notFound")
        } catch let error as ExtractorError {
            XCTAssertEqual(error, .notFound)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 30)
    }

    func testYouTubeDownloadAndMux() async throws {
        let items = try await ExtractorRegistry.shared.extract("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        guard let format = items[0].formats.filter({ $0.needsMux }).min(by: { ($0.height ?? 0) < ($1.height ?? 0) }),
              let audioURL = format.audioURL else {
            return XCTFail("no mux format")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let video = directory.appendingPathComponent("v.mp4")
        let audio = directory.appendingPathComponent("a.m4a")
        var lastProgress = 0.0
        try await MediaDownloader.download(format.url, headers: format.headers, chunked: true, expectedLength: nil, to: video) { lastProgress = $0 }
        XCTAssertEqual(lastProgress, 1)
        try await MediaDownloader.download(audioURL, headers: format.headers, chunked: true, expectedLength: nil, to: audio) { _ in }

        let merged = directory.appendingPathComponent("merged.mp4")
        try await VideoMuxer.mux(video: video, audio: audio, to: merged, expectedDuration: items[0].duration)

        let asset = AVURLAsset(url: merged)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(videoTracks.count, 1)
        XCTAssertEqual(audioTracks.count, 1)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 213, accuracy: 1.5)
        let videoRange = try await videoTracks[0].load(.timeRange)
        let audioRange = try await audioTracks[0].load(.timeRange)
        XCTAssertEqual(videoRange.duration.seconds, 213, accuracy: 1.5)
        XCTAssertEqual(audioRange.duration.seconds, 213, accuracy: 1.5)
        let size = (try FileManager.default.attributesOfItem(atPath: merged.path)[.size] as? Int64) ?? 0
        XCTAssertGreaterThan(size, 1_000_000)
    }

    // MARK: - Several downloads one after another

    @MainActor
    private func waitUntilFinished(_ job: DownloadJob, timeout: TimeInterval = 180) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while job.isActive {
            guard Date() < deadline else { return XCTFail("download still \(job.phase) after \(Int(timeout))s") }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    @MainActor
    func testTwoDownloadsInARow() async throws {
        let manager = DownloadManager()
        defer {
            for job in manager.jobs {
                if let record = manager.history.records.first(where: { $0.id == job.id.uuidString }) {
                    manager.history.delete(record)
                }
            }
        }

        let tweet = try await ExtractorRegistry.shared.extract("https://x.com/i/status/1577855540407197696")[0]
        let smallTweet = try XCTUnwrap(tweet.formats.min { ($0.bitrate ?? 0) < ($1.bitrate ?? 0) })
        let first = manager.start(item: tweet, format: smallTweet, saveToPhotos: false)
        try await waitUntilFinished(first)
        XCTAssertEqual(first.phase, .completed)

        // The next download, started after the first one finished, must run to completion too.
        let video = try await ExtractorRegistry.shared.extract("https://youtu.be/dQw4w9WgXcQ")[0]
        let smallVideo = try XCTUnwrap(video.formats.filter(\.needsMux).min { ($0.height ?? 0) < ($1.height ?? 0) })
        let second = manager.start(item: video, format: smallVideo, saveToPhotos: false)
        try await waitUntilFinished(second)
        XCTAssertEqual(second.phase, .completed)

        for job in [first, second] {
            let file = try XCTUnwrap(job.fileURL)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), file.path)
            XCTAssertEqual(job.progress, 1)
        }
        XCTAssertTrue(manager.activeJobs.isEmpty)
        manager.pruneFinishedJobs(keeping: [second.id])
        XCTAssertEqual(manager.jobs.map(\.id), [second.id])
    }

    // MARK: - YouTube community posts

    func testYouTubePostWithOnlyAnImage() async throws {
        do {
            _ = try await ExtractorRegistry.shared.extract("http://youtube.com/post/Ugkxsz1yg1_djcHwDYicDMS99W4pN0Ds2uIU?si=BHKlu-sgT_mOsv3D")
            XCTFail("this post only has an image")
        } catch let error as ExtractorError {
            XCTAssertEqual(error, .noVideoInPost(platform: "YouTube", content: "an image"))
        }
    }

    func testYouTubePostWithVideo() async throws {
        do {
            let items = try await ExtractorRegistry.shared.extract("https://www.youtube.com/post/UgkxWw9Nf4Kb453wM6hA2d9pySxjBixo0fXT")
            XCTAssertEqual(items.first?.id, "youtube-as_kxJn4Xwc")
            XCTAssertFalse(items.first?.formats.isEmpty ?? true)
        } catch ExtractorError.botCheck {
            throw XCTSkip("YouTube asked this network for a bot check")
        }
    }

    // MARK: - YouTube links bound to another network address

    /// Rewrites a signed parameter of a YouTube link, which makes YouTube's video servers answer 403.
    private static func issuedElsewhere(_ format: MediaFormat) -> MediaFormat {
        func rewrite(_ url: URL) -> URL {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.percentEncodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: #"(^|&)ip=[^&]*"#, with: "$1ip=1.2.3.4", options: .regularExpression)
            return components.url!
        }
        var copy = format
        copy.url = rewrite(format.url)
        copy.audioURL = format.audioURL.map(rewrite)
        return copy
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    private func youTubeItem() async throws -> MediaItem {
        do {
            return try await ExtractorRegistry.shared.extract("https://youtu.be/dQw4w9WgXcQ")[0]
        } catch ExtractorError.botCheck {
            throw XCTSkip("YouTube asked this network for a bot check")
        }
    }

    @MainActor
    func testRefusedYouTubeLinkIsRefreshedAndRetried() async throws {
        let item = try await youTubeItem()
        let original = try XCTUnwrap(item.formats.filter(\.needsMux).min { ($0.height ?? 0) < ($1.height ?? 0) })
        XCTAssertNotNil(MediaDownloader.issuedAddress(of: original.url), "YouTube links are expected to carry the issuing address")
        let refreshes = Counter()
        let manager = DownloadManager(refresh: { item in
            refreshes.increment()
            return try await ExtractorRegistry.shared.extract(item.sourceURL.absoluteString)
        })
        let job = manager.start(item: item, format: Self.issuedElsewhere(original), saveToPhotos: false)
        try await waitUntilFinished(job)
        defer {
            if let record = manager.history.records.first(where: { $0.id == job.id.uuidString }) { manager.history.delete(record) }
        }
        XCTAssertEqual(job.phase, .completed)
        XCTAssertEqual(refreshes.value, 1, "the refused link should have been replaced exactly once")
    }

    @MainActor
    func testYouTubeRefusalExplainsWhatToDo() async throws {
        let item = try await youTubeItem()
        let original = try XCTUnwrap(item.formats.filter(\.needsMux).min { ($0.height ?? 0) < ($1.height ?? 0) })
        let manager = DownloadManager(refresh: { item in
            var stillElsewhere = item
            stillElsewhere.formats = item.formats.map(Self.issuedElsewhere)
            return [stillElsewhere]
        })
        let job = manager.start(item: item, format: Self.issuedElsewhere(original), saveToPhotos: false)
        try await waitUntilFinished(job)
        guard case .failed(let message) = job.phase else { return XCTFail("expected a failure, got \(job.phase)") }
        XCTAssertTrue(message.contains("1.2.3.4") && message.contains("another VPN server"), message)
    }

    // MARK: - TikTok

    func testTikTok() async throws {
        let items = try await ExtractorRegistry.shared.extract("https://www.tiktok.com/@patroxofficial/video/6742501081818877190")
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].platform, .tiktok)
        XCTAssertEqual(items[0].author, "@patrox")
        XCTAssertFalse(items[0].formats.isEmpty)
        XCTAssertEqual(items[0].duration ?? 0, 27, accuracy: 1)
    }

    func testTikTokDeletedVideo() async throws {
        do {
            _ = try await ExtractorRegistry.shared.extract("https://www.tiktok.com/@moxypatch/video/7206382937372134662")
            XCTFail("the video was deleted")
        } catch let error as ExtractorError {
            XCTAssertEqual(error, .notFound)
        }
    }

    /// The media links need the page's cookies and a Referer; this goes through the app's own download path.
    @MainActor
    func testTikTokDownload() async throws {
        let item = try await ExtractorRegistry.shared.extract("https://www.tiktok.com/@barudakhb_/video/6984138651336838402")[0]
        let smallest = try XCTUnwrap(item.formats.min { ($0.contentLength ?? .max) < ($1.contentLength ?? .max) })
        let manager = DownloadManager()
        let job = manager.start(item: item, format: smallest, saveToPhotos: false)
        try await waitUntilFinished(job)
        defer {
            if let record = manager.history.records.first(where: { $0.id == job.id.uuidString }) { manager.history.delete(record) }
        }
        XCTAssertEqual(job.phase, .completed)
        let file = try XCTUnwrap(job.fileURL)
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
        XCTAssertGreaterThan(size, 500_000)
    }
}

