import CryptoKit
import Foundation
import Observation
import TotalityCore

enum ChannelCommand: String {
    case mute = "/mute", unmute = "/unmute"

    static func parse(_ text: String) -> Self? {
        return Self(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}

/// Decision A5 (X20): slash commands offered in composers are limited to features that already exist.
public enum ComposerSlashCommand: String, CaseIterable, Sendable, Identifiable {
    case event = "/event"
    case task = "/task"
    case doc = "/doc"
    case ask = "/ask"

    public var id: String { rawValue }

    public func arguments(in draft: String) -> String {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(text.dropFirst(rawValue.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parse(_ text: String) -> Self? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let word = trimmed.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
        return Self(rawValue: String(word))
    }

    public static func suggestions(for text: String) -> [Self] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.first == "/" else { return [] }
        return allCases.filter { $0.rawValue.hasPrefix(trimmed) }
    }
}

/// The account store supplies the key and directory. Room and thread IDs never become paths.
public struct ComposerStore: Sendable {
    // All room and thread stores share one revocation boundary with account deletion.
    private final class Session: @unchecked Sendable {
        let lock = NSLock()
        let root: URL
        var revoked = false
        init(_ root: URL) { self.root = root }
    }
    private var session: Session
    private let directory: URL
    private let key: SymmetricKey

    public init(directory: URL, storeKey: Data) {
        session = Session(directory)
        self.directory = directory
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: storeKey),
                                    info: Data("totality.messages.composer.v1".utf8), outputByteCount: 32)
    }

    func scoped(room: String, thread: String?) -> ComposerStore {
        let scope = Data((room + "\0" + (thread ?? "")).utf8)
        let name = SHA256.hash(data: scope).map { String(format: "%02x", $0) }.joined()
        var child = ComposerStore(directory: directory.appendingPathComponent(name),
                             storeKey: Data(HMAC<SHA256>.authenticationCode(for: scope, using: key)))
        child.session = session
        return child
    }

    /// This room's or thread's words and files only. The others stay.
    func erase() throws {
        try authorized {
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        }
    }

    func revoke() throws {
        try session.lock.withLock {
            session.revoked = true
            if FileManager.default.fileExists(atPath: session.root.path) {
                try FileManager.default.removeItem(at: session.root)
            }
        }
    }

    private func authorized<T>(_ operation: () throws -> T) throws -> T {
        try session.lock.withLock {
            guard !session.revoked else { throw MessagesError.notSignedIn }
            return try operation()
        }
    }

    private var staging: URL { session.root.appendingPathComponent("staging", isDirectory: true) }

    public func sweepStaging() throws {
        try authorized {
            if FileManager.default.fileExists(atPath: staging.path) {
                try FileManager.default.removeItem(at: staging)
            }
        }
    }

    private func prepareStaging() throws {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        VideoFiles.protect(staging)
    }

    func takeVideo(_ source: URL) throws -> URL {
        try authorized {
            try prepareStaging()
            let url = staging.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension)
            try FileManager.default.moveItem(at: source, to: url)
            VideoFiles.protect(url)
            return url
        }
    }

    func stageVideo(_ id: UUID) throws -> URL {
        let bytes = try payload(id)
        return try authorized {
            try prepareStaging()
            return try VideoFiles.playable(bytes, in: staging)
        }
    }

    func payload(_ id: UUID) throws -> Data {
        guard let data = try read(id.uuidString) else { throw CocoaError(.fileReadUnknown) }
        return data
    }

    func read(_ name: String) throws -> Data? {
        try authorized {
            let url = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: url))
            return try AES.GCM.open(box, using: key, authenticating: Data(name.utf8))
        }
    }

    func write(_ data: Data?, as name: String) throws {
        try authorized {
            let url = directory.appendingPathComponent(name)
            guard let data else {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                return
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let box = try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8))
            guard let bytes = box.combined else { throw CocoaError(.fileWriteUnknown) }
            try bytes.write(to: url, options: .atomic)
        }
    }
}

public enum ComposerUpload: Sendable {
    case manifest(Data, name: String)
    case photo(OutgoingPhoto), video(OutgoingVideo), file(Data, name: String, mime: String)
}

struct DraftAttachment: Identifiable, Codable, Sendable {
    enum Kind: Codable, Sendable {
        case photo, video, file(String)

        var limit: Int {
            switch self {
            case .photo: 10 * 1024 * 1024
            case .video, .file: 100 * 1024 * 1024
            }
        }

        func validate(_ count: Int) throws {
            guard count <= limit else {
                throw MessagesError.failed("Choose an attachment up to \(limit / 1024 / 1024) MB.")
            }
        }
    }
    let id: UUID
    let name: String
    let byteCount: Int
    let kind: Kind
    var failure: String?
    var mayHaveSent = false
    var needsKeys = false
    /// Set while it waits for a connection, and goes by itself. It was never handed over, so it can't go twice.
    var waiting: Waiting?

    struct Waiting: Codable, Sendable, Equatable {
        let reply: String?
        let disappearing: Bool
    }
}

@MainActor @Observable
final class ComposerDelivery {
    private(set) var items: [DraftAttachment] = []
    var sendableItems: [DraftAttachment] { items.filter { !$0.mayHaveSent && $0.waiting == nil } }
    var waitingItems: [DraftAttachment] { items.filter { !$0.mayHaveSent && $0.waiting != nil } }
    /// Tells Messages what waits here, so it goes with the chat closed too.
    @ObservationIgnored var changed: (@MainActor ([DraftAttachment]) -> Void)?
    @ObservationIgnored var sendsInParts = ResumableUploadPlan.sendsInParts
    private(set) var active: UUID?
    private(set) var progress: Double?
    private(set) var cancellation = UUID()
    private var task: Task<Void, Error>?
    let store: ComposerStore?
    var storageError: String?
    /// Where an upload shows once the chat is left.
    @ObservationIgnored var jobs = ProgressJobs.shared
    /// The chat it goes to, as the progress box names it, and that chat's room for opening it.
    @ObservationIgnored var destination: (title: String, room: String)?
    /// Sends one that didn't go again, through the queue that never sends twice.
    @ObservationIgnored var retry: (@MainActor (_ id: UUID, _ disappearing: Bool) -> Void)?

    init(store: ComposerStore?) {
        self.store = store
        do {
            if let index = try store?.read("index") {
                items = try JSONDecoder().decode([DraftAttachment].self, from: index)
            }
        } catch { storageError = "Couldn’t reopen all attachments." }
    }

    private func save() {
        do { try store?.write(items.isEmpty ? nil : JSONEncoder().encode(items), as: "index") }
        catch { storageError = "Couldn’t save the attachment draft." }
        changed?(waitingItems)
    }

    /// Keeps these, sealed, until there's a connection.
    func wait(_ ids: [UUID], reply: String?, disappearing: Bool) {
        for index in items.indices where ids.contains(items[index].id) && !items[index].mayHaveSent && items[index].id != active {
            items[index].waiting = .init(reply: reply, disappearing: disappearing)
            items[index].failure = nil
        }
        save()
    }

    /// It can't go as things are. It stays here to be tried again or removed.
    func stopWaiting(_ id: UUID, because reason: String) {
        guard active != id, let index = items.firstIndex(where: { $0.id == id }) else { return }
        if let job = jobs.id(for: Self.jobKey(id)), jobs.job(job)?.state == .waiting {
            jobs.set(job, .failed(title: "Didn’t send", detail: "Kept in the chat"))
        }
        items[index].waiting = nil
        items[index].failure = reason
        save()
    }

    /// Returns once nothing is on its way.
    func settled() async {
        while active != nil {
            _ = await task?.result
            await Task.yield()
        }
    }

    @discardableResult
    func add(name: String, data: Data, kind: DraftAttachment.Kind) -> UUID? {
        guard let store else {
            storageError = "Attachment storage is unavailable."
            return nil
        }
        let item = DraftAttachment(id: UUID(), name: name, byteCount: data.count, kind: kind)
        do {
            try kind.validate(data.count)
            try store.write(data, as: item.id.uuidString)
            do { try store.write(JSONEncoder().encode(items + [item]), as: "index") }
            catch {
                try? store.write(nil, as: item.id.uuidString)
                throw error
            }
            items.append(item)
            return item.id
        } catch {
            storageError = (error as? MessagesError)?.message ?? "Couldn’t save the attachment draft."
            return nil
        }
    }

    #if DEBUG
    /// One waiting, one on its way and one that failed, for a sample picture.
    func applySample(_ pictures: [Data]) {
        for (index, data) in pictures.enumerated() { add(name: "Map \(index + 1).png", data: data, kind: .photo) }
        guard items.count >= 3 else { return }
        active = items[1].id
        progress = 0.64
        items[2].failure = "Map 3.png didn’t send."
    }
    #endif

    /// After a restart only the chat queue owns these sends. Never make them retryable.
    func reconcile(_ messages: [ChatMessage]) {
        guard items.contains(where: { $0.mayHaveSent }) else { return }
        let sent = Set(messages.compactMap { $0.isOwn && $0.state == .sent ? $0.uploadID : nil })
        for item in items where item.mayHaveSent && sent.contains(item.id) {
            discard(item.id)
        }
    }

    func discard(_ id: UUID) {
        guard active != id else { return }
        if let job = jobs.id(for: Self.jobKey(id)), jobs.job(job)?.isOver == false { jobs.end(job) }
        items.removeAll { $0.id == id }
        save()
        do {
            try store?.write(nil, as: id.uuidString)
            try store?.write(nil, as: id.uuidString + ChatFileManifest.suffix)
        }
        catch { storageError = "Couldn’t remove the saved attachment." }
    }

    func cancel() {
        cancellation = UUID()
        task?.cancel()
    }

    func deliver(_ id: UUID, channel: any ChatChannel, reply: String?, disappearing: Bool) async -> Bool {
        guard let store, active == nil, let index = items.firstIndex(where: { $0.id == id && !$0.mayHaveSent }) else { return false }
        let item = items[index]
        items[index].failure = nil
        active = id
        progress = nil
        let job = startJob(item, disappearing: disappearing)
        let attempt = Task { [weak self] in
            try Task.checkCancellation()
            let upload: ComposerUpload
            var temporary: [URL] = []
            defer { for file in temporary { VideoFiles.remove(file) } }
            switch item.kind {
            case .photo:
                var photo = try await Task.detached { try PhotoPrep.prepare(store.payload(id)) }.value
                photo.disappearingAtSend = disappearing
                upload = .photo(photo)
            case .video:
                let original = try store.stageVideo(id)
                temporary.append(original)
                let video = try await VideoPrep.prepare(original, outputDirectory: original.deletingLastPathComponent())
                temporary.append(video.file)
                upload = .video(video)
            case .file(let mime):
                let data = try await Task.detached(priority: .userInitiated) {
                    try store.payload(id)
                }.value
                try Task.checkCancellation()
                if self?.sendsInParts == true, data.count > ResumableUploadPlan.defaultChunkSize,
                   !(mime == "audio/mp4" && VoiceAttachmentMeta.parse(item.name) != nil),
                   let transport = channel as? any ChatChunkTransport {
                    let manifest = try await ChatFileManifest.prepare(data, id: id, store: store,
                                                                     transport: transport) { fraction in
                        Task { @MainActor in
                            guard self?.active == id else { return }
                            self?.progress = fraction * 0.99
                            self?.report(job, item, fraction * 0.99)
                        }
                    }
                    upload = .manifest(manifest, name: item.name)
                } else {
                    upload = .file(data, name: item.name, mime: mime)
                }
            }
            try Task.checkCancellation()
            guard let self else { throw CancellationError() }
            // Reopening while the SDK owns the send must never enable a duplicate.
            guard let current = self.items.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
            self.items[current].mayHaveSent = true
            self.items[current].failure = "May have sent"
            try store.write(JSONEncoder().encode(self.items), as: "index")
            try Task.checkCancellation()
            let base: Double
            if case .manifest = upload { base = 0.99 } else { base = 0 }
            try await channel.upload(upload, uploadID: id, replyingTo: reply) { fraction in
                Task { @MainActor in
                    guard self.active == id else { return }
                    self.progress = base + (1 - base) * fraction
                    self.report(job, item, base + (1 - base) * fraction)
                }
            }
        }
        task = attempt
        let result = await attempt.result
        task = nil
        active = nil
        switch result {
        case .success:
            jobs.finish(job)
            discard(id)
            return true
        case .failure(let error):
            if let i = items.firstIndex(where: { $0.id == id }) {
                items[i].waiting = nil
                if error as? MessagesError == .deliveryUnknown {
                    items[i].mayHaveSent = true
                    items[i].failure = "May have sent"
                } else if error as? MessagesError == .offline, !attempt.isCancelled {
                    // It never reached the chat's own queue, so it's safe to send again.
                    items[i].mayHaveSent = false
                    items[i].waiting = .init(reply: reply, disappearing: disappearing)
                } else {
                    items[i].needsKeys = error as? MessagesError == .missingKeys
                    items[i].mayHaveSent = false
                    items[i].failure = attempt.isCancelled ? "Upload cancelled" : MessagesModel.describe(error)
                }
                save()
                settle(job, items[i], reply: reply)
            }
            return false
        }
    }

    private static func jobKey(_ id: UUID) -> String { "message-\(id.uuidString)" }

    private func startJob(_ item: DraftAttachment, disappearing: Bool) -> UUID {
        let icon: String = switch item.kind {
        case .photo: "photo"
        case .video: "video"
        case .file(let mime): mime == "audio/mp4" ? "waveform" : "doc"
        }
        let line = ProgressJob(module: .messages, name: item.displayName, icon: icon,
                               destination: destination.map { "To \($0.title)" } ?? "To a chat",
                               key: Self.jobKey(item.id), item: destination?.room, step: "Sending")
        // No pause: an upload on its way can only be stopped.
        var controls = ProgressControls()
        let id = item.id
        controls.cancel = { [weak self] () -> String in self?.stopFromBox(id) ?? "" }
        if let again = retry {
            controls.retry = { () -> Void in again(id, disappearing) }
        }
        return jobs.start(line, controls: controls)
    }

    private func stopFromBox(_ id: UUID) -> String {
        let kept = "Not sent. It’s kept in the chat."
        guard active == id else {
            stopWaiting(id, because: "Upload cancelled")
            return kept
        }
        let handedOver = items.first { $0.id == id }?.mayHaveSent == true
        cancel()
        return handedOver ? "It may already have been sent." : kept
    }

    /// Bytes for a file sent as it is. A photo or video is made smaller first, so only its share is true.
    private func report(_ job: UUID, _ item: DraftAttachment, _ fraction: Double) {
        let amount: ProgressJob.Amount = if case .file = item.kind {
            .bytes(done: Int(Double(item.byteCount) * fraction), total: item.byteCount)
        } else {
            .share(fraction)
        }
        jobs.report(job, amount)
    }

    private func settle(_ job: UUID, _ item: DraftAttachment, reply: String?) {
        // Cancelled from the box: it already says so.
        guard jobs.job(job)?.isOver == false else { return }
        if item.waiting != nil {
            jobs.set(job, .waiting)
        } else if item.mayHaveSent {
            // Never sent again from here: only the chat can show whether it arrived.
            var controls = jobs.controls(of: job)
            controls.retry = nil
            jobs.replace(controls, of: job)
            jobs.set(job, .failed(title: "May have sent", detail: "Check the chat"))
        } else {
            // A retry that answers a message, or needs keys first, is the chat's to do.
            if item.needsKeys || reply != nil {
                var controls = jobs.controls(of: job)
                controls.retry = nil
                jobs.replace(controls, of: job)
            }
            jobs.set(job, .failed(title: "Didn’t send", detail: "Kept in the chat"))
        }
    }
}
