import Foundation
import TotalityCore

public enum AIVaultError: Error, Equatable {
    case closed
    case incompleteActivity
}

struct AIGrantChange: Codable, Sendable {
    let grants: [AIAccessGrant]
    let entry: AIActivityEntry
    let revokesAccess: Bool
}

struct AIActivityPage: Sendable {
    struct Cursor: Hashable, Sendable {
        let chunk: Int
        let end: Int
    }

    let entries: [AIActivityEntry]
    let next: Cursor?
}

/// Seals Ask Totality's grants, activity log, and recent on-device turns under the account's content root key.
public actor AIVault {
    public static let grantsSuffix = ".aigrants"
    public static let activitySuffix = ".aiactivity"
    public static let memorySuffix = ".aimemory"
    static let pendingGrantsSuffix = ".aigrantchange"
    public static let sealedPurposes: [String: KeyPurpose] = [
        grantsSuffix: .aiGrants,
        pendingGrantsSuffix: .aiGrants,
        activitySuffix: .aiActivity,
        memorySuffix: .aiMemory,
    ]

    static let activityChunkSize = 64

    // The head holds only the newest chunk. When it fills, publish the previous head at its
    // numbered address before replacing the head. A failure leaves the old head readable.
    private struct ActivityHead: Codable {
        var first = 0
        var last = 0
        var entries: [AIActivityEntry] = []
    }

    private let store: any BlobStore
    private let rootKey: ContentRootKey
    private var isClosed = false
    private var cachedHead: ActivityHead?

    public init(store: any BlobStore, rootKey: ContentRootKey) {
        self.store = store
        self.rootKey = rootKey
    }

    public func close() {
        isClosed = true
        cachedHead = nil
    }

    public func grants() -> [AIAccessGrant]? {
        do {
            guard try pendingGrantChange() == nil else { return nil }
            return try open(grantsID, purpose: .aiGrants, suffix: Self.grantsSuffix)
        } catch { return nil }
    }

    func pendingGrantChange() throws -> AIGrantChange? {
        try open(pendingGrantsID, purpose: .aiGrants, suffix: Self.pendingGrantsSuffix)
    }

    func commitGrantChange(_ change: AIGrantChange) throws {
        do {
            try write(change, id: pendingGrantsID, purpose: .aiGrants, suffix: Self.pendingGrantsSuffix)
        } catch {
            // If a recovery record cannot be staged, try removing the old grants. The model still
            // denies access and retains the requested change for a retry.
            if change.revokesAccess, !isClosed { try? store.delete(name(grantsID, Self.grantsSuffix)) }
            throw error
        }
        try saveGrants(change.grants)
        try store.delete(name(pendingGrantsID, Self.pendingGrantsSuffix))
    }

    func noteRead(_ module: ModuleID, at date: Date) throws {
        guard var grants = grants(), let index = grants.firstIndex(where: { $0.module == module && $0.read }) else { return }
        grants[index].lastUsed = max(grants[index].lastUsed ?? date, date)
        try saveGrants(grants)
    }

    private func saveGrants(_ grants: [AIAccessGrant]) throws {
        try write(grants, id: grantsID, purpose: .aiGrants, suffix: Self.grantsSuffix)
    }

    func appendActivity(_ entry: AIActivityEntry) throws {
        var head = try activityHead()
        if head.entries.count == Self.activityChunkSize {
            try write(head.entries, id: chunkID(head.last), purpose: .aiActivity, suffix: Self.activitySuffix)
            head.last += 1
            head.entries = []
        }
        head.entries.append(entry)
        try saveHead(head)
    }

    func activityPage(before cursor: AIActivityPage.Cursor? = nil,
                      including: @Sendable (AIActivityEntry) -> Bool = { _ in true }) throws -> AIActivityPage {
        let head = try activityHead()
        var chunk = min(cursor?.chunk ?? head.last, head.last)
        var end = cursor?.end
        var result: [AIActivityEntry] = []
        while chunk >= head.first {
            try Task.checkCancellation()
            let entries = try activityChunk(chunk, head: head)
            var index = min(end ?? entries.count, entries.count)
            while index > 0 {
                index -= 1
                let entry = entries[index]
                guard including(entry) else { continue }
                if result.count == Self.activityChunkSize {
                    return AIActivityPage(entries: result, next: .init(chunk: chunk, end: index + 1))
                }
                result.append(entry)
            }
            chunk -= 1
            end = nil
        }
        return AIActivityPage(entries: result, next: nil)
    }

    func updateActivity(id: UUID, result: String, outcome: AIActivityEntry.Outcome) throws {
        var head = try activityHead()
        for chunk in stride(from: head.last, through: head.first, by: -1) {
            var entries = try activityChunk(chunk, head: head)
            guard let index = entries.firstIndex(where: { $0.id == id }) else { continue }
            entries[index].result = result
            entries[index].outcome = outcome
            if chunk == head.last {
                head.entries = entries
                try saveHead(head)
            } else {
                try write(entries, id: chunkID(chunk), purpose: .aiActivity, suffix: Self.activitySuffix)
            }
            return
        }
    }

    func clearActivity(before cutoff: Date) throws {
        var head = try activityHead()
        let first = head.first
        for chunk in first..<head.last {
            let entries = try activityChunk(chunk, head: head)
            let kept = entries.filter { $0.date >= cutoff }
            if kept.count != entries.count {
                try write(kept, id: chunkID(chunk), purpose: .aiActivity, suffix: Self.activitySuffix)
            }
            if kept.isEmpty, chunk == head.first { head.first += 1 }
        }
        head.entries.removeAll { $0.date < cutoff }
        try saveHead(head)
        for chunk in first..<head.first {
            try store.delete(name(chunkID(chunk), Self.activitySuffix))
        }
    }

    func exportActivity(to url: URL) throws {
        let head = try activityHead()
        #if os(iOS)
        try Data().write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try Data().write(to: url, options: .atomic)
        #endif
        do {
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            for chunk in stride(from: head.last, through: head.first, by: -1) {
                try Task.checkCancellation()
                for entry in try activityChunk(chunk, head: head).reversed() {
                    let line = [entry.date.formatted(.iso8601), entry.moduleName, entry.kind.rawValue, AISecretRedactor.redact(entry.what), entry.result.map(AISecretRedactor.redact)]
                        .compactMap { $0 }.joined(separator: " · ")
                    try file.write(contentsOf: Data((line + "\n").utf8))
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    public func messages() -> [AIMessage]? {
        try? open(memoryID, purpose: .aiMemory, suffix: Self.memorySuffix)
    }

    public func saveMessages(_ messages: [AIMessage]) throws {
        try write(messages, id: memoryID, purpose: .aiMemory, suffix: Self.memorySuffix)
    }

    public func schedules() -> AISchedules? {
        try? open(schedulesID, purpose: .aiMemory, suffix: Self.memorySuffix)
    }

    public func saveSchedules(_ schedules: AISchedules) throws {
        try write(schedules, id: schedulesID, purpose: .aiMemory, suffix: Self.memorySuffix)
    }

    private func activityHead() throws -> ActivityHead {
        guard !isClosed else { throw AIVaultError.closed }
        if let cachedHead { return cachedHead }
        if let head: ActivityHead = try open(activityHeadID, purpose: .aiActivity, suffix: Self.activitySuffix) {
            // A crash between publishing the head and deleting the original must never replay it.
            try? store.delete(name(activityID, Self.activitySuffix))
            cachedHead = head
            return head
        }
        guard let legacy: [AIActivityEntry] = try open(activityID, purpose: .aiActivity, suffix: Self.activitySuffix) else {
            return ActivityHead()
        }
        // The original format must be opened once in full. It remains intact until all chunks
        // are sealed and the new head is published, so any interrupted conversion can run again.
        let ordered = legacy.enumerated().sorted {
            $0.element.date == $1.element.date ? $0.offset > $1.offset : $0.element.date < $1.element.date
        }.map(\.element)
        var head = ActivityHead()
        var start = 0
        while ordered.count - start > Self.activityChunkSize {
            let end = start + Self.activityChunkSize
            try write(Array(ordered[start..<end]), id: chunkID(head.last), purpose: .aiActivity, suffix: Self.activitySuffix)
            head.last += 1
            start = end
        }
        head.entries = Array(ordered[start...])
        try saveHead(head)
        try? store.delete(name(activityID, Self.activitySuffix))
        return head
    }

    private func activityChunk(_ chunk: Int, head: ActivityHead) throws -> [AIActivityEntry] {
        if chunk == head.last { return head.entries }
        guard let entries: [AIActivityEntry] = try open(chunkID(chunk), purpose: .aiActivity, suffix: Self.activitySuffix) else {
            throw AIVaultError.incompleteActivity
        }
        return entries
    }

    private func saveHead(_ head: ActivityHead) throws {
        try write(head, id: activityHeadID, purpose: .aiActivity, suffix: Self.activitySuffix)
        cachedHead = head
    }

    private var grantsID: UUID { rootKey.derivedID(from: "ai-grants:all") }
    private var pendingGrantsID: UUID { rootKey.derivedID(from: "ai-grants:pending") }
    private var activityID: UUID { rootKey.derivedID(from: "ai-activity:all") }
    private var activityHeadID: UUID { rootKey.derivedID(from: "ai-activity:head") }
    private func chunkID(_ chunk: Int) -> UUID { rootKey.derivedID(from: "ai-activity:chunk:\(chunk)") }
    private var memoryID: UUID { rootKey.derivedID(from: "ai-memory:recent") }
    private var schedulesID: UUID { rootKey.derivedID(from: "ai-memory:schedules") }
    private func name(_ id: UUID, _ suffix: String) -> String { id.uuidString.lowercased() + suffix }

    private func open<T: Decodable>(_ id: UUID, purpose: KeyPurpose, suffix: String) throws -> T? {
        guard !isClosed else { throw AIVaultError.closed }
        guard let sealed = try store.read(name(id, suffix)) else { return nil }
        let key = rootKey.objectKey(for: id, purpose: purpose)
        return try JSONDecoder().decode(T.self, from: ContentCipher.open(sealed, key: key, objectID: id))
    }

    private func write<T: Encodable>(_ value: T, id: UUID, purpose: KeyPurpose, suffix: String) throws {
        guard !isClosed else { throw AIVaultError.closed }
        let key = rootKey.objectKey(for: id, purpose: purpose)
        try store.write(try ContentCipher.seal(JSONEncoder().encode(value), key: key, objectID: id), as: name(id, suffix))
    }
}
