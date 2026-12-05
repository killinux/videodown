import Foundation

/// Dispatches URLs to the matching extractor and normalizes user input.
struct ExtractorRegistry: Sendable {
    let extractors: [any Extractor]
    let client: HTTPClient

    static let shared = ExtractorRegistry(
        extractors: [YouTubeExtractor(), InstagramExtractor(), XExtractor(), TumblrExtractor(), DouyinExtractor(), TikTokExtractor()],
        client: .shared
    )

    /// Every URL found in free text, in order of appearance.
    ///
    /// Shared captions often wrap the link in other words, and pasting a new link into a field that
    /// still holds the previous one can glue both together (`https://a…https://b…`), so glued
    /// URLs are split apart. Matching stops at characters that cannot appear in a URL, such as
    /// spaces, quotes and CJK text right after the link.
    static func candidateURLs(in text: String) -> [URL] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var urls: [URL] = []
        for match in trimmed.allMatches(#"https?://[A-Za-z0-9\-._~:/?#@!$&*+,;=%]+"#) {
            for piece in splitGluedURLs(match[0]) {
                let cleaned = piece.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?"))
                if let url = URL(string: cleaned), let host = url.host, host.contains(".") {
                    urls.append(url)
                }
            }
        }
        if urls.isEmpty, !trimmed.contains("://"),
           let token = trimmed.split(whereSeparator: \.isWhitespace).first,
           let url = URL(string: "https://" + token), let host = url.host, host.contains(".") {
            urls.append(url) // a bare domain such as `x.com/user/status/123`
        }
        return urls
    }

    private static func splitGluedURLs(_ text: String) -> [String] {
        var pieces: [String] = []
        var current = ""
        var index = text.startIndex
        while index < text.endIndex {
            let rest = text[index...]
            if !current.isEmpty, rest.hasPrefix("https://") || rest.hasPrefix("http://") {
                pieces.append(current)
                current = ""
            }
            current.append(text[index])
            index = text.index(after: index)
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// The URL to extract from free text: the last one a supported site recognizes (the most
    /// recently pasted), otherwise the first one, which may be a short link that redirects.
    func preferredURL(in text: String) -> URL? {
        let candidates = Self.candidateURLs(in: text)
        return candidates.last { url in extractors.contains { $0.canHandle(url) } } ?? candidates.first
    }

    func platform(for text: String) -> SourcePlatform? {
        guard let url = preferredURL(in: text) else { return nil }
        return extractors.first { $0.canHandle(url) }?.platform
    }

    func extract(_ text: String) async throws -> [MediaItem] {
        try await extract(text, depth: 0)
    }

    private func extract(_ text: String, depth: Int) async throws -> [MediaItem] {
        guard let url = preferredURL(in: text) else { throw ExtractorError.unsupportedURL }
        guard let extractor = extractors.first(where: { $0.canHandle(url) }) else {
            if let site = extractors.first(where: { $0.isSiteURL(url) }) {
                throw ExtractorError.unsupportedPage(site.platform.displayName)
            }
            // Unknown host: it may be a short link that redirects to a supported site.
            if depth == 0 {
                let resolved = await client.finalURL(for: url)
                if resolved != url, extractors.contains(where: { $0.canHandle(resolved) }) {
                    return try await extract(resolved.absoluteString, depth: 1)
                }
            }
            throw ExtractorError.unsupportedURL
        }
        do {
            let items = try await extractor.extract(url, client: client)
            guard !items.isEmpty else { throw ExtractorError.noVideo }
            return items
        } catch let error as ExtractorError {
            if case .externalVideo(let external) = error, depth < 2 {
                return try await extract(external.absoluteString, depth: depth + 1)
            }
            throw error
        }
    }
}
