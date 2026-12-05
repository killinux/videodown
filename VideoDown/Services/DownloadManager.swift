import Foundation
import Observation

@Observable
@MainActor
final class DownloadJob: Identifiable {
    enum Phase: Equatable {
        case downloading
        case merging
        case saving
        case completed
        case failed(String)
    }

    /// Saving to Photos happens after the job has completed, so it never holds up the next download.
    enum PhotosState: Equatable {
        case notRequested
        case saving
        case saved
        case failed(String)
    }

    let id = UUID()
    let item: MediaItem
    let format: MediaFormat
    var phase: Phase = .downloading
    var progress: Double = 0
    var fileURL: URL?
    var photosState: PhotosState = .notRequested
    @ObservationIgnored var task: Task<Void, Never>?

    init(item: MediaItem, format: MediaFormat) {
        self.item = item
        self.format = format
    }

    var isActive: Bool {
        switch phase {
        case .downloading, .merging, .saving: return true
        case .completed, .failed: return false
        }
    }

    var statusText: String {
        switch phase {
        case .downloading: return "Downloading \(Int(progress * 100))%"
        case .merging: return "Merging video and audio…"
        case .saving: return "Saving…"
        case .completed: return "Saved"
        case .failed(let message): return message
        }
    }

    static let cancelledMessage = "Cancelled"

    var isCancelled: Bool { phase == .failed(Self.cancelledMessage) }

    /// Takes effect on screen immediately, even if a step underneath takes a moment to stop.
    func cancel() {
        guard isActive else { return }
        task?.cancel()
        phase = .failed(Self.cancelledMessage)
    }

    /// Progress updates hop to the main actor as separate tasks, which may arrive out of order.
    /// Phase changes from the pipeline are ignored once the user has cancelled.
    func advance(to newPhase: Phase, progress newProgress: Double? = nil) {
        guard !isCancelled else { return }
        phase = newPhase
        if let newProgress { progress = newProgress }
    }

    /// Starts the progress bar over, for a retry with fresh links.
    func restartDownloadProgress() {
        guard !isCancelled else { return }
        phase = .downloading
        progress = 0
    }

    /// Progress updates hop to the main actor as separate tasks and may arrive out of order.
    func updateDownloadProgress(_ value: Double) {
        guard phase == .downloading else { return }
        progress = max(progress, min(value, 1))
    }
}

/// Forwards a progress value only when it moved by at least `step`, so a fast download
/// does not flood the main actor with thousands of tiny UI updates.
final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private let step: Double
    private var lastForwarded = -1.0

    init(step: Double = 0.005) {
        self.step = step
    }

    func shouldForward(_ value: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard value >= 1 || value - lastForwarded >= step else { return false }
        lastForwarded = value
        return true
    }
}

@Observable
@MainActor
final class DownloadManager {
    let history: HistoryStore
    private(set) var jobs: [DownloadJob] = []

    typealias Refresh = @Sendable (MediaItem) async throws -> [MediaItem]

    /// Fetches fresh links for an item, used when a server refuses an expired or address-bound link.
    private let refresh: Refresh

    init(history: HistoryStore? = nil, refresh: Refresh? = nil) {
        self.history = history ?? HistoryStore()
        self.refresh = refresh ?? { item in try await ExtractorRegistry.shared.extract(item.sourceURL.absoluteString) }
    }

    /// The same rendition in a fresh extraction: same id, else same label, else same height, else the best.
    nonisolated static func matchingFormat(_ original: MediaFormat, in items: [MediaItem], itemID: String) -> MediaFormat? {
        let formats = items.first { $0.id == itemID }?.formats ?? items.first?.formats ?? []
        return formats.first { $0.id == original.id }
            ?? formats.first { $0.label == original.label }
            ?? formats.first { $0.height != nil && $0.height == original.height }
            ?? formats.first
    }

    var activeJobs: [DownloadJob] { jobs.filter(\.isActive) }

    func job(withID id: UUID?) -> DownloadJob? {
        guard let id else { return nil }
        return jobs.first { $0.id == id }
    }

    /// Downloads run independently: starting one never waits for, or blocks, another.
    @discardableResult
    func start(item: MediaItem, format: MediaFormat, saveToPhotos: Bool) -> DownloadJob {
        let job = DownloadJob(item: item, format: format)
        jobs.append(job)
        job.task = Task { [weak self] in
            await self?.run(job, saveToPhotos: saveToPhotos)
        }
        return job
    }

    /// Stops tracking a job. A running download is cancelled; a finished one only leaves the list.
    func dismiss(_ job: DownloadJob) {
        if job.isActive { job.cancel() }
        jobs.removeAll { $0.id == job.id }
    }

    /// Drops finished jobs that no screen shows any more; the Library keeps their records.
    func pruneFinishedJobs(keeping ids: Set<UUID> = []) {
        jobs.removeAll { !$0.isActive && !ids.contains($0.id) }
    }

    private func run(_ job: DownloadJob, saveToPhotos: Bool) async {
        let fileManager = FileManager.default
        let workDirectory = fileManager.temporaryDirectory.appendingPathComponent("videodown-\(job.id.uuidString)", isDirectory: true)
        try? fileManager.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workDirectory) }

        let destination: URL
        let record: DownloadRecord
        do {
            var format = job.format
            let finalFile: URL
            do {
                finalFile = try await fetchMedia(format, for: job, into: workDirectory)
            } catch let error as DownloadError where error.isRefusal {
                // Links expire, and video servers sometimes refuse a link they will accept when
                // fetched again. Fetch fresh links once and start over with the same rendition.
                try Task.checkCancellation()
                job.restartDownloadProgress()
                guard let fresh = Self.matchingFormat(format, in: try await refresh(job.item), itemID: job.item.id) else { throw error }
                format = fresh
                do {
                    finalFile = try await fetchMedia(format, for: job, into: workDirectory)
                } catch let retryError as DownloadError where retryError.isRefusal && job.item.platform == .youtube {
                    throw DownloadError.refusedByYouTube(address: MediaDownloader.issuedAddress(of: format.url),
                                                         client: MediaDownloader.issuingClient(of: format.url))
                }
            }

            try Task.checkCancellation()
            job.advance(to: .saving, progress: 0.95)

            let fileName = Self.fileName(for: job.item, extension: finalFile.pathExtension)
            destination = HistoryStore.downloadsDirectory.appendingPathComponent(fileName)
            try? fileManager.removeItem(at: destination)
            try fileManager.moveItem(at: finalFile, to: destination)

            let thumbnailName = (fileName as NSString).deletingPathExtension + ".jpg"
            let thumbnailURL = HistoryStore.thumbnailsDirectory.appendingPathComponent(thumbnailName)
            let hasThumbnail = (try? await ThumbnailGenerator.generate(for: destination, to: thumbnailURL)) != nil

            let size = (try? fileManager.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? 0
            record = DownloadRecord(
                id: job.id.uuidString,
                title: job.item.title,
                author: job.item.author,
                platform: job.item.platform,
                sourceURL: job.item.sourceURL,
                fileName: fileName,
                thumbnailFileName: hasThumbnail ? thumbnailName : nil,
                date: Date(),
                fileSize: size,
                duration: job.item.duration,
                qualityLabel: format.label,
                savedToPhotos: false
            )
            history.add(record)
            job.fileURL = destination
            job.advance(to: .completed, progress: 1)
        } catch is CancellationError {
            job.advance(to: .failed(DownloadJob.cancelledMessage))
            return
        } catch let error as URLError where error.code == .cancelled {
            job.advance(to: .failed(DownloadJob.cancelledMessage))
            return
        } catch {
            job.advance(to: .failed(error.localizedDescription))
            return
        }

        // The file is already in the Library. A slow or unanswered Photos permission prompt
        // only affects this follow-up step, never the job's completion.
        guard saveToPhotos else { return }
        job.photosState = .saving
        do {
            try await PhotoLibrarySaver.save(videoAt: destination)
            job.photosState = .saved
            history.markSavedToPhotos(record.id)
        } catch {
            job.photosState = .failed(error.localizedDescription)
        }
    }

    /// Downloads one rendition into `workDirectory`, merging video and audio when they come
    /// separately, and returns the finished file.
    private func fetchMedia(_ format: MediaFormat, for job: DownloadJob, into workDirectory: URL) async throws -> URL {
        let throttle = ProgressThrottle()
        let report: @Sendable (Double) -> Void = { [weak job] value in
            guard throttle.shouldForward(value) else { return }
            Task { @MainActor in job?.updateDownloadProgress(value) }
        }
        let videoFile = workDirectory.appendingPathComponent("video.\(format.fileExtension)")
        let videoShare = format.needsMux ? 0.75 : 1.0
        try await MediaDownloader.download(
            format.url, headers: format.headers, chunked: format.chunked,
            expectedLength: format.needsMux ? nil : format.contentLength, to: videoFile
        ) { value in
            report(value * videoShare)
        }
        guard let audioURL = format.audioURL else { return videoFile }

        let audioFile = workDirectory.appendingPathComponent("audio.m4a")
        try Task.checkCancellation()
        try await MediaDownloader.download(audioURL, headers: format.headers, chunked: format.chunked, expectedLength: nil, to: audioFile) { value in
            report(0.75 + value * 0.15)
        }
        try Task.checkCancellation()
        job.advance(to: .merging, progress: 0.9)
        let merged = workDirectory.appendingPathComponent("merged.mp4")
        try await VideoMuxer.mux(video: videoFile, audio: audioFile, to: merged, expectedDuration: job.item.duration)
        return merged
    }

    /// A readable, filesystem-safe file name that is unique within the downloads folder.
    private static func fileName(for item: MediaItem, extension ext: String) -> String {
        var base = item.title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t"))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if base.count > 60 { base = String(base.prefix(60)).trimmingCharacters(in: .whitespaces) }
        if base.isEmpty { base = item.platform.displayName + " video" }
        var candidate = "\(base).\(ext)"
        var counter = 2
        while FileManager.default.fileExists(atPath: HistoryStore.downloadsDirectory.appendingPathComponent(candidate).path) {
            candidate = "\(base) (\(counter)).\(ext)"
            counter += 1
        }
        return candidate
    }
}
