import Foundation

enum DownloadError: LocalizedError, Equatable {
    case httpStatus(Int)
    /// YouTube's video servers refused the links even after fetching fresh ones.
    case refusedByYouTube(address: String?, client: String?)
    case missingFile
    case muxFailed(String)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            if code == 403 { return "The video server refused the download (HTTP 403), even with a fresh link. Try again later." }
            return "The video server returned HTTP \(code)."
        case .refusedByYouTube(let address, let client):
            let seenFrom = address.map { " (\($0))" } ?? ""
            let detail = client.map { " [\($0)]" } ?? ""
            return "YouTube refused to send this video to your current network address\(seenFrom). "
                + "YouTube often blocks video downloads from VPN servers that many people share, even though looking the video up still works. "
                + "Switch to another VPN server, ideally a less crowded or residential one, then download again.\(detail)"
        case .missingFile:
            return "The downloaded file could not be found."
        case .muxFailed(let detail):
            return "Merging video and audio failed (\(detail))."
        }
    }

    /// Statuses that a fresh link can fix: expired or address-bound links.
    var isRefusal: Bool {
        if case .httpStatus(let code) = self { return code == 403 || code == 410 }
        return false
    }
}

/// One URLSession for every request of a download, so the byte-range requests of a file reuse the
/// same connection, and with it the same network path and address. Files stream to disk.
final class DownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// `rangeTotal` is the full file size from the response's Content-Range header, when the request asked for a byte range.
    typealias ProgressHandler = @Sendable (_ written: Int64, _ expected: Int64, _ rangeTotal: Int64?) -> Void

    private struct Pending {
        let continuation: CheckedContinuation<(URL, HTTPURLResponse), Error>
        let progress: ProgressHandler
        var movedFile: URL?
        var moveError: Error?
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    /// Downloads `request` to a temporary file and returns its location together with the response.
    func download(_ request: URLRequest, progress: @escaping ProgressHandler) async throws -> (URL, HTTPURLResponse) {
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                pending[task.taskIdentifier] = Pending(continuation: continuation, progress: progress)
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func invalidate() {
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock()
        let handler = pending[downloadTask.taskIdentifier]?.progress
        lock.unlock()
        let rangeTotal = (downloadTask.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Range")
            .flatMap(MediaDownloader.totalLength(fromContentRange:))
        handler?(totalBytesWritten, totalBytesExpectedToWrite, rangeTotal)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The file at `location` is deleted when this method returns, so move it right away.
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var moveError: Error?
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
        lock.lock()
        if moveError == nil {
            pending[downloadTask.taskIdentifier]?.movedFile = destination
        } else {
            pending[downloadTask.taskIdentifier]?.moveError = moveError
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let entry = pending.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let entry else { return }
        let discard = { if let file = entry.movedFile { try? FileManager.default.removeItem(at: file) } }
        if let error {
            discard()
            return entry.continuation.resume(throwing: error)
        }
        guard let response = task.response as? HTTPURLResponse else {
            discard()
            return entry.continuation.resume(throwing: HTTPError.invalidResponse)
        }
        guard (200...299).contains(response.statusCode) else {
            discard()
            return entry.continuation.resume(throwing: DownloadError.httpStatus(response.statusCode))
        }
        if let file = entry.movedFile {
            entry.continuation.resume(returning: (file, response))
        } else {
            entry.continuation.resume(throwing: entry.moveError ?? DownloadError.missingFile)
        }
    }
}

/// Downloads media files, optionally in sequential byte ranges.
enum MediaDownloader {
    static let chunkSize: Int64 = 10 * 1024 * 1024

    /// Downloads `url` to `destination`, replacing any existing file.
    ///
    /// `chunked` fetches 10 MB ranges one after another, which YouTube's CDN requires to
    /// avoid throttling and dropped connections on long transfers.
    static func download(
        _ url: URL,
        headers: [String: String],
        chunked: Bool,
        expectedLength: Int64?,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: destination)
        let session = DownloadSession()
        defer { session.invalidate() }

        if !chunked {
            let (temp, _) = try await session.download(makeRequest(url, headers: headers)) { written, expected, _ in
                let total = expected > 0 ? expected : (expectedLength ?? 0)
                if total > 0 { progress(min(1, Double(written) / Double(total))) }
            }
            try FileManager.default.moveItem(at: temp, to: destination)
            progress(1)
            return
        }

        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw DownloadError.missingFile
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var offset: Int64 = 0
        var total: Int64? = expectedLength
        while true {
            try Task.checkCancellation()
            var request = makeRequest(url, headers: headers)
            request.setValue("bytes=\(offset)-\(offset + chunkSize - 1)", forHTTPHeaderField: "Range")
            let chunkStart = offset
            let knownTotal = total
            let (temp, response): (URL, HTTPURLResponse)
            do {
                (temp, response) = try await session.download(request) { written, _, rangeTotal in
                    // Before the first chunk finishes the total is only known from the in-flight response.
                    if let total = knownTotal ?? rangeTotal, total > 0 {
                        progress(min(1, Double(chunkStart + written) / Double(total)))
                    }
                }
            } catch DownloadError.httpStatus(416) {
                break // Requested range starts past the end: everything has been fetched.
            }
            defer { try? FileManager.default.removeItem(at: temp) }

            let data = try Data(contentsOf: temp, options: [.mappedIfSafe])
            try handle.write(contentsOf: data)
            offset += Int64(data.count)

            if response.statusCode == 200 {
                break // Server ignored the Range header and sent the whole file.
            }
            if total == nil, let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
               let parsed = totalLength(fromContentRange: contentRange) {
                total = parsed
            }
            if let total, offset >= total { break }
            if data.isEmpty || Int64(data.count) < chunkSize { break }
        }
        progress(1)
    }

    /// The full size in a Content-Range header such as `bytes 0-1023/146515`; nil when unknown (`/*`).
    static func totalLength(fromContentRange header: String) -> Int64? {
        guard let total = header.split(separator: "/").last else { return nil }
        return Int64(total.trimmingCharacters(in: .whitespaces))
    }

    /// The address a YouTube link was issued to, from its `ip` parameter.
    static func issuedAddress(of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ip" }?.value
    }

    /// The YouTube client a link was issued for, from its `c` parameter (for diagnostics).
    static func issuingClient(of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "c" }?.value
    }

    private static func makeRequest(_ url: URL, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        if headers["User-Agent"] == nil {
            request.setValue(HTTPClient.browserUserAgent, forHTTPHeaderField: "User-Agent")
        }
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        return request
    }
}
