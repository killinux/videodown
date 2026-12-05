import XCTest
@testable import VideoDown

@MainActor
final class HomeViewModelTests: XCTestCase {
    private func item(_ id: String) -> MediaItem {
        MediaItem(
            id: id, platform: .youtube, sourceURL: URL(string: "https://youtu.be/\(id)")!, title: id,
            author: nil, thumbnailURL: nil, duration: nil,
            formats: [MediaFormat(id: "\(id)-f", label: "720p", url: URL(string: "https://example.com/\(id).mp4")!)]
        )
    }

    func testFieldIsEmptiedAfterSuccessSoTheNextLinkGoesIntoACleanField() async {
        let video = item("a")
        let model = HomeViewModel(extractor: { _ in [video] })
        model.urlText = "https://youtu.be/aaaaaaaaaaa"
        await model.extract()
        XCTAssertEqual(model.items.map(\.id), ["a"])
        XCTAssertEqual(model.urlText, "")
        XCTAssertNil(model.errorMessage)
    }

    func testVideoDownloadedBeforeGetsAFreshDownloadButton() async {
        let video = item("a")
        let model = HomeViewModel(extractor: { _ in [video] })
        model.urlText = "https://youtu.be/aaaaaaaaaaa"
        await model.extract()
        model.setJobID(UUID(), for: video) // the user downloaded it

        model.urlText = "https://youtu.be/aaaaaaaaaaa"
        await model.extract()
        XCTAssertNil(model.jobID(for: video), "a new extraction must not show the previous download's state")
    }

    func testFieldIsKeptWhenExtractionFails() async {
        let model = HomeViewModel(extractor: { _ in throw ExtractorError.notFound })
        model.urlText = "https://youtu.be/aaaaaaaaaaa"
        await model.extract()
        XCTAssertEqual(model.urlText, "https://youtu.be/aaaaaaaaaaa")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.items.isEmpty)
    }

    func testLoginIsOfferedWhenAnAccountCouldHelp() async {
        let model = HomeViewModel(extractor: { _ in throw ExtractorError.loginRequired })
        model.urlText = "https://x.com/someone/status/1575199173472927762"
        await model.extract()
        XCTAssertEqual(model.loginSuggestion, .x)
        model.clear()
        XCTAssertNil(model.loginSuggestion)

        let missing = HomeViewModel(extractor: { _ in throw ExtractorError.notFound })
        missing.urlText = "https://x.com/someone/status/1"
        await missing.extract()
        XCTAssertNil(missing.loginSuggestion, "logging in does not bring back a deleted post")

        let youTube = HomeViewModel(extractor: { _ in throw ExtractorError.loginRequired })
        youTube.urlText = "https://youtu.be/aaaaaaaaaaa"
        await youTube.extract()
        XCTAssertNil(youTube.loginSuggestion, "the app has no YouTube login")

        XCTAssertEqual(HomeViewModel.loginSuggestion(after: ExtractorError.rateLimited("Instagram"), link: "https://www.instagram.com/p/aye83DjauH/"), .instagram)
        XCTAssertNil(HomeViewModel.loginSuggestion(after: URLError(.timedOut), link: "https://x.com/someone/status/1"), "network trouble is not about the account")
    }
}
