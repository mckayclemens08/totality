import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@Suite @MainActor struct OutboxConflictTests {
    /// Two devices edit a plain-text note; this one's edit is older, so its words become the conflict copy.
    private func conflicted() async throws -> (ReaderModel, ReaderItem) {
        let key = try ContentRootKey.generate()
        let here = ReaderVault(store: MemoryBlobStore(), rootKey: key)
        let there = ReaderVault(store: MemoryBlobStore(), rootKey: key)
        let note = try await here.createNote(title: "Packing list")
        _ = try await here.saveNote(note.id, title: "Packing list", body: "Map, gloves", mime: "text/plain")
        try await there.store(try #require(try await here.sealedObject(note.id)), ifLocalHash: nil)
        _ = try await here.saveNote(note.id, title: "Packing list", body: "Map, gloves, traction cleats", mime: "text/plain")
        try await Task.sleep(for: .milliseconds(20))
        _ = try await there.saveNote(note.id, title: "Packing list", body: "Map, gloves, headlamp", mime: "text/plain")
        let mine = try #require(try await here.sealedObject(note.id))
        let theirs = try #require(try await there.sealedObject(note.id))
        _ = try await here.resolveConflict(local: mine, remote: theirs)
        try await here.store(theirs, ifLocalHash: mine.hash)
        let model = ReaderModel(vault: here, listen: ListenController(engine: FakeSpeechEngine()))
        await model.load()
        let copy = try #require(model.conflictCopies.first)
        return (model, copy)
    }

    @Test("A conflict copy is marked with its original and which side it holds, and listed for review")
    func listed() async throws {
        let (model, copy) = try await conflicted()
        let conflict = try #require(copy.conflict)
        #expect(conflict.copyIsOfflineEdit)
        #expect(model.items.contains { $0.id == conflict.original })
        #expect(model.outboxItems.map(\.title) == ["Packing list"])
        #expect(model.outboxItems.first?.state == .needsReview)
        #expect(model.reviewOutbox(copy.id.uuidString))
        #expect(model.requestedConflict == copy.id)
        #expect(!model.reviewOutbox(UUID().uuidString))
    }

    @Test("Using the offline version moves it into the original; the replaced version and the copy go to Trash")
    func keepCopy() async throws {
        let (model, copy) = try await conflicted()
        let original = try #require(copy.conflict?.original)
        #expect(copy.conflict?.offlineLabel == "Edited offline on this iPhone")
        #expect(await model.resolve(copy, choosing: .keepCopy))
        #expect(try await model.loadNote(original) == "Map, gloves, traction cleats")
        #expect(model.items.first { $0.id == original }?.title == "Packing list")
        #expect(!model.items.contains { $0.id == copy.id })
        #expect(model.outboxItems.isEmpty)
        let trash = try await model.vault.trashed().map(\.item)
        #expect(trash.contains { $0.title == "Packing list (replaced version)" })
        #expect(trash.contains { $0.id == copy.id })
    }

    @Test("Keep both leaves two docs and nothing to review; keeping the original trashes the copy")
    func keepBothOrOriginal() async throws {
        let (model, copy) = try await conflicted()
        #expect(await model.resolve(copy, choosing: .keepBoth))
        #expect(model.items.contains { $0.id == copy.id && $0.conflict == nil })
        #expect(model.outboxItems.isEmpty)

        let (other, otherCopy) = try await conflicted()
        let original = try #require(otherCopy.conflict?.original)
        #expect(await other.resolve(otherCopy, choosing: .keepOriginal))
        #expect(try await other.loadNote(original) == "Map, gloves, headlamp")
        #expect(!other.items.contains { $0.id == otherCopy.id })
    }
}
