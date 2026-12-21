import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

/// Reader two-user device case (docs/two-user-test-plan.md §§1–2; complements `ReaderVaultTests`, `SharedDocTests`, and `backend-tests/reader.test.js`).
/// §2 cases:
/// 1. Cross-key: B's vault fails with `CryptoError.authenticationFailed` on A's notes and `store` rejects foreign ciphertext.
/// 2. Forged ID swap: relabeling B's sealed note with A's ID fails with `CryptoError.authenticationFailed` without changing A's markdown.
/// 3. Same-phone switch: second key sees empty `list()` and `nil` reading places on shared storage.
/// 4-5. Shared doc Viewer/Editor, third-party placeholder, and removal: covered by `SharedDocTwoUserTests` (`SharedDocTests.swift:64`) & `SharedDocCopyTwoUserTests` (`SharedDocCopyTests.swift:62`).
@Suite struct ReaderAccountSwitchTwoUserTests {
    @Test func importedFigureTypes() {
        #expect(ReadableText.mime(forFilename: "Canyon.PNG") == "image/png")
        #expect(ReadableText.mime(forFilename: "Rim.jpg") == "image/jpeg")
        #expect(ReadableText.mime(forFilename: "Trail.jpeg") == "image/jpeg")
        #expect(ReadableText.mime(forFilename: "Canyon.png.txt") != "image/png")
    }

    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let store = MemoryBlobStore()
        let keyA = try ContentRootKey.generate()
        let a = ReaderVault(store: store, rootKey: keyA)
        let item = try await a.createNote(title: "Canyon route", body: "Meet at dawn")
        let placesA = ReadingPlaceBook(store: store, rootKey: keyA)
        try await placesA.remember(.pdf(page: 12), listen: nil, for: item.id)
        try await placesA.publish()

        let keyB = try ContentRootKey.generate()
        let b = ReaderVault(store: store, rootKey: keyB)
        await #expect(throws: CryptoError.authenticationFailed) { try await b.item(item.id) }
        #expect(try await b.list().items.isEmpty)
        let placesB = ReadingPlaceBook(store: store, rootKey: keyB)
        #expect(await placesB.place(of: item.id) == nil)
        #expect(try await a.item(item.id).id == item.id)
    }

    @Test func anotherPersonCantReadOrSwapNotes() async throws {
        let a = ReaderVault(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        let b = ReaderVault(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())

        let noteA = try await a.createNote(title: "Marigold notes", body: "Private body A")
        let sealedA = try #require(try await a.sealedObject(noteA.id))

        await #expect(throws: CryptoError.authenticationFailed) { try await b.store(sealedA, ifLocalHash: nil) }
        #expect(try await b.list().items.isEmpty)

        let noteB = try await b.createNote(title: "Juniper notes", body: "Private body B")
        let sealedB = try #require(try await b.sealedObject(noteB.id))
        let swapped = SealedObject(id: noteA.id, kind: sealedA.kind, meta: sealedB.meta, body: sealedB.body)
        await #expect(throws: CryptoError.authenticationFailed) { try await a.store(swapped, ifLocalHash: sealedA.hash) }
        #expect(try await a.markdown(of: noteA.id).text == "Private body A")
    }
}
