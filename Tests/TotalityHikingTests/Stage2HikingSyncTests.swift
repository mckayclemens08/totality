import TotalityUI
import Foundation
import Testing
import TotalityCore
@testable import TotalityHiking

private actor Stage2MemoryRemote: SyncRemote {
    private var rows: [UUID: (SealedObject, String)] = [:]
    private var deleted: Set<UUID> = []

    func forCurrentAccount() async throws -> any SyncRemote { self }

    func list() async throws -> [RemoteRecord] {
        rows.map { RemoteRecord(id: $0.key, kind: $0.value.0.kind, hash: $0.value.1, byteCount: $0.value.0.meta.count) }
            + deleted.filter { rows[$0] == nil }.map { RemoteRecord(id: $0, kind: .hike, hash: nil, byteCount: 0) }
    }

    func fetch(_ id: UUID, reusing local: SealedObject?) async throws -> SealedObject? { rows[id]?.0 }

    func upload(_ object: SealedObject, expected: String?, replacingDeleted: Bool) async throws {
        if let expected, rows[object.id]?.1 != expected { throw SyncError.changedOnServer }
        rows[object.id] = (object, object.hash)
        deleted.remove(object.id)
    }

    func delete(_ id: UUID, expected: String) async throws {
        guard rows[id]?.1 == expected else { throw SyncError.changedOnServer }
        rows[id] = nil
        deleted.insert(id)
    }
}

private final class Stage2MemoryStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { lock.withLock { blobs[name] = nil } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
}

private final class Stage2MemoryState: SyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [UUID: String] = [:]
    func load() throws -> [UUID: String] { lock.withLock { map } }
    func save(_ state: [UUID: String]) throws { lock.withLock { map = state } }
}

private final class FakeHikeLocation: HikeLocating, @unchecked Sendable {
    var access: HikeLocationAccess = .allowed
    var onFix: (@MainActor (GeoPoint, Double, Date) -> Void)?
    func currentLocation() async -> GeoPoint? { GeoPoint(latitude: 40.7, longitude: -111.8) }
    func start(_ handler: @escaping @MainActor (GeoPoint, Double, Date) -> Void) { onFix = handler }
    func stop() { onFix = nil }
}

private final class TestClockBox: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_760_000_000)
}

@Suite("Stage 2 Hiking persistence & sync")
struct Stage2HikingSyncTests {
    @Test @MainActor func crashMidWalkRecoversHikeFromSealedDraft() async throws {
        let store = Stage2MemoryStore()
        let key = try ContentRootKey.generate()
        let log1 = HikeLog(store: store, rootKey: key)
        let loc1 = FakeHikeLocation()
        let clock = TestClockBox()
        let model1 = HikingModel(log: log1, location: loc1, now: { clock.now })
        await model1.load()

        model1.startRecording()
        // Feed 6 points spaced ~20 m apart to trigger sealed draft persistence (threshold is 5).
        for step in 0..<6 {
            clock.now = clock.now.addingTimeInterval(10)
            let p = GeoPoint(latitude: 40.7000 + Double(step) * 0.0002, longitude: -111.8000, elevation: 1500 + Double(step) * 2)
            model1.take(p, accuracy: 5, at: clock.now)
        }
        await model1.flushDraftSave()

        // Simulate a fresh launch after force-quit / dead battery (same sealed store & key).
        let log2 = HikeLog(store: store, rootKey: key)
        let model2 = HikingModel(log: log2, location: FakeHikeLocation(), now: { clock.now })
        await model2.load()

        let recovered = try #require(model2.recoverableRecording)
        #expect(recovered.kept.flatMap { $0 }.count >= 5)
        #expect(recovered.movingSeconds >= 40)

        // Starting another hike must be blocked until the recovered hike is resolved.
        model2.startRecording()
        #expect(model2.recording == nil)
        #expect(model2.recoverableRecording == recovered)

        let saved = try #require(await model2.finishRecoveredRecording())
        #expect(model2.recoverableRecording == nil)
        #expect(model2.hikes.contains { $0.id == saved.id })
        #expect(await log2.loadDraft() == nil)
    }

    @Test @MainActor func aDeletedCollectionComesBackWholeWithUndo() async throws {
        let log = HikeLog(store: Stage2MemoryStore(), rootKey: try .generate())
        let model = HikingModel(log: log, location: FakeHikeLocation())
        model.use(HeldDeletions("test.hiking.\(UUID())", wait: .seconds(60)))
        await model.load()
        _ = await model.createGroup(named: "Uintas")
        let group = try #require(model.groups.first)
        model.deleteGroupWithUndo(group)
        #expect(model.groups.isEmpty)
        #expect(await log.groups().map(\.id) == [group.id])
        model.held.undo()
        #expect(model.groups.map(\.id) == [group.id])
        model.deleteGroupWithUndo(group)
        await model.held.finish()
        #expect(await log.groups().isEmpty)
    }

    @Test @MainActor func failedFinishExposesRecoverableDraftAndBlocksNewRecording() async throws {
        let store = Stage2MemoryStore()
        let key = try ContentRootKey.generate()
        let log = HikeLog(store: store, rootKey: key)
        let loc = FakeHikeLocation()
        let clock = TestClockBox()
        let model = HikingModel(log: log, location: loc, now: { clock.now })
        await model.load()

        model.startRecording()
        for step in 0..<4 {
            clock.now = clock.now.addingTimeInterval(15)
            model.take(GeoPoint(latitude: 40.7000 + Double(step) * 0.0002, longitude: -111.8000), accuracy: 5, at: clock.now)
        }
        // Close the log so `log.save(hike)` throws during finish().
        await log.close()
        let result = await model.finish()
        #expect(result == nil)
        #expect(model.recoverableRecording != nil)
        // Starting another hike must stay blocked while the failed walk awaits recovery.
        model.startRecording()
        #expect(model.recording == nil)
    }

    @Test func hikesTrailsGroupsAndTemplatesSyncSealedAndExcludeLocalFiles() async throws {
        let key = try ContentRootKey.generate()
        let otherKey = try ContentRootKey.generate()
        let remote = Stage2MemoryRemote()

        let storeA = Stage2MemoryStore()
        let logA = HikeLog(store: storeA, rootKey: key)
        let now = Date(timeIntervalSince1970: 1_760_000_500)
        let hike = Hike(
            title: "Ensign Peak",
            startedAt: now.addingTimeInterval(-3600),
            endedAt: now,
            seconds: 3000,
            segments: [[
                GeoPoint(latitude: 40.79, longitude: -111.89, elevation: 1400),
                GeoPoint(latitude: 40.795, longitude: -111.892, elevation: 1650),
            ]],
            updatedAt: now
        )
        let trail = Trail(
            id: "way/12345", name: "Bonneville Shoreline",
            lines: [[GeoPoint(latitude: 40.78, longitude: -111.88), GeoPoint(latitude: 40.79, longitude: -111.87)]],
            savedAt: now
        )
        let group = HikeGroup(name: "Weekend")
        let template = TripTemplate(name: "Sunrise loop", trailID: trail.id, packing: ["Water", "Light"], updatedAt: now)
        let draft = RecordingDraft(startedAt: now, updatedAt: now, segments: [[GeoPoint(latitude: 40.7, longitude: -111.8)]], movingSeconds: 120)

        try await logA.save(hike)
        try await logA.save(trail)
        try await logA.saveGroups([group], now: now)
        try await logA.save(template)
        try await logA.keep(NearbyTrails(around: GeoPoint(latitude: 40.7, longitude: -111.8), fetchedAt: now, trails: [trail]))
        try await logA.saveDraft(draft)

        let engineA = SyncEngine(areas: [logA], remote: remote, state: Stage2MemoryState())
        let reportA = try await engineA.sync()
        #expect(reportA.uploaded == 4)
        #expect(reportA.failed == 0)

        // Device B with the same key receives all 4 synced records, and NOT the cache or draft.
        let storeB = Stage2MemoryStore()
        let logB = HikeLog(store: storeB, rootKey: key)
        let engineB = SyncEngine(areas: [logB], remote: remote, state: Stage2MemoryState())
        let reportB = try await engineB.sync()
        #expect(reportB.downloaded == 4)
        #expect(await logB.hikes().first?.title == "Ensign Peak")
        #expect(await logB.savedTrails().first?.name == "Bonneville Shoreline")
        #expect(await logB.groups().first?.name == "Weekend")
        #expect(await logB.templates().first?.name == "Sunrise loop")
        #expect(await logB.nearby() == nil)
        #expect(await logB.loadDraft() == nil)

        // User 2 with a different root key cannot open User 1's sealed records.
        let logOther = HikeLog(store: Stage2MemoryStore(), rootKey: otherKey)
        let engineOther = SyncEngine(areas: [logOther], remote: remote, state: Stage2MemoryState())
        let reportOther = try await engineOther.sync()
        #expect(reportOther.rejected == 4)
        #expect(await logOther.hikes().isEmpty)

        // Deleting a hike on A removes it on B after sync.
        try await logA.delete(hike: hike.id)
        _ = try await engineA.sync()
        let reportB2 = try await engineB.sync()
        #expect(reportB2.removedHere == 1)
        #expect(await logB.hikes().isEmpty)
    }
}
