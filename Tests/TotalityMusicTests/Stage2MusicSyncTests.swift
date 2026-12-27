import Foundation
import Testing
import TotalityCore
@testable import TotalityMusic

private actor Stage2MusicRemote: SyncRemote {
    private var rows: [UUID: (SealedObject, String)] = [:]
    private var deleted: Set<UUID> = []

    func forCurrentAccount() async throws -> any SyncRemote { self }

    func list() async throws -> [RemoteRecord] {
        rows.map { RemoteRecord(id: $0.key, kind: $0.value.0.kind, hash: $0.value.1, byteCount: $0.value.0.meta.count + $0.value.0.bodyCount) }
            + deleted.filter { rows[$0] == nil }.map { RemoteRecord(id: $0, kind: .audio, hash: nil, byteCount: 0) }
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

private final class Stage2MusicStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { lock.withLock { blobs[name] = nil } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
}

private final class Stage2MusicState: SyncStateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var map: [UUID: String] = [:]
    func load() throws -> [UUID: String] { lock.withLock { map } }
    func save(_ state: [UUID: String]) throws { lock.withLock { map = state } }
}

@Suite("Stage 2 Music audio sync")
struct Stage2MusicSyncTests {
    @Test func optedInUploadedTrackSyncsSealedAudioToSecondDevice() async throws {
        let key = try ContentRootKey.generate()
        let otherKey = try ContentRootKey.generate()
        let remote = Stage2MusicRemote()

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("stage2-audio-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let sampleBytes = Data((0..<4096).map { UInt8($0 % 251) })
        try sampleBytes.write(to: tmp)

        let storeA = Stage2MusicStore()
        let vaultA = MusicVault(store: storeA, rootKey: key)
        let meta = ImportedAudioInfo(title: "Demo Tape", artist: "McKay", album: "Sketches", duration: 12, formatLabel: "M4A", artworkJPEG: nil)
        var track = try await vaultA.importAudioFile(from: tmp, metadata: meta)
        let blobID = try #require(UUID(uuidString: track.sourceID))

        let engineA = SyncEngine(areas: [vaultA], remote: remote, state: Stage2MusicState())
        // Default: audio is NOT uploaded until opted in.
        let report1 = try await engineA.sync()
        #expect(report1.uploaded == 1) // catalog only
        #expect(try await remote.fetch(blobID, reusing: nil) == nil)

        // Opt in for this track.
        track.syncAudio = true
        track.updatedAt = Date().addingTimeInterval(1)
        var catalogA = try await vaultA.loadCatalog()
        catalogA.tracks = [track]
        _ = try await vaultA.saveCatalog(catalogA)

        let report2 = try await engineA.sync()
        #expect(report2.uploaded == 2) // updated catalog + audio blob

        // Second device with same key receives catalog + audio blob and can decrypt the audio.
        let storeB = Stage2MusicStore()
        let vaultB = MusicVault(store: storeB, rootKey: key)
        let engineB = SyncEngine(areas: [vaultB], remote: remote, state: Stage2MusicState())
        let reportB = try await engineB.sync()
        #expect(reportB.downloaded == 2)
        let catalogB = try await vaultB.loadCatalog()
        let syncedTrack = try #require(catalogB.tracks.first)
        #expect(await vaultB.hasAudioFile(for: syncedTrack))
        let playable = try await vaultB.preparePlayableFile(for: syncedTrack)
        defer { try? FileManager.default.removeItem(at: playable) }
        #expect(try Data(contentsOf: playable) == sampleBytes)

        // Wrong key cannot open either catalog or audio blob.
        let vaultOther = MusicVault(store: Stage2MusicStore(), rootKey: otherKey)
        let engineOther = SyncEngine(areas: [vaultOther], remote: remote, state: Stage2MusicState())
        let reportOther = try await engineOther.sync()
        #expect(reportOther.rejected == 2)

        // Consecutive sync on Device A converges with zero re-uploads (persisted audio metadata).
        let convergeA = try await engineA.sync()
        #expect(convergeA.uploaded == 0)
        #expect(convergeA.downloaded == 0)

        // Opting out removes audio from the server while keeping the local playable file intact.
        var optOutCatalog = try await vaultA.loadCatalog()
        optOutCatalog.tracks[0].syncAudio = false
        optOutCatalog.tracks[0].updatedAt = Date().addingTimeInterval(2)
        optOutCatalog.removedAudioDates[blobID] = Date().addingTimeInterval(2)
        _ = try await vaultA.saveCatalog(optOutCatalog)

        let optOutReport = try await engineA.sync()
        #expect(optOutReport.removedThere == 1)
        #expect(try await remote.fetch(blobID, reusing: nil) == nil)
        #expect(await vaultA.hasAudioFile(for: optOutCatalog.tracks[0]))

        // Second phone sees syncAudio == false after syncing.
        _ = try await engineB.sync()
        let catalogBAfter = try await vaultB.loadCatalog()
        #expect(catalogBAfter.tracks.first?.syncAudio == false)
    }

    @Test func individualOptOutOverridesSyncAllUploads() async throws {
        let key = try ContentRootKey.generate()
        let remote = Stage2MusicRemote()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("stage2-optout-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data((0..<2048).map { UInt8($0 % 251) }).write(to: tmp)

        let vault = MusicVault(store: Stage2MusicStore(), rootKey: key)
        var t1 = try await vault.importAudioFile(from: tmp, metadata: .init(title: "Keep", artist: "", album: "", duration: 5, formatLabel: "M4A", artworkJPEG: nil))
        var t2 = try await vault.importAudioFile(from: tmp, metadata: .init(title: "Skip", artist: "", album: "", duration: 5, formatLabel: "M4A", artworkJPEG: nil))
        let blob1 = try #require(UUID(uuidString: t1.sourceID))
        let blob2 = try #require(UUID(uuidString: t2.sourceID))
        let now = Date()

        // Global syncAllUploads is ON, both tracks synced initially.
        t1.syncAudio = true; t1.updatedAt = now
        t2.syncAudio = true; t2.updatedAt = now
        var cat = try await vault.loadCatalog()
        cat.syncAllUploads = true
        cat.syncAllUpdatedAt = now
        cat.tracks = [t1, t2]
        _ = try await vault.saveCatalog(cat)

        let engine = SyncEngine(areas: [vault], remote: remote, state: Stage2MusicState())
        #expect(try await engine.sync().uploaded == 3) // catalog + 2 tracks

        // Opt out t2 individually while leaving syncAllUploads = true.
        let t2Index = try #require(cat.tracks.firstIndex { $0.id == t2.id })
        cat.tracks[t2Index].syncAudio = false
        cat.tracks[t2Index].updatedAt = now.addingTimeInterval(2)
        cat.removedAudioDates[blob2] = now.addingTimeInterval(2)
        _ = try await vault.saveCatalog(cat)

        let report = try await engine.sync()
        #expect(report.removedThere == 1)
        #expect(try await remote.fetch(blob1, reusing: nil) != nil)
        #expect(try await remote.fetch(blob2, reusing: nil) == nil)
        #expect(await vault.hasAudioFile(for: t2))
    }
}
