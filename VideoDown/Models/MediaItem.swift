import Foundation

/// A video found at a URL, with all renditions that can be downloaded (best first).
struct MediaItem: Identifiable, Hashable, Sendable {
    var id: String
    var platform: SourcePlatform
    var sourceURL: URL
    var title: String
    var author: String?
    var thumbnailURL: URL?
    var duration: TimeInterval?
    var formats: [MediaFormat]

    var bestFormat: MediaFormat? { formats.first }

    var durationText: String? {
        guard let duration, duration > 0 else { return nil }
        let total = Int(duration.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
