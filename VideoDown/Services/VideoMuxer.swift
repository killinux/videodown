import AVFoundation

/// Merges a video-only and an audio-only file into one MP4 without re-encoding.
enum VideoMuxer {
    /// - Parameter expectedDuration: the duration reported by the site, used to sanity-check
    ///   the containers' own metadata (YouTube's DASH files declare an edit list twice as long as the media).
    static func mux(video videoURL: URL, audio audioURL: URL, to output: URL, expectedDuration: TimeInterval? = nil) async throws {
        try? FileManager.default.removeItem(at: output)
        do {
            try await remux(video: videoURL, audio: audioURL, to: output)
        } catch {
            try? FileManager.default.removeItem(at: output)
            if error is CancellationError { throw error }
            try await exportComposition(video: videoURL, audio: audioURL, to: output, expectedDuration: expectedDuration)
        }
    }

    // MARK: - Sample-based remux (primary)

    /// Copies every sample of both tracks into a new file. The result's duration comes from the
    /// samples themselves, not from the (possibly bogus) edit lists of the sources.
    private static func remux(video videoURL: URL, audio audioURL: URL, to output: URL) async throws {
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw DownloadError.muxFailed("no video track")
        }
        guard let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw DownloadError.muxFailed("no audio track")
        }

        let videoReader = try AVAssetReader(asset: videoAsset)
        let audioReader = try AVAssetReader(asset: audioAsset)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
        videoOutput.alwaysCopiesSampleData = false
        audioOutput.alwaysCopiesSampleData = false
        guard videoReader.canAdd(videoOutput), audioReader.canAdd(audioOutput) else {
            throw DownloadError.muxFailed("tracks cannot be read")
        }
        videoReader.add(videoOutput)
        audioReader.add(audioOutput)

        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil,
                                            sourceFormatHint: try await videoTrack.load(.formatDescriptions).first)
        let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil,
                                            sourceFormatHint: try await audioTrack.load(.formatDescriptions).first)
        videoInput.expectsMediaDataInRealTime = false
        audioInput.expectsMediaDataInRealTime = false
        videoInput.transform = try await videoTrack.load(.preferredTransform)
        guard writer.canAdd(videoInput), writer.canAdd(audioInput) else {
            throw DownloadError.muxFailed("tracks cannot be written")
        }
        writer.add(videoInput)
        writer.add(audioInput)

        guard videoReader.startReading() else { throw videoReader.error ?? DownloadError.muxFailed("video reader") }
        guard audioReader.startReading() else { throw audioReader.error ?? DownloadError.muxFailed("audio reader") }
        guard writer.startWriting() else { throw writer.error ?? DownloadError.muxFailed("writer") }
        writer.startSession(atSourceTime: .zero)

        do {
            async let videoDone: Void = pump(from: videoOutput, to: videoInput, reader: videoReader, writer: writer, label: "video")
            async let audioDone: Void = pump(from: audioOutput, to: audioInput, reader: audioReader, writer: writer, label: "audio")
            try await videoDone
            try await audioDone
        } catch {
            videoReader.cancelReading()
            audioReader.cancelReading()
            writer.cancelWriting()
            throw error
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? DownloadError.muxFailed("writer ended with status \(writer.status.rawValue)")
        }
        if videoReader.status == .failed || audioReader.status == .failed {
            throw videoReader.error ?? audioReader.error ?? DownloadError.muxFailed("reader failed")
        }
    }

    /// Copies samples until the output runs dry. Never waits forever: a failed reader or writer,
    /// or cancelling the download, ends the copy with an error.
    private static func pump(from output: AVAssetReaderTrackOutput, to input: AVAssetWriterInput,
                             reader: AVAssetReader, writer: AVAssetWriter, label: String) async throws {
        let queue = DispatchQueue(label: "videodown.mux.\(label)")
        let state = PumpState()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                state.start(continuation)
                input.requestMediaDataWhenReady(on: queue) {
                    while input.isReadyForMoreMediaData && !state.isFinished {
                        if let failure = Self.failure(of: reader, writer, label: label) {
                            input.markAsFinished()
                            return state.finish(throwing: failure)
                        }
                        guard let sample = output.copyNextSampleBuffer() else {
                            input.markAsFinished()
                            if let failure = Self.failure(of: reader, writer, label: label) {
                                return state.finish(throwing: failure)
                            }
                            return state.finish()
                        }
                        // Readers emit empty buffers to describe gaps and the track's declared end. YouTube's
                        // DASH files make AVFoundation declare twice the real length, so never forward them.
                        guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
                        guard input.append(sample) else {
                            input.markAsFinished()
                            return state.finish(throwing: writer.error ?? DownloadError.muxFailed("could not append \(label) sample"))
                        }
                    }
                }
                // If the writer fails while the input is not ready, the block above is never called again.
                Self.watch(state, reader: reader, writer: writer, label: label, on: queue)
            }
        } onCancel: {
            state.finish(throwing: CancellationError())
        }
    }

    private static func failure(of reader: AVAssetReader, _ writer: AVAssetWriter, label: String) -> Error? {
        if writer.status == .failed { return writer.error ?? DownloadError.muxFailed("writer failed") }
        if writer.status == .cancelled { return CancellationError() }
        if reader.status == .failed { return reader.error ?? DownloadError.muxFailed("\(label) reader failed") }
        if reader.status == .cancelled { return CancellationError() }
        return nil
    }

    private static func watch(_ state: PumpState, reader: AVAssetReader, writer: AVAssetWriter, label: String, on queue: DispatchQueue) {
        queue.asyncAfter(deadline: .now() + 0.5) {
            guard !state.isFinished else { return }
            if let failure = failure(of: reader, writer, label: label) {
                state.finish(throwing: failure)
            } else {
                watch(state, reader: reader, writer: writer, label: label, on: queue)
            }
        }
    }

    // MARK: - Composition export (fallback)

    private static func exportComposition(video videoURL: URL, audio audioURL: URL, to output: URL, expectedDuration: TimeInterval?) async throws {
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw DownloadError.muxFailed("no video track")
        }
        guard let audioTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
            throw DownloadError.muxFailed("no audio track")
        }
        var duration = CMTimeMinimum(try await videoAsset.load(.duration), try await audioAsset.load(.duration))
        if let expectedDuration, expectedDuration > 0 {
            duration = CMTimeMinimum(duration, CMTime(seconds: expectedDuration + 1, preferredTimescale: 600))
        }

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let compositionAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw DownloadError.muxFailed("could not create composition tracks")
        }
        try compositionVideo.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: videoTrack, at: .zero)
        try compositionAudio.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audioTrack, at: .zero)
        compositionVideo.preferredTransform = try await videoTrack.load(.preferredTransform)

        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw DownloadError.muxFailed("export session unavailable")
        }
        export.shouldOptimizeForNetworkUse = true
        if #available(iOS 18.0, *) {
            try await export.export(to: output, as: .mp4)
        } else {
            export.outputURL = output
            export.outputFileType = .mp4
            await export.export()
            if let error = export.error { throw error }
            guard export.status == .completed else {
                throw DownloadError.muxFailed("export ended with status \(export.status.rawValue)")
            }
        }
    }
}

/// Resumes a pump's continuation exactly once, from whichever thread gets there first.
private final class PumpState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    func start(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func finish(throwing error: Error? = nil) {
        lock.lock()
        guard !finished else { return lock.unlock() }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        if let error {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
    }
}
