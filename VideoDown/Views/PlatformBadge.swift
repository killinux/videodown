import SwiftUI

extension SourcePlatform {
    var tint: Color {
        switch self {
        case .youtube: return .red
        case .instagram: return .pink
        case .x: return .primary
        case .tumblr: return .indigo
        case .douyin: return .teal
        case .tiktok: return .cyan
        }
    }
}

struct PlatformBadge: View {
    let platform: SourcePlatform

    var body: some View {
        Label(platform.displayName, systemImage: platform.symbolName)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(platform.tint.opacity(0.12), in: Capsule())
            .foregroundStyle(platform.tint)
    }
}
