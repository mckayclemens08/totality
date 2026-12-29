import Foundation
import TotalityCore

/// A word match inside a message timeline (D3 / GAP-03).
public struct MessageSearchResult: Identifiable, Equatable, Sendable {
    public let id: String
    public let roomID: String
    public let roomTitle: String
    public let eventID: String
    public let senderName: String
    public let snippet: String
    public let timestamp: Date
    public let expiresAt: Date?

    public init(
        roomID: String,
        roomTitle: String,
        eventID: String,
        senderName: String,
        snippet: String,
        timestamp: Date, expiresAt: Date? = nil
    ) {
        self.id = "\(roomID)::\(eventID)"
        self.roomID = roomID
        self.roomTitle = roomTitle
        self.eventID = eventID
        self.senderName = senderName
        self.snippet = snippet
        self.timestamp = timestamp
        self.expiresAt = expiresAt
    }
}

/// Keep the SDK subscription only as long as its displayed snapshot. The SDK
/// listener holds the continuation, never this owner or its cancellation closure.
public final class MessageSearchWatch: Sendable {
    let changes: AsyncStream<Void>
    private let cancel: @Sendable () -> Void

    public init(changes: AsyncStream<Void>, cancel: @escaping @Sendable () -> Void) {
        self.changes = changes
        self.cancel = cancel
    }

    deinit { cancel() }
}

/// A complete snapshot through the requested SDK page. Replace previous hits so
/// that an edit or a redaction can remove a match while paging.
public struct MessageSearchPage: Sendable {
    public let results: [MessageSearchResult]
    public let hasMore: Bool
    public let failed: Bool

    public let watch: MessageSearchWatch?

    public init(results: [MessageSearchResult] = [], hasMore: Bool = false, failed: Bool = false,
                watch: MessageSearchWatch? = nil) {
        self.watch = watch
        self.results = results
        self.hasMore = hasMore
        self.failed = failed
    }

    /// Either an SDK diff or a disappearing message invalidates this page.
    func waitForChange() async -> Bool {
        let expiry = results.compactMap(\.expiresAt).min()
        return await withTaskGroup(of: Bool.self) { group in
            if let watch {
                group.addTask {
                    for await _ in watch.changes { return true }
                    return false
                }
            }
            if let expiry {
                group.addTask {
                    do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) }
                    catch { return false }
                    return true
                }
            }
            let changed = await group.next() ?? false
            group.cancelAll()
            return changed
        }
    }
}

/// Honest coverage disclosure for on-device message-word search (D3 / GAP-03).
public enum MessageSearchCopy {
    public static let coverageLine = "Searches on this iPhone. Covers about the last 3 months — open older chats to include them."
    public static let noMatches = "No messages match"
}

/// Per-account encrypted message-word index (D3 / GAP-03).
/// Holds only decrypted message text that the current account can read, encrypted with `ContentCipher`
/// when persisted on disk, and wiped completely on sign-out.
public actor MessageWordIndex {
    private struct Entry: Codable, Sendable {
        let roomID: String
        let roomTitle: String
        let eventID: String
        let senderName: String
        let text: String
        let timestamp: Date
    }

    public static let maxEntries = 25_000
    public static let defaultWindowSeconds: TimeInterval = 90 * 24 * 60 * 60
    private static let objectID = UUID(uuidString: "A1B2C3D4-E5F6-4789-8012-34567890ABCD")!

    private var entries: [String: Entry] = [:]
    private let fileURL: URL?
    private let cipherKey: ObjectKey?
    private var loaded = false

    public init(fileURL: URL? = nil, cipherKey: ObjectKey? = nil) {
        self.fileURL = fileURL
        self.cipherKey = cipherKey
    }

    public func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, let key = cipherKey,
              let sealed = try? Data(contentsOf: fileURL),
              let plain = try? ContentCipher.open(sealed, key: key, objectID: Self.objectID),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: plain) else { return }
        entries = decoded
    }

    public func index(
        roomID: String,
        roomTitle: String,
        eventID: String,
        senderName: String,
        text: String,
        timestamp: Date
    ) {
        loadIfNeeded()
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !eventID.isEmpty else { return }
        let key = "\(roomID)::\(eventID)"
        entries[key] = Entry(
            roomID: roomID,
            roomTitle: roomTitle,
            eventID: eventID,
            senderName: senderName,
            text: cleaned,
            timestamp: timestamp
        )
        if entries.count > Self.maxEntries {
            let overflow = entries.count - Self.maxEntries
            let oldestKeys = entries.sorted { $0.value.timestamp < $1.value.timestamp }.prefix(overflow).map(\.key)
            for k in oldestKeys { entries.removeValue(forKey: k) }
        }
    }

    public func removeRoom(_ roomID: String) {
        loadIfNeeded()
        entries = entries.filter { $0.value.roomID != roomID }
        save()
    }

    public func search(_ query: String, limit: Int = 40) -> [MessageSearchResult] {
        loadIfNeeded()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let terms = SearchText.terms(in: trimmed)
        guard !terms.isEmpty else { return [] }
        let matches = entries.values.filter { entry in
            let fields = [entry.text, entry.senderName, entry.roomTitle]
            return terms.allSatisfy { term in fields.contains { SearchText.find(term, in: $0) != nil } }
        }
        return matches
            .sorted { $0.timestamp > $1.timestamp }
            .prefix(limit)
            .map { entry in
                MessageSearchResult(
                    roomID: entry.roomID,
                    roomTitle: entry.roomTitle,
                    eventID: entry.eventID,
                    senderName: entry.senderName,
                    snippet: entry.text,
                    timestamp: entry.timestamp
                )
            }
    }

    public func save() {
        guard let fileURL, let key = cipherKey,
              let plain = try? JSONEncoder().encode(entries),
              let sealed = try? ContentCipher.seal(plain, key: key, objectID: Self.objectID) else { return }
        try? sealed.write(to: fileURL, options: .atomic)
    }

    /// Wipes both in-memory entries and the sealed file on disk (called on sign-out or role revocation).
    public func wipe() {
        entries.removeAll()
        loaded = true
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    public var count: Int {
        loadIfNeeded()
        return entries.count
    }
}
