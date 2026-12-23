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

    @MainActor @Test func aClosedModelHoldsNothing() async throws {
        let vault = ReaderVault(store: MemoryBlobStore(), rootKey: try .generate())
        let note = try await vault.createNote(title: "Canyon route", body: "Meet at dawn")
        let model = ReaderModel(vault: vault, listen: ListenController(engine: FakeSpeechEngine()))
        await model.load()
        model.query = "dawn"
        await model.search()
        model.requestedItem = note.id
        #expect(model.items.count == 1 && !model.hits.isEmpty)
        await model.stopForKeyChange()
        #expect(model.items.isEmpty && model.trash.isEmpty && model.hits.isEmpty)
        #expect(model.query.isEmpty && model.requestedItem == nil && model.phase == .loading)
        await model.load()
        #expect(model.items.isEmpty)
    }

    /// A search or a journal that couldn't be read says so, and never looks like nothing is there.
    @MainActor @Test func aFailedReadNeverLooksEmpty() async throws {
        let store = FailingStore()
        let key = try ContentRootKey.generate()
        let vault = ReaderVault(store: store, rootKey: key)
        _ = try await vault.createNote(title: "Canyon route", body: "Meet at dawn")
        let today = try await vault.journalToday()
        _ = try await vault.saveJournal(today, body: "Bread rose overnight.", basedOn: today.updatedAt)
        let model = ReaderModel(vault: vault, listen: ListenController(engine: FakeSpeechEngine()))
        await model.load()
        #expect(model.journalLoaded == true && model.journalTodayWords == 3)

        model.query = "dawn"
        store.failsListing = true
        await model.search()
        #expect(model.searchFailed && model.hits.isEmpty && model.searched == "dawn")
        store.failsListing = false
        await model.search()
        #expect(!model.searchFailed && model.hits.count == 1)

        store.damage("\(today.id.uuidString.lowercased()).body")
        let reopened = ReaderModel(vault: ReaderVault(store: store, rootKey: key), listen: ListenController(engine: FakeSpeechEngine()))
        await reopened.loadJournal()
        #expect(reopened.journalLoaded == false)
    }

    /// The daily word goal and count belong to the account that wrote them.
    @Test func writingGoalsStayWithTheirAccount() throws {
        let mine = try #require(UserDefaults(suiteName: UUID().uuidString))
        let theirs = try #require(UserDefaults(suiteName: UUID().uuidString))
        var goals = WritingGoals(dailyTarget: 500, day: "", written: 0)
        goals.add(120)
        goals.save(to: mine)
        #expect(WritingGoals.load(from: mine).written == 120)
        #expect(WritingGoals.load(from: theirs).written == 0 && WritingGoals.load(from: theirs).dailyTarget == 0)
    }
}

/// A device's storage that can stop listing, or hold a damaged blob.
private final class FailingStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]
    private var refuses = false
    var failsListing: Bool {
        get { lock.withLock { refuses } }
        set { lock.withLock { refuses = newValue } }
    }

    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { blobs.removeValue(forKey: name) } }
    func names() throws -> [String] {
        try lock.withLock {
            if refuses { throw CocoaError(.fileReadUnknown) }
            return Array(blobs.keys)
        }
    }
    func damage(_ name: String) { lock.withLock { blobs[name] = Data(blobs[name]?.reversed() ?? []) } }
}
