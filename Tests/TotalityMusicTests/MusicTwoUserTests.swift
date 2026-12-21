import Foundation
import Testing
import TotalityCore
@testable import TotalityMusic

/// Music two-user device case (docs/two-user-test-plan.md §§1–2; server sync uses opaque sealed blobs).
/// §2 cases:
/// 1. Cross-key: B's `store(_:ifLocalHash:)` rejects A's sealed catalog with `CryptoError.authenticationFailed`.
/// 2. Forged ID swap: relabeling B's sealed catalog with A's ID fails with `CryptoError.authenticationFailed` without changing A's library.
/// 3. Same-phone switch: second key sees empty `playlists` and `tracks` on shared storage.
/// 4-5. Shared track cards / removal: playable track preview cards shared into chat wait for Layer C.
@Suite struct MusicAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let store = MusicMemoryStore()
        let a = MusicVault(store: store, rootKey: try .generate())
        let b = MusicVault(store: store, rootKey: try .generate())
        let playlist = MusicPlaylist(name: "Morning ride")
        _ = try await a.saveCatalog(MusicCatalog(playlists: [playlist]))
        #expect(try await b.loadCatalog().playlists.isEmpty)
        #expect(try await b.loadCatalog().tracks.isEmpty)
        #expect(try await a.loadCatalog().playlists == [playlist])
    }

    @Test func anotherPersonCantReadOrSwapCatalog() async throws {
        let a = MusicVault(store: MusicMemoryStore(), rootKey: try .generate())
        let b = MusicVault(store: MusicMemoryStore(), rootKey: try .generate())

        var catalogA = MusicCatalog()
        catalogA.tracks.append(MusicTrack(title: "Marigold Song", artist: "Artist A", source: .youTubeMusic, sourceID: "a-1"))
        _ = try await a.saveCatalog(catalogA)
        let idA = try #require(try await a.sealedObjectIDs().first)
        let sealedA = try #require(try await a.sealedObject(idA))

        await #expect(throws: CryptoError.authenticationFailed) { try await b.store(sealedA, ifLocalHash: nil) }
        #expect(try await b.loadCatalog().tracks.isEmpty)

        var catalogB = MusicCatalog()
        catalogB.tracks.append(MusicTrack(title: "Juniper Song", artist: "Artist B", source: .youTubeMusic, sourceID: "b-1"))
        _ = try await b.saveCatalog(catalogB)
        let idB = try #require(try await b.sealedObjectIDs().first)
        let sealedB = try #require(try await b.sealedObject(idB))
        let swapped = SealedObject(id: idA, kind: sealedA.kind, meta: sealedB.meta, body: sealedB.body)
        await #expect(throws: CryptoError.authenticationFailed) { try await a.store(swapped, ifLocalHash: sealedA.hash) }
        #expect(try await a.loadCatalog().tracks.map(\.title) == ["Marigold Song"])
    }
}
