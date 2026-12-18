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
}
