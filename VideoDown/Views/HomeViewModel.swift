import Foundation
import Observation

@Observable
@MainActor
final class HomeViewModel {
    typealias Extract = @Sendable (String) async throws -> [MediaItem]

    var urlText = ""
    var isExtracting = false
    var items: [MediaItem] = []
    var errorMessage: String?
    /// The site to offer a login for after a failure, when an account could get past it.
    private(set) var loginSuggestion: SourcePlatform?
    /// Selected format id per item id.
    var selectedFormats: [String: String] = [:]
    /// The download each result card started during the current extraction (item id → job id).
    /// Cleared on every extraction, so a video downloaded earlier gets a fresh Download button.
    private(set) var jobIDs: [String: UUID] = [:]

    private let extractor: Extract

    init(extractor: @escaping Extract = { try await ExtractorRegistry.shared.extract($0) }) {
        self.extractor = extractor
    }

    var detectedPlatform: SourcePlatform? {
        ExtractorRegistry.shared.platform(for: urlText)
    }

    func extract() async {
        let text = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isExtracting else { return }
        isExtracting = true
        errorMessage = nil
        loginSuggestion = nil
        items = []
        jobIDs = [:]
        selectedFormats = [:]
        defer { isExtracting = false }
        do {
            let found = try await extractor(text)
            for item in found {
                selectedFormats[item.id] = item.formats.first?.id
            }
            items = found
            // The result card shows what was found; an empty field is ready for the next link.
            // Leave it alone if the user already started typing something else.
            if urlText.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                urlText = ""
            }
        } catch {
            errorMessage = error.localizedDescription
            loginSuggestion = Self.loginSuggestion(after: error, link: text)
        }
    }

    /// The site of the link, if the app can log in to it and an account might change the outcome.
    /// A missing post or one without a video stays that way however the user is logged in.
    static func loginSuggestion(after error: Error, link: String) -> SourcePlatform? {
        guard let error = error as? ExtractorError,
              let platform = ExtractorRegistry.shared.platform(for: link),
              SiteSession.session(for: platform) != nil else { return nil }
        switch error {
        case .unsupportedURL, .unsupportedPage, .noVideoInPost, .notFound, .noVideo, .probablyNoVideo, .liveNotSupported, .externalVideo:
            return nil
        case .loginRequired, .botCheck, .rateLimited, .verificationRequired, .parsing, .upstream:
            return platform
        }
    }

    func selectedFormat(for item: MediaItem) -> MediaFormat? {
        item.formats.first { $0.id == selectedFormats[item.id] } ?? item.formats.first
    }

    func jobID(for item: MediaItem) -> UUID? {
        jobIDs[item.id]
    }

    func setJobID(_ id: UUID?, for item: MediaItem) {
        jobIDs[item.id] = id
    }

    func clear() {
        urlText = ""
        items = []
        errorMessage = nil
        loginSuggestion = nil
        jobIDs = [:]
    }
}
