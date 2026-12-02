import CryptoKit
import Foundation

/// The system owns the transfer while iOS suspends Totality. Only public model weights are downloaded.
@MainActor
final class GGUFDownloadTransfer: NSObject, URLSessionDownloadDelegate {
    private static let prefix = "app.totality.ai.model."
    private static var transfers: [String: GGUFDownloadTransfer] = [:]

    private let identifier: String
    private lazy var session: URLSession = {
        #if os(iOS)
        let config = URLSessionConfiguration.background(withIdentifier: identifier)
        config.sessionSendsLaunchEvents = true
        #else
        let config = URLSessionConfiguration.default
        #endif
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    private struct Listener {
        let id: UUID
        let task: Int
        let totalBytes: Int64
        let progress: @Sendable (Double) -> Void
        let result: CheckedContinuation<Void, Error>
    }

    private var listener: Listener?
    private var completion: (@Sendable () -> Void)?
    private var pause: Task<Void, Never>?

    private init(identifier: String) {
        self.identifier = identifier
    }

    static func handleBackgroundEvents(identifier: String, completion: @escaping @Sendable () -> Void) -> Bool {
        guard identifier.hasPrefix(prefix) else { return false }
        let transfer = transfer(for: identifier)
        transfer.completion = completion
        _ = transfer.session
        return true
    }

    static func hasActiveDownload(to destination: URL) async -> Bool {
        let transfer = transfer(for: identifier(for: destination))
        return await transfer.activeTask() != nil
    }

    static func download(
        from source: URL, to destination: URL, fallbackTotalBytes: Int64,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let transfer = transfer(for: identifier(for: destination))
        try await transfer.download(source: source, destination: destination, totalBytes: fallbackTotalBytes, onProgress: onProgress)
    }

    private static func identifier(for destination: URL) -> String {
        let digest = SHA256.hash(data: Data((relativePath(for: destination) ?? destination.standardizedFileURL.path).utf8))
        return prefix + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func transfer(for identifier: String) -> GGUFDownloadTransfer {
        if let found = transfers[identifier] { return found }
        let new = GGUFDownloadTransfer(identifier: identifier)
        transfers[identifier] = new
        return new
    }

    private func activeTask() async -> URLSessionDownloadTask? {
        await session.allTasks.compactMap { $0 as? URLSessionDownloadTask }
            .first { $0.state == .running || $0.state == .suspended }
    }

    private func download(
        source: URL, destination: URL, totalBytes: Int64,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        if let pause { await pause.value }
        let existing = await activeTask()
        try Task.checkCancellation()
        if Self.validModel(at: destination) { onProgress(1); return }
        guard listener == nil else { throw TransferError.alreadyDownloading }
        let resumeURL = destination.appendingPathExtension("resume")
        let task: URLSessionDownloadTask
        if let existing {
            task = existing
        } else if let data = try? Data(contentsOf: resumeURL), !data.isEmpty {
            try? FileManager.default.removeItem(at: resumeURL)
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: source)
        }
        guard let relative = Self.relativePath(for: destination) else { throw TransferError.incomplete }
        task.taskDescription = relative
        let id = UUID()
        let ratio = min(0.99, max(0, Double(task.countOfBytesReceived) / Double(max(1, totalBytes))))
        onProgress(ratio)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { result in
                listener = Listener(id: id, task: task.taskIdentifier, totalBytes: totalBytes, progress: onProgress, result: result)
                task.resume()
            }
        } onCancel: {
            Task { @MainActor in self.pauseDownload(task, id: id, at: resumeURL) }
        }
    }

    private func pauseDownload(_ task: URLSessionDownloadTask, id: UUID, at resumeURL: URL) {
        guard let listener, listener.id == id else { return }
        self.listener = nil
        listener.result.resume(throwing: CancellationError())
        pause = Task {
            let data = await task.cancelByProducingResumeData()
            if let data { try? data.write(to: resumeURL, options: .atomic) }
            pause = nil
        }
    }

    nonisolated func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor in
            guard let listener, listener.task == taskID else { return }
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : listener.totalBytes
            listener.progress(min(0.99, max(0, Double(totalBytesWritten) / Double(max(1, expected)))))
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let taskID = downloadTask.taskIdentifier
        let result = Result {
            guard let destination = Self.destination(downloadTask.taskDescription),
                  let http = downloadTask.response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode), Self.validModel(at: location),
                  Self.sha256Hex(of: location) == LocalOpenModelStore.expectedSHA256
            else { throw TransferError.incomplete }
            let fm = FileManager.default
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: location)
            } else {
                try fm.moveItem(at: location, to: destination)
            }
            try? fm.removeItem(at: destination.appendingPathExtension("resume"))
        }
        Task { @MainActor in self.finish(taskID, result: result) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if let destination = Self.destination(task.taskDescription),
           let resume = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? resume.write(to: destination.appendingPathExtension("resume"), options: .atomic)
        }
        let taskID = task.taskIdentifier
        Task { @MainActor in self.finish(taskID, result: .failure(error)) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            let done = completion
            completion = nil
            done?()
        }
    }

    private func finish(_ task: Int, result: Result<Void, Error>) {
        guard let listener, listener.task == task else { return }
        self.listener = nil
        if case .success = result { listener.progress(1) }
        listener.result.resume(with: result)
    }

    private nonisolated static func relativePath(for destination: URL) -> String? {
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let prefix = root.standardizedFileURL.path + "/"
        let url = destination.standardizedFileURL
        guard url.path.hasPrefix(prefix + "Totality/"),
              url.deletingLastPathComponent().lastPathComponent == "Models",
              url.lastPathComponent == LocalOpenModelStore.defaultFilename else { return nil }
        return String(url.path.dropFirst(prefix.count))
    }

    private nonisolated static func destination(_ path: String?) -> URL? {
        guard let path,
              let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let url = root.appending(path: path).standardizedFileURL
        return relativePath(for: url) == path ? url : nil
    }

    /// The SHA-256 of a file, read in pieces so a 1 GB model never sits in memory at once.
    nonisolated static func sha256Hex(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk: Data?
            do { chunk = try autoreleasepool { try handle.read(upToCount: 4 * 1024 * 1024) } } catch { return nil }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func validModel(at url: URL) -> Bool {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64,
              size >= LocalOpenModelStore.expectedByteCount,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data("GGUF".utf8)
    }

    private enum TransferError: LocalizedError {
        case alreadyDownloading, incomplete

        var errorDescription: String? {
            switch self {
            case .alreadyDownloading: "The model is already downloading."
            case .incomplete: "The download was incomplete. Try again to resume."
            }
        }
    }
}
