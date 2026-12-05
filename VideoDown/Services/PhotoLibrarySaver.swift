import Photos

enum PhotoLibraryError: LocalizedError {
    case accessDenied

    var errorDescription: String? {
        "Photo library access was denied. Allow it in Settings to save videos to Photos."
    }
}

enum PhotoLibrarySaver {
    static func save(videoAt url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw PhotoLibraryError.accessDenied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }
}
