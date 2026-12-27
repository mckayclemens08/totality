import Foundation
import TotalityCore

/// The Clock's sealed records: `clock_items` holds world cities, timer presets and the stopwatch;
/// `clock_alarms` syncs alarms and bedtime (starting off on new devices); the device record holds
/// timers, custom sound files and this device's own alarm switches.
public actor ClockBook {
    public static let itemsSuffix = ".clock"
    public static let alarmsSuffix = ".clock-alarms"
    public static let deviceSuffix = ".clock-device"
    /// How a key move finds the records to seal again.
    public static let sealedPurposes: [String: KeyPurpose] = [
        itemsSuffix: .clockItems,
        alarmsSuffix: .clockDevice,
        deviceSuffix: .clockDevice,
    ]

    private let items: SealedRecordStore<ClockItems>
    private let syncedAlarms: SealedRecordStore<ClockAlarmsRecord>
    private let device: SealedRecordStore<ClockDevice>
    private var pendingItems: SealedRecordStore<ClockItems>.Pending?
    private var pendingAlarms: SealedRecordStore<ClockAlarmsRecord>.Pending?

    public init(store: any BlobStore, rootKey: ContentRootKey) {
        // The labels give the records' IDs with the key. Never change them.
        items = SealedRecordStore(store: store, rootKey: rootKey, kind: .clockItems, label: "clock-items", suffix: Self.itemsSuffix, purpose: .clockItems)
        syncedAlarms = SealedRecordStore(store: store, rootKey: rootKey, kind: .clockAlarms, label: "clock-alarms", suffix: Self.alarmsSuffix, purpose: .clockDevice)
        device = SealedRecordStore(store: store, rootKey: rootKey, kind: .clockItems, label: "clock-device", suffix: Self.deviceSuffix, purpose: .clockDevice)
    }

    /// The synced record, or nil when nothing's been kept yet.
    public func loadItems() throws -> ClockItems? {
        try items.load()
    }

    public func loadAlarmsRecord() throws -> ClockAlarmsRecord? {
        try syncedAlarms.load()
    }

    public func loadDevice() throws -> ClockDevice? {
        try migrateLegacyAlarmsIfNeeded()
        let local = try device.load()
        guard let remote = try syncedAlarms.load() else { return local }
        let base = local ?? ClockDevice()
        return remote.applied(to: base)
    }

    /// Seeds `clock_alarms` once from untouched legacy `ClockDevice` alarms/bedtime with valid timestamps,
    /// so upgrading and switching phones never loses alarms the user didn't edit (CLK-02, GAP-38).
    private func migrateLegacyAlarmsIfNeeded(now: Date = Date()) throws {
        guard try syncedAlarms.load() == nil, let local = try device.load() else { return }
        let hasSleep = local.sleep.isOn || local.sleep != SleepSchedule()
        guard !local.alarms.isEmpty || hasSleep else { return }
        let stamp = local.updatedAt > .distantPast ? local.updatedAt : now
        let seededAlarms = local.alarms.map { alarm -> ClockAlarm in
            var copy = alarm
            copy.updatedAt = alarm.updatedAt ?? stamp
            return copy
        }
        var seededSleep: SleepSchedule?
        var sleepStamp = Date.distantPast
        if hasSleep {
            var sleep = local.sleep
            sleepStamp = sleep.updatedAt ?? stamp
            sleep.updatedAt = sleepStamp
            seededSleep = sleep
        }
        try syncedAlarms.write(ClockAlarmsRecord(
            alarms: seededAlarms,
            sleep: seededSleep,
            sleepUpdatedAt: sleepStamp
        ))
        // Persist valid timestamps on local device too so future edits compare accurately.
        var updatedLocal = local
        updatedLocal.alarms = seededAlarms
        if let seededSleep { updatedLocal.sleep = seededSleep }
        try device.write(updatedLocal)
    }

    /// Adds `value` to what's kept and returns the result, so another device's changes are never lost.
    @discardableResult
    public func save(_ value: ClockItems) throws -> ClockItems {
        let stored = try items.load()
        let merged = stored.map { ClockItems.merged($0, value) } ?? value
        if merged != stored { try items.write(merged) }
        return merged
    }

    public func save(_ value: ClockDevice) throws {
        try device.write(value)
    }

    @discardableResult
    public func saveSyncedAlarms(_ value: ClockAlarmsRecord) throws -> ClockAlarmsRecord {
        let stored = try syncedAlarms.load()
        let merged = stored.map { ClockAlarmsRecord.merged($0, value) } ?? value
        if merged != stored { try syncedAlarms.write(merged) }
        return merged
    }
}

extension ClockBook: SyncArea {
    public nonisolated var kinds: Set<ContentKind> { [.clockItems, .clockAlarms] }

    public func sealedObjectIDs() throws -> [UUID] {
        try? migrateLegacyAlarmsIfNeeded()
        return try items.ids() + syncedAlarms.ids()
    }

    public func sealedHash(of id: UUID) throws -> String? {
        try sealedObject(id)?.hash
    }

    public func sealedObject(_ id: UUID) throws -> SealedObject? {
        if (try? items.ids().contains(id)) == true { return try items.object(id) }
        if (try? syncedAlarms.ids().contains(id)) == true { return try syncedAlarms.object(id) }
        return nil
    }

    public func verifiedObject(_ id: UUID) throws -> SealedObject? {
        if (try? items.ids().contains(id)) == true { return try items.verified(id) }
        if (try? syncedAlarms.ids().contains(id)) == true { return try syncedAlarms.verified(id) }
        return nil
    }

    public func store(_ object: SealedObject, ifLocalHash expected: String?) throws {
        if object.kind == .clockAlarms {
            try syncedAlarms.take(object, ifLocalHash: expected, pending: &pendingAlarms)
        } else {
            try items.take(object, ifLocalHash: expected, pending: &pendingItems)
        }
    }

    /// A server's word that the record was deleted can't be proved, and nothing here deletes it, so it stays.
    public func removeObject(_ id: UUID, ifLocalHash expected: String) throws {}

    public func deletedObjectIDs() throws -> Set<UUID> { [] }

    public func clearDeletion(_ id: UUID) throws {}

    /// Both sides' changes, the later of each.
    public func resolveConflict(local: SealedObject, remote: SealedObject) throws -> ConflictResolution {
        if local.kind == .clockAlarms, remote.kind == .clockAlarms {
            pendingAlarms = try syncedAlarms.conflict(local: local, remote: remote)
            return .keepRemote
        }
        pendingItems = try items.conflict(local: local, remote: remote)
        return .keepRemote
    }

    public func emptyOldTrash() throws {}
}
