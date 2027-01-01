import Foundation
import TotalityCore

/// Per-event alert offsets set on Google Calendar events (CAL-15). Synced sealed between the person's
/// Totality devices and never sent to Google.
public struct GoogleEventAlerts: Codable, Equatable, Sendable, MergedRecord {
    public struct Entry: Codable, Equatable, Sendable {
        public var minutes: [Int]
        public var updatedAt: Date

        public init(minutes: [Int], updatedAt: Date) {
            self.minutes = minutes
            self.updatedAt = updatedAt
        }
    }

    public var entries: [String: Entry]

    public init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    public var asDictionary: [String: [Int]] {
        entries.compactMapValues { $0.minutes.isEmpty ? nil : $0.minutes }
    }

    public static func merged(_ one: GoogleEventAlerts, _ other: GoogleEventAlerts) -> GoogleEventAlerts {
        var result = one.entries
        for (id, entry) in other.entries {
            if let existing = result[id], existing.updatedAt > entry.updatedAt { continue }
            result[id] = entry
        }
        return GoogleEventAlerts(entries: result)
    }
}

/// Sealed, synced store for alerts placed on Google Calendar events (CAL-15).
public actor GoogleEventAlertsBook: SyncArea {
    public static let suffix = ".galerts"
    public static let sealedPurposes: [String: KeyPurpose] = [suffix: .calendarAlerts]

    private let record: SealedRecordStore<GoogleEventAlerts>
    private var pending: SealedRecordStore<GoogleEventAlerts>.Pending?

    public init(store: any BlobStore, rootKey: ContentRootKey) {
        record = SealedRecordStore(
            store: store, rootKey: rootKey, kind: .calendarAlerts,
            label: "calendar-google-alerts", suffix: Self.suffix, purpose: .calendarAlerts
        )
    }

    public func load() throws -> GoogleEventAlerts? {
        try record.load()
    }

    @discardableResult
    public func save(_ value: GoogleEventAlerts) throws -> GoogleEventAlerts {
        let existing = try record.load()
        let merged = existing.map { GoogleEventAlerts.merged($0, value) } ?? value
        if merged != existing { try record.write(merged) }
        return merged
    }

    public nonisolated var kinds: Set<ContentKind> { [.calendarAlerts] }

    public func sealedObjectIDs() throws -> [UUID] { try record.ids() }

    public func sealedHash(of id: UUID) throws -> String? { try record.object(id)?.hash }

    public func sealedObject(_ id: UUID) throws -> SealedObject? { try record.object(id) }

    public func verifiedObject(_ id: UUID) throws -> SealedObject? { try record.verified(id) }

    public func store(_ object: SealedObject, ifLocalHash expected: String?) throws {
        try record.take(object, ifLocalHash: expected, pending: &pending)
    }

    public func removeObject(_ id: UUID, ifLocalHash expected: String) throws {}

    public func deletedObjectIDs() throws -> Set<UUID> { [] }

    public func clearDeletion(_ id: UUID) throws {}

    public func resolveConflict(local: SealedObject, remote: SealedObject) throws -> ConflictResolution {
        pending = try record.conflict(local: local, remote: remote)
        return .keepRemote
    }

    public func emptyOldTrash() throws {}
}
