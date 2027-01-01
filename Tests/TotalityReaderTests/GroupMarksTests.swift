import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@Suite("Marks on a group doc")
@MainActor
struct GroupMarksTests {
    private let doc = UUID()
    private let text = "Bring the rope and the spare stove to the trailhead."

    private func mark(_ words: String, _ kind: ReaderMark.Kind = .highlight) throws -> ReaderMark {
        try #require(ReaderMark.held(kind, over: (text as NSString).range(of: words), in: text))
    }

    private func history(_ posts: [(String, String)], levels: [String: Int] = ["owner": 100, "dana": 50, "sam": 25, "vic": 0]) -> SharedRoomHistory {
        SharedRoomHistory(
            events: [.roles(levels)] + posts.enumerated().map { .post(id: "$\($0.offset)", sender: $0.element.0, date: .now, body: $0.element.1) },
            members: levels.map { SharedRoomMember(username: $0.key, level: $0.value) }, isEncrypted: true)
    }

    @Test("Two people's marks are both there, under the name that posted each")
    func both() throws {
        let list = RoomMarkList.read(history([
            ("dana", try RoomMarkPost.adding(mark("rope"), to: doc)),
            ("sam", try RoomMarkPost.adding(mark("spare stove", .comment), to: doc)),
        ]))
        #expect(list.marks.map(\.author) == ["dana", "sam"])
    }

    @Test("Someone who joins later reads the earlier marks from the same posts as the words")
    func joinedLater() throws {
        let rope = try mark("rope")
        let list = RoomMarkList.read(history([("dana", try RoomMarkPost.adding(rope, to: doc))], levels: ["owner": 100, "dana": 50, "newcomer": 0]))
        #expect(list.marks.map(\.mark.id) == [rope.id])
    }

    @Test("Only its maker or someone who may delete takes a mark off, and a reader's post makes none")
    func removal() throws {
        let rope = try mark("rope")
        let add = ("dana", try RoomMarkPost.adding(rope, to: doc)), remove = try RoomMarkPost.removing(rope.id, from: doc)
        #expect(RoomMarkList.read(history([add, ("sam", remove)])).marks.count == 1)
        #expect(RoomMarkList.read(history([add, ("dana", remove)])).marks.isEmpty)
        #expect(RoomMarkList.read(history([add, ("owner", remove), add])).marks.isEmpty)
        #expect(RoomMarkList.read(history([("vic", add.1)])).marks.isEmpty)
    }

    @Test("Only the owner can carry a mark over under another name")
    func carried() throws {
        let post = try RoomMarkPost.adding(mark("rope"), to: doc, by: "dana")
        #expect(RoomMarkList.read(history([("sam", post)])).marks.map(\.author) == ["sam"])
        let found = RoomMarkList.read(history([("owner", post)])).marks
        #expect(found.map(\.author) == ["dana"] && found.first?.isCopy == true)
    }

    @Test("The doc still opens with marks in it, and an app from before them reads the same words")
    func older() throws {
        let body = #"{"v":1,"kind":"doc","docID":"\#(doc.uuidString)","title":"Notes","blocks":[]}"#
        let replay = GroupDocReplay.replay(history([("owner", body), ("sam", try RoomMarkPost.adding(mark("rope"), to: doc))]), owner: "owner")
        #expect(replay.refused == 0 && replay.isComplete && replay.comments.isEmpty)
        #expect(RoomMarkList.read(replay.sanitizedHistory).marks.count == 1)
        let post = try RoomMarkPost.adding(mark("rope"), to: doc)
        #expect(GroupDocCommentPost.decode(post) == nil && SharedDocPost.decode(post) == nil)
    }

    private final class Box: @unchecked Sendable {
        var posts: [String] = []
        var own = ReaderMarks(item: UUID())
    }

    private func shelf(_ box: Box, room: [RoomMark] = [], level: Int, posts: Bool = true) -> RoomMarkShelf {
        var post: (@MainActor @Sendable (String) async throws -> Void)? = nil
        if posts { post = { box.posts.append($0) } }
        return RoomMarkShelf(
            docID: doc, room: room, own: "sam", level: level, post: post,
            privateMarks: { box.own.shown },
            changePrivate: { change in change(&box.own); return box.own.shown },
            failed: { _ in })
    }

    @Test("A reader's highlight stays their own and nothing is posted; a commenter's is posted")
    func reader() async throws {
        let box = Box(), rope = try mark("rope")
        var reader = shelf(box, level: 0, posts: false)
        let shown = await reader.apply { $0.add(rope) }
        #expect(box.posts.isEmpty && box.own.shown.count == 1 && shown?.count == 1)
        #expect(shown.map { reader.who($0[0]) } == "You · just me")
        var commenter = shelf(Box(), level: 25)
        let other = Box()
        commenter = shelf(other, level: 25)
        _ = await commenter.apply { $0.add(rope) }
        #expect(other.posts.count == 1 && other.own.shown.isEmpty)
    }

    @Test("Undo cancels removal before a room post, even for another person's mark")
    func undoRemoval() async throws {
        let box = Box()
        let original = RoomMark(mark: try mark("rope"), author: "dana")
        var admin = shelf(box, room: [original], level: 75)
        let version = try #require(admin.versions([]).first)
        var removal = PendingMarkRemoval()
        removal.hide(version)
        #expect(removal.visible([version]).isEmpty)
        removal.undo()
        #expect(removal.visible([version]) == [version])
        #expect(removal.take() == nil && box.posts.isEmpty)
        removal.hide(version)
        let pending = removal.take()
        let removed = try #require(pending)
        _ = await admin.apply { _ = $0.replace(removed.revision, erased: true) }
        #expect(removal.take() == nil && box.posts.count == 1)
        #expect(RoomMarkPost.decode(box.posts.first ?? "")?.id == original.mark.id)
    }

    @Test("A reader stays private even when a posting callback is present")
    func readerWithCallback() async throws {
        let box = Box(), rope = try mark("rope")
        var reader = shelf(box, level: 0)
        _ = await reader.apply { $0.add(rope) }
        #expect(box.posts.isEmpty && box.own.shown.first?.mark.id == rope.id)
    }

    @Test("Someone else's mark offers no removal below the level that deletes")
    func mayRemove() async throws {
        let theirs = RoomMark(mark: try mark("rope"), author: "dana")
        let low = shelf(Box(), room: [theirs], level: 50), high = shelf(Box(), room: [theirs], level: 75)
        let version = try #require(low.versions([]).first)
        #expect(MarkAuthor.choices([low.author(version), low.author(version)]).map(\.title) == ["Everyone", "Mine", "dana"])
        #expect(shelf(Box(), level: 0).author(version) == .mine)
        #expect(!low.mayRemove(version) && high.mayRemove(version))
        var trying = low
        let id = version.revision
        #expect(await trying.apply { _ = $0.replace(id, erased: true) } == nil)
    }

    @Test("A doc's marks go along only when the person says so")
    func moving() async throws {
        let writing = GroupDocText(title: "Notes", text: text)
        #expect(!writing.sharesMarks && writing.source == nil)
        #expect(GroupDocText.ofWriting(title: "Notes", text: text, photos: [], source: doc).source == doc)
        let made = try await ReaderGroupDocHost().carrying(writing, (doc, ["a"]))
        #expect(made.payloads == ["a"])
    }
}
