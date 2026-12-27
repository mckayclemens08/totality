import Foundation
import Testing
import TotalityCore
@testable import TotalityClock

private actor Stage2ClockRemote: SyncRemote {
    private var rows: [UUID: (SealedObject, String)] = [:]
    func forCurrentAccount() async throws -> any SyncRemote { self }
    func list() async throws -> [RemoteRecord] {
        rows.map { RemoteRecord(id: $0.key, kind: $0.value.0.kind, hash: $0.value.1, byteCount: $0.value.0.meta.count) }
    }
    func fetch(_ id: UUID, reusing local: SealedObject?) async throws -> SealedObject? { rows[id]?.0 }
    func upload(_ object: SealedObject, expected: String?, replacingDeleted: Bool) async throws {
        rows[object.id] = (object, object.hash)
    }
    func delete(_ id: UUID, expected: String) async throws { rows[id] = nil }
}

private final class Stage2ClockStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { lock.withLock { blobs[name] = nil } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
}

private final class Stage2ClockState: SyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [UUID: String] = [:]
    func load() throws -> [UUID: String] { lock.withLock { map } }
    func save(_ state: [UUID: String]) throws { lock.withLock { map = state } }
}

@Suite("Stage 2 Clock alarms sync")
struct Stage2AlarmsSyncTests {
    @Test func syncedAlarmsArriveTurnedOffOnNewDeviceAndSanitizeOwnSound() async throws {
        let key = try ContentRootKey.generate()
        let otherKey = try ContentRootKey.generate()
        let remote = Stage2ClockRemote()
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let bookA = ClockBook(store: Stage2ClockStore(), rootKey: key)
        let ownSoundID = UUID()
        let alarm = ClockAlarm(
            hour: 6, minute: 30, label: "Train", weekdays: [2, 3, 4, 5, 6],
            isOn: true, sound: .own(ownSoundID), updatedAt: now
        )
        let sleep = SleepSchedule(bedHour: 22, bedMinute: 30, wakeHour: 6, wakeMinute: 30, isOn: true, sound: .own(ownSoundID), updatedAt: now)
        _ = try await bookA.saveSyncedAlarms(ClockAlarmsRecord(alarms: [alarm], sleep: sleep, sleepUpdatedAt: now))

        let engineA = SyncEngine(areas: [bookA], remote: remote, state: Stage2ClockState())
        #expect(try await engineA.sync().uploaded == 1)

        // Device B receives the alarm and bedtime, BOTH switched OFF until turned on locally.
        let bookB = ClockBook(store: Stage2ClockStore(), rootKey: key)
        let engineB = SyncEngine(areas: [bookB], remote: remote, state: Stage2ClockState())
        #expect(try await engineB.sync().downloaded == 1)
        let deviceB = try #require(try await bookB.loadDevice())
        let received = try #require(deviceB.alarms.first)
        #expect(received.label == "Train")
        #expect(received.isOn == false)
        #expect(received.fromOtherDevice == true)
        #expect(received.sound == .standard)
        #expect(deviceB.sleep.isOn == false)
        #expect(deviceB.sleep.sound == .standard)

        // Wrong key rejects the synced alarms record.
        let bookOther = ClockBook(store: Stage2ClockStore(), rootKey: otherKey)
        let engineOther = SyncEngine(areas: [bookOther], remote: remote, state: Stage2ClockState())
        #expect(try await engineOther.sync().rejected == 1)
    }
}
