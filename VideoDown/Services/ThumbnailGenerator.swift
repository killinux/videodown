import AVFoundation
import UIKit

enum ThumbnailGenerator {
    /// Writes a JPEG frame from near the start of the video to `output`.
    static func generate(for videoURL: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let duration = try await asset.load(.duration)
        let seconds = min(0.5, max(0, duration.seconds / 2))
        let (image, _) = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
        guard let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.8) else {
            throw DownloadError.missingFile
        }
        try data.write(to: output, options: [.atomic])
    }
}
