import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@Suite("A group doc that is a whole folder")
struct FolderDocTests {
    private let host = ReaderGroupDocHost()
    private let room = "!folder:usetotality.com"

    private func file(_ name: String, _ folder: [String]) -> GroupDocAttachment {
        GroupDocAttachment(
            id: UUID(), filename: name, byteCount: 2_048, location: "mxc://usetotality.com/\(UUID().uuidString.lowercased())",
            keyData: Data(repeating: 7, count: 32), chunked: true, folder: folder
        )
    }

    private func replay(_ posts: [String], docID: UUID) -> GroupDocReplay {
        GroupDocReplay.replay(SharedRoomHistory.reading(
            timeline: [.roles(["mckay": 100])] + posts.enumerated().map { .post(id: "p\($0.offset)", sender: "mckay", date: .now, body: $0.element) },
            creators: ["mckay"], members: [SharedRoomMember(username: "mckay", level: 100)], reachedStart: true
        ), expectedDocID: docID, owner: "mckay")
    }

    @Test func filesAreListedInOrderHoweverTheyWereSent() throws {
        let files = ["Gear list.pdf", "Permit.pdf", "Meals.pdf"].map { file($0, ["Uintas trip"]) }
        let (docID, first) = try host.initialPayloads(folder: "Uintas trip", files: [files[2]], places: [3])
        let more = try host.payloads(adding: [files[0], files[1]], places: [1, 2], to: docID)
        // Sent twice, as when an answer is lost.
        let replay = replay(first + more + more, docID: docID)
        #expect(replay.isComplete)
        let listed = try #require(host.files(room: room, replay: replay))
        #expect(listed.map(\.attachment.filename) == ["Gear list.pdf", "Permit.pdf", "Meals.pdf"])
        #expect(listed.map(\.id) == files.map(\.id))
        let preview = host.preview(room: room, replay: replay)
        #expect(preview.title == "Uintas trip")
        #expect(preview.folder.isEmpty)
        #expect(preview.itemCount == 3)
        // Everything in it goes in the group's export.
        #expect(host.export(room: room, replay: replay)?.attachments.count == 3)
    }

    @Test func aBigFolderIsSplitIntoPostsTheServerTakes() throws {
        let files = (0..<600).map { file("Scan \($0).pdf", ["Scans", "Box \($0 % 7)"]) }
        let (docID, posts) = try host.initialPayloads(folder: "Scans", files: files, places: files.indices.map(Double.init))
        #expect(posts.count > 1)
        #expect(posts.allSatisfy { $0.utf8.count <= SharedDocPost.byteLimit })
        #expect(host.files(room: room, replay: replay(posts, docID: docID))?.count == 600)
        // Someone who joins later gets a copy, which has every file too.
        let copy = try host.snapshotPayloads(room: room, replay: replay(posts, docID: docID))
        #expect(copy.allSatisfy { $0.utf8.count <= SharedDocPost.byteLimit })
        #expect(host.files(room: room, replay: replay(copy, docID: docID))?.count == 600)
    }

    @Test func oneFileIsShownByItself() throws {
        let files = ["Gear list.pdf", "Permit.pdf"].map { file($0, ["Uintas trip"]) }
        let (docID, first) = try host.initialPayloads(folder: "Uintas trip", files: files, places: [1, 2])
        let whole = SharedDocState.build(room: room, history: replay(first, docID: docID).sanitizedHistory)
        #expect(ReaderGroupDocHost.soleFile(whole) == nil)
        let one = whole.showing(file: files[1].id)
        #expect(one.title == "Permit.pdf")
        #expect(ReaderGroupDocHost.soleFile(one, inFolder: true) == ReaderGroupDocHost.folderFiles(whole)?[1].attachment)

        // Renamed, it keeps its ending and its place, and the other file and the folder keep their names.
        var block = try #require(whole.blocks[files[1].id])
        let renamed = try #require(GroupDocAttachmentCrypto.parseBlock(block.text)).renamed("Backcountry permit")
        #expect(renamed.filename == "Backcountry permit.pdf")
        block.text = try GroupDocAttachmentCrypto.blockText(for: renamed)
        block.rev += 1
        let after = replay(first + [try SharedDocPost(kind: .blocks, docID: docID, blocks: [block]).encoded()], docID: docID)
        #expect(host.files(room: room, replay: after)?.map(\.attachment.filename) == ["Gear list.pdf", "Backcountry permit.pdf"])
        #expect(host.preview(room: room, replay: after).title == "Uintas trip")
    }

    @Test func aFileTakenOutStaysOutWhateverCopiesArriveLater() throws {
        let files = ["Gear list.pdf", "Permit.pdf"].map { file($0, ["Uintas trip"]) }
        let (docID, first) = try host.initialPayloads(folder: "Uintas trip", files: files, places: [1, 2])
        let gone = try host.payloads(removing: [files[0].id], room: room, replay: replay(first, docID: docID))
        let old = try host.payloads(adding: [files[0]], places: [1], to: docID)
        let after = replay(first + gone + old, docID: docID)
        #expect(host.files(room: room, replay: after)?.map(\.id) == [files[1].id])
        // What says it's gone doesn't say its name or hold its key.
        #expect(gone.allSatisfy { !$0.contains("Gear") && !$0.contains("keyData") })
        #expect(try host.payloads(removing: [files[0].id], room: room, replay: after).isEmpty)
        // Someone was renaming it as it went.
        let renamed = SharedBlock(id: files[0].id, order: 1, text: try GroupDocAttachmentCrypto.blockText(for: files[0].renamed("Gear")), rev: 2)
        let late = try SharedDocPost(kind: .blocks, docID: docID, blocks: [renamed]).encoded()
        #expect(host.files(room: room, replay: replay(first + gone + [late], docID: docID))?.map(\.id) == [files[1].id])
        // Twice, before it was taken out.
        let twice = SharedBlock(id: files[0].id, order: 1, text: renamed.text, rev: 5)
        let early = try SharedDocPost(kind: .blocks, docID: docID, blocks: [twice]).encoded()
        #expect(host.files(room: room, replay: replay(first + [early] + gone, docID: docID))?.map(\.id) == [files[1].id])
        // Someone who only has a copy of the doc knows it's gone too.
        let copy = try host.snapshotPayloads(room: room, replay: after)
        #expect(host.files(room: room, replay: replay(copy + [late], docID: docID))?.map(\.id) == [files[1].id])
        // With all of them gone it's an empty folder and not a blank doc, and what's added to it later shows.
        let rest = try host.payloads(removing: files.map(\.id), room: room, replay: replay(first, docID: docID))
        #expect(host.files(room: room, replay: replay(first + rest, docID: docID)) == [])
        let more = file("Meals.pdf", ["Uintas trip"])
        let added = try host.payloads(adding: [more], places: [3], to: docID)
        #expect(host.files(room: room, replay: replay(first + rest + added, docID: docID))?.map(\.id) == [more.id])
        // The admin's close every kind of doc takes.
        #expect(replay(first + [#"{"kind":"close","v":1}"#], docID: docID).isClosed)
    }

    @Test func oneFileFolderStillOpensAsAFolder() throws {
        let (docID, posts) = try host.initialPayloads(folder: "Uintas trip", files: [file("Permit.pdf", ["Uintas trip"])], places: [1])
        #expect(host.files(room: room, replay: replay(posts, docID: docID))?.count == 1)
        #expect(ReaderGroupDocHost.soleFile(SharedDocState.build(room: room, history: replay(posts, docID: docID).sanitizedHistory)) == nil)
    }

    /// Older versions show a folder as a doc anyone can write in.
    @Test func wordsWrittenInAFolderAreNotHidden() throws {
        let (docID, first) = try host.initialPayloads(folder: "Uintas trip", files: [file("Permit.pdf", ["Uintas trip"])], places: [1])
        #expect(!host.hasMoreThanFiles(room: room, replay: replay(first, docID: docID)))
        let words = try SharedDocPost(kind: .blocks, docID: docID, blocks: [SharedBlock(order: 2, text: "Print two copies")]).encoded()
        #expect(host.hasMoreThanFiles(room: room, replay: replay(first + [words], docID: docID)))
        let all = replay(first + [words], docID: docID)
        let files = try #require(host.files(room: room, replay: all))
        #expect(files.count == 1)
        // They're still there, and it's still a folder, once the file is gone.
        let gone = try host.payloads(removing: files.map(\.id), room: room, replay: all)
        let after = replay(first + [words] + gone, docID: docID)
        #expect(host.files(room: room, replay: after) == [])
        #expect(host.hasMoreThanFiles(room: room, replay: after))
    }

    /// A doc with a file in its words is a doc.
    @Test func otherDocsAreNotFolders() async throws {
        let single = try await host.initialPayloads(for: file("Permit.pdf", ["Uintas trip"]))
        #expect(host.files(room: room, replay: replay(single.payloads, docID: single.docID)) == nil)
        let words = try await host.initialPayloads(title: "Plan", from: nil)
        #expect(host.files(room: room, replay: replay(words.payloads, docID: words.docID)) == nil)
    }
}
