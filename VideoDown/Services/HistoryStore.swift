import Foundation
import Observation

/// A finished download, persisted across launches.
struct DownloadRecord: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var title: String
    var author: String?
    var platform: SourcePlatform
    var sourceURL: URL
    var fileName: String
    var thumbnailFileName: String?
    var date: Date
    var fileSize: Int64
    var duration: TimeInterval?
    var qualityLabel: String
    var savedToPhotos: Bool

    var fileSizeText: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

@Observable
@MainActor
final class HistoryStore {
    private(set) var records: [DownloadRecord] = []

    /// Downloaded videos live in Documents/Downloads so they show up in the Files app.
    static let downloadsDirectory: URL = {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let directory = documents.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    static let thumbnailsDirectory: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = support.appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    private static let storeURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("history.json")
    }()

    init() {
        load()
    }

    func fileURL(for record: DownloadRecord) -> URL {
        Self.downloadsDirectory.appendingPathComponent(record.fileName)
    }

    func thumbnailURL(for record: DownloadRecord) -> URL? {
        guard let name = record.thumbnailFileName else { return nil }
        let url = Self.thumbnailsDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func add(_ record: DownloadRecord) {
        records.insert(record, at: 0)
        save()
    }

    func markSavedToPhotos(_ id: String) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].savedToPhotos = true
        save()
    }

    func delete(_ record: DownloadRecord) {
        try? FileManager.default.removeItem(at: fileURL(for: record))
        if let thumbnail = thumbnailURL(for: record) {
            try? FileManager.default.removeItem(at: thumbnail)
        }
        records.removeAll { $0.id == record.id }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.storeURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = (try? decoder.decode([DownloadRecord].self, from: data)) ?? []
        // Drop entries whose files were removed through the Files app.
        records.removeAll { !FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: Self.storeURL, options: [.atomic])
    }
}
