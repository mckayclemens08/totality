import Foundation
import Observation

/// One search result the person opened, kept to show under Recent.
public struct SearchRecent: Identifiable, Codable, Sendable, Hashable {
    public let hit: SearchHit
    public let opened: Date
    public var id: String { hit.id }

    public init(hit: SearchHit, opened: Date) {
        // Only what the row shows: no snippet, so less of the item sits in the file.
        self.hit = SearchHit(module: hit.module, itemID: hit.itemID, title: String(hit.title.prefix(SearchRecents.titleLimit)), date: hit.date)
        self.opened = opened
    }
}

/// The last few things opened from Search, per account. They stay on this iPhone: a file with complete
/// protection, left out of backups, and deleted when the account signs out or another one signs in.
@MainActor
@Observable
public final class SearchRecents {
    public static let shared = SearchRecents()
    nonisolated public static let limit = 8
    nonisolated public static let titleLimit = 200

    public private(set) var items: [SearchRecent] = []
    @ObservationIgnored private var owner: String?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(folder: URL = URL.applicationSupportDirectory.appending(path: "SearchRecents", directoryHint: .isDirectory),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.folder = folder
        self.now = now
    }

    /// Signs in: loads this account's list. A file that can't be read starts an empty list.
    public func open(owner: String) {
        guard self.owner != owner else { return }
        self.owner = owner
        let url = file(for: owner)
        if let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode([SearchRecent].self, from: data) {
            items = Array(decoded.prefix(Self.limit))
        } else {
            items = []
        }
    }

    /// Lets go of the list in memory. The app erases the file when the account leaves.
    public func close() {
        owner = nil
        items = []
    }

    /// Removes an account's list from this device.
    public func erase(owner: String) {
        if self.owner == owner { close() }
        try? FileManager.default.removeItem(at: file(for: owner))
    }

    public func record(_ hit: SearchHit) {
        guard owner != nil else { return }
        items.removeAll { $0.id == hit.id }
        items.insert(SearchRecent(hit: hit, opened: now()), at: 0)
        items = Array(items.prefix(Self.limit))
        save()
    }

    /// Signs in: loads this account's list off the main thread. A file that can't be read starts an empty list.
    public func openAsync(owner: String) async {
        guard self.owner != owner else { return }
        self.owner = owner
        let url = file(for: owner)
        let loaded: [SearchRecent] = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([SearchRecent].self, from: data) else { return [] }
            return Array(decoded.prefix(Self.limit))
        }.value
        guard self.owner == owner else { return }
        items = loaded
    }

    /// Restores a previously removed item for Undo (FIND-03).
    public func restore(_ recent: SearchRecent, at index: Int = 0) {
        guard owner != nil, !items.contains(where: { $0.id == recent.id }) else { return }
        let safeIndex = min(max(0, index), items.count)
        items.insert(recent, at: safeIndex)
        items = Array(items.prefix(Self.limit))
        save()
    }

    /// Restores a cleared list for Undo (FIND-03).
    public func restoreAll(_ previous: [SearchRecent]) {
        guard owner != nil else { return }
        items = Array(previous.prefix(Self.limit))
        save()
    }

    /// Forgets one, for a result that no longer opens.
    public func remove(_ id: SearchRecent.ID) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        save()
    }

    public func clear() {
        items = []
        save()
    }

    private func save() {
        guard let owner else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var excluded = folder
            try? excluded.setResourceValues(values)
            let data = try JSONEncoder().encode(items)
            #if os(iOS)
            try data.write(to: file(for: owner), options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: file(for: owner), options: .atomic)
            #endif
        } catch {
            // Recent is a convenience: a list that can't be saved is just shorter next time.
        }
    }

    private func file(for owner: String) -> URL {
        let safe = owner.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return folder.appending(path: (safe.isEmpty ? "account" : safe) + ".json")
    }
}
