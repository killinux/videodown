import Foundation

/// One downloadable rendition of a video.
///
/// When `audioURL` is set the rendition is split into a video-only and an audio-only
/// stream (YouTube's adaptive formats) and must be merged after downloading.
struct MediaFormat: Identifiable, Hashable, Sendable {
    var id: String
    var label: String
    var url: URL
    var audioURL: URL?
    var fileExtension: String
    var width: Int?
    var height: Int?
    var bitrate: Int?
    var contentLength: Int64?
    /// HTTP headers the CDN expects (for example the User-Agent of the client that requested the URL).
    var headers: [String: String]
    /// Download with sequential byte-range requests instead of one long connection.
    var chunked: Bool

    init(
        id: String,
        label: String,
        url: URL,
        audioURL: URL? = nil,
        fileExtension: String = "mp4",
        width: Int? = nil,
        height: Int? = nil,
        bitrate: Int? = nil,
        contentLength: Int64? = nil,
        headers: [String: String] = [:],
        chunked: Bool = false
    ) {
        self.id = id
        self.label = label
        self.url = url
        self.audioURL = audioURL
        self.fileExtension = fileExtension
        self.width = width
        self.height = height
        self.bitrate = bitrate
        self.contentLength = contentLength
        self.headers = headers
        self.chunked = chunked
    }

    var needsMux: Bool { audioURL != nil }

    var sizeDescription: String? {
        guard let contentLength, contentLength > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: contentLength, countStyle: .file)
    }
}
