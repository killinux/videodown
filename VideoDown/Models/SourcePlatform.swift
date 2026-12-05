import Foundation

/// The sites the app can extract videos from.
enum SourcePlatform: String, Codable, CaseIterable, Identifiable, Sendable {
    case youtube
    case instagram
    case x
    case tumblr
    case douyin
    case tiktok

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .youtube: return "YouTube"
        case .instagram: return "Instagram"
        case .x: return "X"
        case .tumblr: return "Tumblr"
        case .douyin: return "抖音"
        case .tiktok: return "TikTok"
        }
    }

    var symbolName: String {
        switch self {
        case .youtube: return "play.rectangle.fill"
        case .instagram: return "camera.circle.fill"
        case .x: return "at.circle.fill"
        case .tumblr: return "t.circle.fill"
        case .douyin: return "music.note.tv.fill"
        case .tiktok: return "music.note"
        }
    }
}
