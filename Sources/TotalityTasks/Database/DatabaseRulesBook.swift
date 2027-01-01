import Foundation
import TotalityCore

/// Database automation rule definitions wrapped for sealed account sync (GAP-38).
/// Execution history (`runs`), `seen` snapshots, and `handled` schedule timestamps stay on each device.
public struct DatabaseRulesRecord: Codable, Equatable, Sendable, MergedRecord {
    public var rules: [String: DBAutomation]
    public var removed: [String: Date]
    /// Each database's personal views, by its ID. Nil in a record from before they moved here.
    public var personal: [String: DatabasePersonal]?

    public init(rules: [String: DBAutomation] = [:], removed: [String: Date] = [:], personal: [String: DatabasePersonal]? = nil) {
        self.rules = rules
        self.removed = removed
        self.personal = personal
    }

    public static func merged(_ one: DatabaseRulesRecord, _ other: DatabaseRulesRecord) -> DatabaseRulesRecord {
        let removed = one.removed.merging(other.removed, uniquingKeysWith: max)
        var rules: [String: DBAutomation] = [:]
        for (id, rule) in Array(one.rules) + Array(other.rules) {
            let stamp = rule.updatedAt ?? .distantPast
            if let gone = removed[id], gone >= stamp { continue }
            if let existing = rules[id], (existing.updatedAt ?? .distantPast) > stamp { continue }
            rules[id] = rule
        }
        let personal = (one.personal ?? [:]).merging(other.personal ?? [:], uniquingKeysWith: DatabasePersonal.merged)
        return DatabaseRulesRecord(rules: rules, removed: removed, personal: personal.isEmpty ? nil : personal)
    }
}

/// Sealed, synced store for database automation rule definitions (GAP-38).
public actor DatabaseRulesBook: SyncArea {
    public static let suffix = ".dbrules"
    public static let sealedPurposes: [String: KeyPurpose] = [suffix: .dbRules]

    private let record: SealedRecordStore<DatabaseRulesRecord>
    private var pending: SealedRecordStore<DatabaseRulesRecord>.Pending?

    public init(store: any BlobStore, rootKey: ContentRootKey) {
        record = SealedRecordStore(
            store: store, rootKey: rootKey, kind: .dbRules,
            label: "database-rules", suffix: Self.suffix, purpose: .dbRules
        )
    }

    public func load() throws -> DatabaseRulesRecord? {
        try record.load()
    }

    @discardableResult
    public func save(_ value: DatabaseRulesRecord) throws -> DatabaseRulesRecord {
        let existing = try record.load()
        let merged = existing.map { DatabaseRulesRecord.merged($0, value) } ?? value
        if merged != existing { try record.write(merged) }
        return merged
    }

    /// Read without waiting, so a database opens on its last view at once. Writes replace the file whole.
    public nonisolated func peek(_ docID: UUID) -> DatabasePersonal? {
        (try? record.load())?.personal?[docID.uuidString]
    }

    public func keep(_ docID: UUID, _ personal: DatabasePersonal) throws {
        try save(DatabaseRulesRecord(personal: [docID.uuidString: personal]))
    }

    public nonisolated var kinds: Set<ContentKind> { [.dbRules] }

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
