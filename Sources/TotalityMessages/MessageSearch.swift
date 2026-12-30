import Foundation
import Observation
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
    /// This iPhone keeps about the last three months to search, and anything older in chats that were opened.
    public static func coverage(now: Date = Date(), calendar: Calendar = .current) -> String {
        let back = calendar.date(byAdding: .month, value: -3, to: now) ?? now
        return "Searched back to about \(back.formatted(.dateTime.month(.wide).day())), and further in chats you’ve opened."
    }
    public static let noMatches = "No messages match"
}

/// The search under the search field. What was found stays up while it looks again, so a message arriving somewhere
/// never blanks the page. Only different words start it empty.
@MainActor @Observable
final class MessageWordSearch {
    struct Request: Hashable {
        var words: String
        var depth: Int
        var again: Int
        var chats: Set<String>
    }

    private(set) var results: [MessageSearchResult] = []
    private(set) var searching = false
    private(set) var failed = false
    private(set) var hasMore = false
    @ObservationIgnored private var words = ""

    /// Looks, then again whenever a match changes or runs out, until it's cancelled.
    func run(_ request: Request, in model: MessagesModel) async {
        let trimmed = request.words.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != words {
            words = trimmed
            results = []
            hasMore = false
        }
        // A chat that's gone takes its matches with it at once.
        results = model.visibleMatches(results)
        failed = false
        searching = !trimmed.isEmpty
        guard searching else { return }
        while !Task.isCancelled {
            let found = await model.searchPage(trimmed, through: request.depth)
            guard !Task.isCancelled else { return }
            searching = false
            failed = found.failed
            hasMore = found.hasMore
            if !found.failed { results = found.results }
            let senders = Array(Set(results.map(\.senderName)))
            Task { await model.people.want(matrixIDs: senders) }
            guard await found.waitForChange(), !Task.isCancelled else { return }
            results = model.visibleMatches(results)
        }
    }

    func remove(_ hit: MessageSearchResult) { results.removeAll { $0.id == hit.id } }
}
