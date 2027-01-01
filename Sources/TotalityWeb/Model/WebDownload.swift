import Foundation
import Observation
import TotalityCore
import WebKit

/// One file from the web. Downloads stay on this device in a folder for this account, out of the device's
/// backups. They aren't sealed, so opening one in the Reader is what puts it under the content key.
@MainActor
@Observable
public final class WebDownload: NSObject, Identifiable {
    public enum State: Equatable, Sendable {
        case running, finished, failed
    }

    public let id = UUID()
    public let file: URL
    public private(set) var state: State
    public private(set) var progress = 0.0
    /// How much has arrived, and how much there is. The total is zero when the site didn't say.
    public private(set) var received: Int64 = 0
    public private(set) var total: Int64 = 0
    /// False until the person has looked at how this one ended, so the marker stays up till then.
    var wasSeen = false
    /// Where it went in the Reader, so opening it again doesn't add a copy.
    @ObservationIgnored var inReader: ContentRef?

    @ObservationIgnored private var task: WKDownload?
    @ObservationIgnored private var watch: NSKeyValueObservation?

    public var filename: String { file.lastPathComponent }

    public var sizeText: String {
        let done = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
        return total > 0 ? "\(done) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))" : done
    }

    /// Where it arrives. It only takes its own name once all of it is there.
    @ObservationIgnored private var partial: URL?

    /// One already on disk from an earlier launch.
    init(finished file: URL, bytes: Int64? = nil) {
        self.file = file
        received = bytes ?? Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        state = .finished
        wasSeen = true
    }

    init(file: URL, partial: URL, task: WKDownload) {
        self.file = file
        self.partial = partial
        self.task = task
        state = .running
        super.init()
        task.delegate = self
        // The count moves even when the site didn't give a size, and the fraction doesn't.
        watch = task.progress.observe(\.completedUnitCount) { [weak self] progress, _ in
            let (fraction, received, total) = (progress.fractionCompleted, progress.completedUnitCount, progress.totalUnitCount)
            Task { @MainActor in
                self?.progress = fraction
                self?.received = received
                self?.total = max(0, total)
            }
        }
    }

    /// Stops it if it's running and leaves nothing on disk.
    func discard() {
        let partial = partial
        // WebKit can still be writing when it's told to stop, so the folder goes again once it has.
        task?.cancel { _ in
            if let partial { try? FileManager.default.removeItem(at: partial.deletingLastPathComponent()) }
        }
        task = nil
        watch = nil
        if let partial { try? FileManager.default.removeItem(at: partial.deletingLastPathComponent()) }
        try? FileManager.default.removeItem(at: file)
    }

    /// Gives a whole file its name. A failed one is removed.
    func settle(_ finished: Bool) {
        guard let partial else { return ended(finished ? .finished : .failed) }
        let moved = finished && (try? FileManager.default.moveItem(at: partial, to: file)) != nil
        try? FileManager.default.removeItem(at: partial.deletingLastPathComponent())
        self.partial = nil
        if moved, received == 0 { received = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        ended(moved ? .finished : .failed)
    }

    private func ended(_ state: State) {
        self.state = state
        task = nil
        watch = nil
    }
}

extension WebDownload: WKDownloadDelegate {
    /// The destination is settled before this object exists, in `WebDownloadFolder`.
    public func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        partial
    }

    public func downloadDidFinish(_ download: WKDownload) {
        settle(true)
    }

    public func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        settle(false)
    }
}

/// The account's folder of downloads.
struct WebDownloadFolder: Sendable {
    let directory: URL
    /// A site chooses the suggested name, so it's kept short and can't reach outside this folder.
    static let nameLimit = 120

    /// Keeps the file's own name and type where it can, and drops anything that could point elsewhere or
    /// push the type out of sight.
    static func safeName(_ suggested: String) -> String {
        let last = suggested.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
        // `controlCharacters` includes the invisible ones that reverse reading order.
        let kept = String(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !":*?\"<>|".unicodeScalars.contains($0) })
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !kept.isEmpty else { return "Download" }
        guard kept.count > nameLimit else { return kept }
        let name = kept as NSString
        let type = String(name.pathExtension.prefix(40))
        guard !type.isEmpty else { return String(kept.prefix(nameLimit)) }
        return "\(name.deletingPathExtension.prefix(nameLimit - type.count - 1)).\(type)"
    }

    private var partials: URL { directory.appendingPathComponent(".partial", isDirectory: true) }

    /// Somewhere nothing is yet, and no running download is headed.
    func destination(for suggested: String, taken: Set<String> = []) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = directory
        try folder.setResourceValues(values)
        let name = Self.safeName(suggested)
        var file = directory.appendingPathComponent(name)
        var count = 1
        while FileManager.default.fileExists(atPath: file.path) || taken.contains(file.lastPathComponent) {
            count += 1
            let plain = name as NSString
            let numbered = "\(plain.deletingPathExtension) \(count)"
            file = directory.appendingPathComponent(plain.pathExtension.isEmpty ? numbered : "\(numbered).\(plain.pathExtension)")
        }
        return file
    }

    /// A place of its own for one file to arrive in, because WebKit won't overwrite one.
    func partial(for file: URL) throws -> URL {
        let folder = partials.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(file.lastPathComponent)
    }

    /// What was still arriving when the app closed.
    func discardPartials() {
        try? FileManager.default.removeItem(at: partials)
    }

    func existing() -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        func date(_ file: URL) -> Date {
            (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast
        }
        return files.sorted { date($0) > date($1) }
    }
}
