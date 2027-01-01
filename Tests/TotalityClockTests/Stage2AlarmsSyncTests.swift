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

    @Test func legacyUntouchedAlarmsMigrateAutomaticallyBeforeFirstSync() async throws {
        let key = try ContentRootKey.generate()
        let remote = Stage2ClockRemote()
        let storeA = Stage2ClockStore()
        let legacyAlarm = ClockAlarm(hour: 7, minute: 15, label: "Legacy", isOn: true)
        let legacySleep = SleepSchedule(bedHour: 23, bedMinute: 0, wakeHour: 7, wakeMinute: 0, isOn: true)
        // Save directly to device record without ever touching synced alarms.
        let bookA = ClockBook(store: storeA, rootKey: key)
        try await bookA.save(ClockDevice(alarms: [legacyAlarm], sleep: legacySleep, updatedAt: .distantPast))

        let engineA = SyncEngine(areas: [bookA], remote: remote, state: Stage2ClockState())
        #expect(try await engineA.sync().uploaded == 1)

        let bookB = ClockBook(store: Stage2ClockStore(), rootKey: key)
        let engineB = SyncEngine(areas: [bookB], remote: remote, state: Stage2ClockState())
        #expect(try await engineB.sync().downloaded == 1)
        let deviceB = try #require(try await bookB.loadDevice())
        #expect(deviceB.alarms.first?.label == "Legacy")
        #expect(deviceB.alarms.first?.isOn == false)
        #expect(deviceB.alarms.first?.updatedAt != nil)
        #expect(deviceB.sleep.bedHour == 23)
        #expect(deviceB.sleep.isOn == false)
    }

    @Test @MainActor func reloadReconcilesSchedulerForRemovedAndChangedAlarms() async throws {
        final class FakeScheduler: AlarmScheduling, @unchecked Sendable {
            var scheduled: [UUID: ClockAlarm] = [:]
            var cancelled: [UUID] = []
            func access() async -> AlarmAccess { .allowed }
            func requestAccess() async -> AlarmAccess { .allowed }
            var ringsAsAlarm: Bool { true }
            func schedule(_ alarm: ClockAlarm, sound: String?) async throws { scheduled[alarm.id] = alarm }
            func cancelAlarm(_ id: UUID) async { cancelled.append(id); scheduled[id] = nil }
            func start(_ timer: RunningTimer, sound: String?, at now: Date) async throws {}
            func pause(_ timer: RunningTimer) async {}
            func cancelTimer(_ id: UUID) async {}
            func bedtimeReminder(_ sleep: SleepSchedule?) async {}
            func keepOnly(_ ids: Set<UUID>) async -> Set<UUID> { [] }
            func cancelEverything() async {}
        }
        let key = try ContentRootKey.generate()
        let book = ClockBook(store: Stage2ClockStore(), rootKey: key)
        let scheduler = FakeScheduler()
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let model = ClockModel(book: book, scheduler: scheduler, now: { now })
        await model.load()

        let alarmKeep = ClockAlarm(hour: 6, minute: 0, label: "Keep", isOn: true, updatedAt: now)
        let alarmRemove = ClockAlarm(hour: 8, minute: 0, label: "Remove", isOn: true, updatedAt: now)
        await model.save(alarmKeep)
        await model.save(alarmRemove)
        scheduler.scheduled.removeAll()
        scheduler.cancelled.removeAll()

        // Remote update reschedules alarmKeep to 6:45 and deletes alarmRemove.
        var changed = alarmKeep
        changed.hour = 6
        changed.minute = 45
        changed.updatedAt = now.addingTimeInterval(60)
        let updatedRecord = ClockAlarmsRecord(alarms: [changed], removedAlarms: [alarmRemove.id: now.addingTimeInterval(60)])
        _ = try await book.saveSyncedAlarms(updatedRecord)
        await model.reload()

        #expect(scheduler.cancelled.contains(alarmRemove.id))
        #expect(scheduler.scheduled[alarmKeep.id]?.minute == 45)
        #expect(model.alarms.first { $0.id == alarmKeep.id }?.isOn == true)
    }

    private final class Ringing: AlarmScheduling, @unchecked Sendable {
        var scheduled: [UUID: ClockAlarm] = [:]
        var allowed: AlarmAccess = .allowed
        var ringsAsAlarm: Bool { true }
        func access() async -> AlarmAccess { allowed }
        func requestAccess() async -> AlarmAccess { allowed }
        func schedule(_ alarm: ClockAlarm, sound: String?) async throws {
            scheduled[alarm.id] = alarm.isOn ? alarm : nil
        }
        func cancelAlarm(_ id: UUID) async { scheduled[id] = nil }
        func start(_ timer: RunningTimer, sound: String?, at now: Date) async throws {}
        func pause(_ timer: RunningTimer) async {}
        func cancelTimer(_ id: UUID) async {}
        func bedtimeReminder(_ sleep: SleepSchedule?) async {}
        func keepOnly(_ ids: Set<UUID>) async -> Set<UUID> { [] }
        func cancelEverything() async {}
    }

    @Test @MainActor func aBackupOnAnotherPhoneStartsWithEverythingOff() async throws {
        let store = Stage2ClockStore()
        let key = try ContentRootKey.generate()
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        func open(_ hardware: String, _ ringing: Ringing) async -> ClockModel {
            let model = ClockModel(book: ClockBook(store: store, rootKey: key), scheduler: ringing, now: { now })
            model.hardwareID = { hardware }
            await model.load()
            return model
        }
        let first = await open("phone-one", Ringing())
        let alarm = ClockAlarm(hour: 6, minute: 0, label: "Train")
        await first.save(alarm)
        await first.save(SleepSchedule(isOn: true))

        // The same phone again keeps them on.
        let ringing = Ringing()
        let again = await open("phone-one", ringing)
        #expect(again.alarms.first?.isOn == true && ringing.scheduled[alarm.id] != nil)

        let other = Ringing()
        let restored = await open("phone-two", other)
        #expect(restored.alarms.first?.isOn == false)
        #expect(restored.alarms.first?.fromOtherDevice == true)
        #expect(restored.device.sleep.isOn == false && restored.device.sleep.fromOtherDevice == true)
        #expect(other.scheduled.isEmpty)
        // It stays on once turned on here, after a restart too.
        await restored.setOn(alarm.id, true)
        #expect(await open("phone-two", Ringing()).alarms.first?.isOn == true)
    }

    @Test @MainActor func changingAnOffAlarmsTimeLeavesItOff() async throws {
        let ringing = Ringing()
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let model = ClockModel(book: ClockBook(store: Stage2ClockStore(), rootKey: try .generate()), scheduler: ringing, now: { now })
        await model.load()
        let off = ClockAlarm(hour: 6, minute: 0, isOn: false)
        await model.save(off.retimed(to: now, in: model.calendar))
        #expect(model.alarms.first?.isOn == false)
        #expect(ringing.scheduled.isEmpty)
    }

    @Test @MainActor func alarmsThatCannotRingAreNeverShownAsSet() async throws {
        let ringing = Ringing()
        let model = ClockModel(book: ClockBook(store: Stage2ClockStore(), rootKey: try .generate()), scheduler: ringing)
        await model.load()
        await model.save(ClockAlarm(hour: 6, minute: 0))
        model.alarmsAllowed = { true }
        #expect(model.nextAlarm != nil && model.blockedNote == nil)
        model.alarmsAllowed = { false }
        #expect(model.nextAlarm == nil && model.blockedNote != nil)
        model.alarmsAllowed = { true }
        ringing.allowed = .denied
        await model.refreshAccess()
        #expect(model.nextAlarm == nil && model.blockedNote != nil)
    }

    @Test @MainActor func anotherPhonesOwnSoundSurvivesAChangeHere() async throws {
        let book = ClockBook(store: Stage2ClockStore(), rootKey: try .generate())
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let theirs = ClockSound.own(UUID())
        var alarm = ClockAlarm(hour: 6, minute: 0, sound: theirs, updatedAt: now)
        _ = try await book.saveSyncedAlarms(ClockAlarmsRecord(alarms: [alarm]))
        let model = ClockModel(book: book, scheduler: Ringing(), now: { now.addingTimeInterval(60) })
        await model.load()
        alarm = try #require(model.alarms.first)
        alarm.label = "Changed"
        await model.save(alarm)
        #expect(try await book.loadAlarmsRecord()?.alarms.first?.sound == theirs)
        #expect(try await book.loadAlarmsRecord()?.alarms.first?.label == "Changed")
    }
}

@Suite struct LinkedAlarmTests {
    private final class Removed: @unchecked Sendable { var ids: [UUID] = [] }

    @Test("Only the alarms still to ring that came from that task are found, and removal goes to the Clock")
    func madeFromATask() async throws {
        let book = ClockBook(store: MemoryBlobs(), rootKey: try ContentRootKey.generate())
        let source = TaskSource(module: .tasks, itemID: "task-1", title: "Train")
        let ahead = ClockAlarm(hour: 6, minute: 0, date: Date().addingTimeInterval(3600), source: source)
        let past = ClockAlarm(hour: 6, minute: 0, date: Date().addingTimeInterval(-3600), source: source)
        let other = ClockAlarm(hour: 7, minute: 0)
        try await book.save(ClockDevice(alarms: [ahead, past, other]))
        let removed = Removed()
        let module = ClockModule(book: book, removeAlarm: { removed.ids.append($0) }) { _ in throw CancellationError() }
        #expect(await module.alarms(madeFrom: .tasks, itemID: "task-1") == [ahead.id])
        #expect(await module.alarms(madeFrom: .tasks, itemID: "task-2").isEmpty)
        await module.removeAlarm(ahead.id)
        #expect(removed.ids == [ahead.id])
    }
}
