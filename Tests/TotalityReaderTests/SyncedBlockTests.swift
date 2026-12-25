import Foundation
import Testing
@testable import TotalityCore
@testable import TotalityReader

@Suite struct SyncedBlockTests {
    let host = ReaderGroupDocHost()

    func replay(_ payloads: [String], docID: UUID, editor: String = "ana", level: Int = 50) -> GroupDocReplay {
        let events = payloads.enumerated().map { SharedRoomEvent.post(id: "e\($0.offset)", sender: $0.offset == 0 ? "mckay" : editor, date: .now, body: $0.element) }
        return GroupDocReplay.replay(SharedRoomHistory.reading(
            timeline: [.roles(["mckay": 100, editor: level])] + events, creators: ["mckay"],
            members: [SharedRoomMember(username: "mckay", level: 100), SharedRoomMember(username: editor, level: level)],
            reachedStart: true
        ), expectedDocID: docID, owner: "mckay")
    }

    @Test func referencesParseOnlyRoomIDs() {
        let text = SyncedBlockText.reference(room: "!abc:usetotality.com")
        #expect(SyncedBlockText.referencedRoom(text) == "!abc:usetotality.com")
        #expect(SyncedBlockText.referencedRoom("```totality-synced\nnot a room\n```") == nil)
        #expect(SyncedBlockText.referencedRoom("```totality-synced\n!a:b\n```\n```x\n```") == nil)
        #expect(SyncedBlockText.referencedRoom("Plain text") == nil)
        #expect(SyncedBlockText.referencedRooms(inBlocks: [text, "x", text]) == ["!abc:usetotality.com"])
    }

    @Test func aSourceReadsAsABlockAndEditsAndDeletesTravelAsBlockPosts() throws {
        let made = try host.initialPayloads(syncedBlock: " Release window ", text: "The collection opens Friday.")
        var payloads = made.payloads
        let first = replay(payloads, docID: made.docID)
        #expect(host.syncedBlock(room: "!s:x", replay: first) == SyncedBlockContent(name: "Release window", text: "The collection opens Friday.", deleted: false))

        payloads += try host.syncedBlockEdit(room: "!s:x", replay: first, text: "The collection opens Saturday.", deleted: false)
        let edited = replay(payloads, docID: made.docID)
        #expect(host.syncedBlock(room: "!s:x", replay: edited)?.text == "The collection opens Saturday.")
        #expect(try host.syncedBlockEdit(room: "!s:x", replay: edited, text: "The collection opens Saturday.", deleted: false).isEmpty)

        payloads += try host.syncedBlockEdit(room: "!s:x", replay: edited, text: nil, deleted: true)
        let gone = replay(payloads, docID: made.docID)
        #expect(host.syncedBlock(room: "!s:x", replay: gone) == SyncedBlockContent(name: "Release window", text: "", deleted: true))
    }

    /// Someone new can't read a doc's first posts until they get a copy. What's said in between isn't lost.
    @Test func aCommentMadeBeforeACopyArrivesIsShownWithIt() async throws {
        let made = try await host.initialPayloads(title: "Launch notes", from: nil)
        let whole = replay(made.payloads, docID: made.docID)
        let copy = try host.snapshotPayloads(room: "!s:x", replay: whole)
        func read(_ bodies: [String]) -> GroupDocReplay {
            let events = bodies.enumerated().map { SharedRoomEvent.post(id: "p\($0.offset)", sender: $0.offset == 0 ? "ana" : "mckay", date: .now, body: $0.element) }
            return GroupDocReplay.replay(SharedRoomHistory.reading(
                timeline: [.roles(["mckay": 100, "ana": 50]), .unreadable(id: "u", sender: "mckay", date: .now)] + events, creators: ["mckay"],
                members: [SharedRoomMember(username: "mckay", level: 100), SharedRoomMember(username: "ana", level: 50)], reachedStart: true
            ), expectedDocID: made.docID, owner: "mckay")
        }
        let comment = #"{"kind":"comment","text":"Fuel is missing","v":1}"#
        #expect(read([comment]).comments.isEmpty)
        #expect(read([comment] + copy).comments.map(\.text) == ["Fuel is missing"])
        #expect(read([comment] + copy).comments.map(\.author) == ["ana"])
        // Nothing shows if the doc turns out to have been closed.
        #expect(read([comment, #"{"kind":"close","v":1}"#]).comments.isEmpty)
    }

    /// A file keeps its folder when the doc is copied for someone new or a new owner.
    @Test func aFilesFolderComesWithIt() async throws {
        let file = GroupDocAttachment(
            id: UUID(), filename: "Highline.pdf", byteCount: 9, location: "mxc://totality/1", keyData: Data(count: 32), chunked: true,
            folder: ["Uintas trip", "Maps"]
        )
        let made = try await host.initialPayloads(for: file)
        let first = replay(made.payloads, docID: made.docID)
        #expect(host.preview(room: "!s:x", replay: first).folder == ["Uintas trip", "Maps"])
        let copied = replay(try host.snapshotPayloads(room: "!s:x", replay: first), docID: made.docID)
        #expect(host.preview(room: "!s:x", replay: copied).folder == ["Uintas trip", "Maps"])
        let handed = replay(try host.handoverPayloads(room: "!s:x", replay: first), docID: made.docID)
        #expect(host.preview(room: "!s:x", replay: handed).folder == ["Uintas trip", "Maps"])
        let note = try await host.initialPayloads(title: "Launch notes", from: nil)
        #expect(host.preview(room: "!s:x", replay: replay(note.payloads, docID: note.docID)).folder.isEmpty)
    }

    @Test func ordinaryDocsAreNotSourcesAndListTheirReferences() async throws {
        let made = try await host.initialPayloads(title: "Launch notes", from: nil)
        let docID = made.docID
        let ref = try SharedDocPost(kind: .blocks, docID: docID,
                                    blocks: [SharedBlock(order: 5, text: SyncedBlockText.reference(room: "!s:x"))]).encoded()
        let state = replay(made.payloads + [ref], docID: docID)
        #expect(host.syncedBlock(room: "!d:x", replay: state) == nil)
        #expect(host.referencedSyncedBlocks(room: "!d:x", replay: state) == ["!s:x"])
        #expect(throws: (any Error).self) { try host.syncedBlockEdit(room: "!d:x", replay: state, text: "x", deleted: false) }
    }

    @Test func aViewerCantChangeASource() throws {
        let made = try host.initialPayloads(syncedBlock: "Release window", text: "Opens Friday.")
        let base = replay(made.payloads, docID: made.docID, level: 25)
        let edit = try host.syncedBlockEdit(room: "!s:x", replay: base, text: "Opens never.", deleted: false)
        // The room drops a commenter's edit, so the block keeps its text.
        #expect(host.syncedBlock(room: "!s:x", replay: replay(made.payloads + edit, docID: made.docID, level: 25))?.text == "Opens Friday.")
    }

    @Test func anEditorCantTurnADocIntoASourceAndReferencesStayOutOfPreviewsAndExports() async throws {
        let made = try await host.initialPayloads(title: "Launch notes", from: nil)
        let docID = made.docID
        let forged = try SharedDocPost(kind: .blocks, docID: docID, blocks: [
            SharedBlock(order: -1, text: SyncedBlockText.sourceMarker()),
            SharedBlock(order: 3, text: SyncedBlockText.reference(room: "!s:x")),
            SharedBlock(order: 4, text: "The first run includes two prints."),
        ]).encoded()
        let state = replay(made.payloads + [forged], docID: docID)
        #expect(host.syncedBlock(room: "!d:x", replay: state) == nil)
        #expect(throws: (any Error).self) { try host.syncedBlockEdit(room: "!d:x", replay: state, text: "x", deleted: true) }
        let export = try #require(host.export(room: "!d:x", replay: state))
        #expect(!export.text.contains("totality-synced") && !export.text.contains("!s:x"))
        #expect(export.text.contains("The first run includes two prints."))
        #expect(host.preview(room: "!d:x", replay: state).excerpt == "The first run includes two prints.")
    }

    @Test func editingAroundAReferenceLeavesItAloneAndUnlinkKeepsItsBlock() {
        let ref = SyncedBlockText.reference(room: "!src:usetotality.com")
        let base = [SharedBlock(order: 1, text: "Kiln schedule"), SharedBlock(order: 2, text: ref), SharedBlock(order: 3, text: "Bring glaze.")]
        let current = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
        let typed = DocBlocks.changes(from: base, to: DocBlocks.join(["Kiln schedule, week 2", ref, "Bring glaze and gloves."]), current: current)
        #expect(typed.count == 2 && !typed.contains { $0.id == base[1].id })
        let unlinked = DocBlocks.changes(from: base, to: DocBlocks.join(["Kiln schedule", "Fire at nine.", "Bring glaze."]), current: current)
        #expect(unlinked.count == 1 && unlinked[0].id == base[1].id && unlinked[0].text == "Fire at nine.")
        let removed = DocBlocks.changes(from: base, to: DocBlocks.join(["Kiln schedule", "Bring glaze."]), current: current)
        #expect(removed.count == 1 && removed[0].id == base[1].id && removed[0].deleted)
    }
}
