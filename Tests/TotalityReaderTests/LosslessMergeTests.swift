import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

/// Two devices changing the same thing: whatever the merge settles, both versions can still be found.
@Suite("Reader: nothing dropped when two devices change one thing")
struct LosslessMergeTests {
    let key: ContentRootKey
    let here: ReaderVault
    let there: ReaderVault

    init() throws {
        key = try ContentRootKey.generate()
        here = ReaderVault(store: MemoryBlobStore(), rootKey: key)
        there = ReaderVault(store: MemoryBlobStore(), rootKey: key)
    }

    private func copy(_ id: UUID) async throws {
        try await there.store(try #require(try await here.sealedObject(id)), ifLocalHash: nil)
    }

    /// Both devices' notes put together on this one, as sync does it.
    private func settle(_ id: UUID) async throws -> ConflictResolution {
        let mine = try #require(try await here.sealedObject(id)), theirs = try #require(try await there.sealedObject(id))
        let result = try await here.resolveConflict(local: mine, remote: theirs)
        switch result {
        case .keepMerged(let merged): try await here.store(merged, ifLocalHash: mine.hash)
        case .keepRemote: try await here.store(theirs, ifLocalHash: mine.hash)
        default: break
        }
        return result
    }

    @Test("Merged notes keep both versions whole, names included, and a replay adds nothing")
    func bothSidesInHistory() async throws {
        let note = try await here.createNote(title: "Trip")
        _ = try await here.saveNote(note.id, title: "Trip", body: "One", mime: MarkdownText.mime)
        try await copy(note.id)
        _ = try await here.saveNote(note.id, title: "Moab", body: "One\nTent\nTent", mime: MarkdownText.mime)
        _ = try await there.saveNote(note.id, title: "Zion", body: "One\nTent\nStove", mime: MarkdownText.mime)
        let mine = try #require(try await here.sealedObject(note.id)), theirs = try #require(try await there.sealedObject(note.id))
        // The first try was cut off before it was stored, so it runs again.
        _ = try await here.resolveConflict(local: mine, remote: theirs)
        guard case .keepMerged = try await settle(note.id) else { Issue.record("Notes should merge"); return }
        let kept = try await here.versions(of: note.id)
        #expect(Set(kept.map(\.title)) == ["Moab", "Zion"])
        #expect(kept.count == 2)
        var texts: Set<String> = []
        for version in kept { texts.insert(try await here.versionText(version.id, of: note.id)) }
        #expect(texts == ["One\nTent\nTent", "One\nTent\nStove"])
    }

    @Test("A note renamed elsewhere while open keeps the other name and words in its history")
    func openNote() async throws {
        let note = try await here.createNote(title: "List")
        let opened = try await here.saveNote(note.id, title: "List", body: "Map", mime: MarkdownText.mime)
        try await Task.sleep(for: .milliseconds(5))
        _ = try await here.saveNote(note.id, title: "Packing", body: "Map\nRope", mime: MarkdownText.mime)
        let saved = try await here.saveNote(note.id, title: "List", body: "Map\nLamp", basedOn: opened.updatedAt, baseBody: "Map")
        guard case .merged(_, let text) = saved else { Issue.record("Should merge"); return }
        #expect(text.contains("Rope") && text.contains("Lamp"))
        #expect(try await here.versions(of: note.id).contains { $0.title == "Packing" })
    }

    @Test("A name given to a note with no words survives the merge")
    func emptyNoteNames() async throws {
        let note = try await here.createNote(title: "Trip")
        try await copy(note.id)
        _ = try await here.saveNote(note.id, title: "Moab", body: "", mime: MarkdownText.mime)
        _ = try await there.saveNote(note.id, title: "Zion", body: "", mime: MarkdownText.mime)
        _ = try await settle(note.id)
        let names = try await here.versions(of: note.id).map(\.title) + here.list().items.map(\.title)
        #expect(names.contains("Moab") && names.contains("Zion"))
    }

    @Test("A file changed on both keeps both, places too, and choosing either keeps the other in Trash")
    func binaries() async throws {
        let file = try await here.importFile(Data("%PDF-one".utf8), filename: "Guide.pdf")
        try await copy(file.id)
        try await here.setListenPosition(3, of: file.id)
        // The same file, changed on the other device: other bytes, a later time and its own place.
        var theirs = try await there.item(file.id)
        theirs.updatedAt = Date().addingTimeInterval(60)
        theirs.listenPosition = 7
        theirs.byteCount = 8
        let remote = SealedObject(
            id: file.id, kind: try #require(try await here.sealedObject(file.id)).kind,
            meta: try ContentCipher.seal(JSONEncoder().encode(theirs), key: key.objectKey(for: file.id, purpose: .metadata), objectID: file.id),
            body: try ContentCipher.seal(Data("%PDF-two".utf8), key: key.objectKey(for: file.id, purpose: .content), objectID: file.id)
        )
        let mine = try #require(try await here.sealedObject(file.id))
        for _ in 0..<2 { _ = try await here.resolveConflict(local: mine, remote: remote) }
        try await here.store(remote, ifLocalHash: mine.hash)
        let copies = try await here.list().items.filter { $0.conflict != nil }
        #expect(copies.count == 1)
        let copy = try #require(copies.first)
        #expect(try await here.body(of: copy.id) == Data("%PDF-one".utf8))
        #expect(copy.listenPosition == 3)
        #expect(try await here.item(file.id).listenPosition == 7)

        try await here.useConflictCopy(copy.id)
        #expect(try await here.body(of: file.id) == Data("%PDF-one".utf8))
        #expect(try await here.item(file.id).listenPosition == 3)
        let replaced = try #require(try await here.trashed().first { $0.item.title.contains("replaced version") })
        try await here.restore(replaced.id)
        #expect(try await here.body(of: replaced.id) == Data("%PDF-two".utf8))
        #expect(try await here.item(replaced.id).listenPosition == 7)
    }
}
