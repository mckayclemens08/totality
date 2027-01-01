import Foundation
import SwiftUI
import Testing
import TotalityCore
@testable import TotalityReader

@Suite("Shared docs: blocks")
struct DocBlocksTests {
    @Test func groupPreviewDistinguishesWarningsFromOrdinaryQuotations() throws {
        let warning = "> [!WARNING]\n> No fires above 10,000 feet."
        let text = DocBlocks.join(["Route notes", warning])
        let last = try #require(DocBlocks.split(text).last)
        #expect(ReaderGroupDocHost.warningText(last) == "No fires above 10,000 feet.")
        #expect(ReaderGroupDocHost.warningText("> A quotation") == nil)
    }

    @Test func splitsOnBlankLinesAndKeepsFencesWhole() {
        let text = "# Moab\n\nLeave Friday.\nGas in Green River.\n\n\n```\ncode\n\nmore\n```\n\nEnd."
        #expect(DocBlocks.split(text) == ["# Moab", "Leave Friday.\nGas in Green River.", "```\ncode\n\nmore\n```", "End."])
        #expect(DocBlocks.split(DocBlocks.join(DocBlocks.split(text))) == DocBlocks.split(text))
    }

    private func blocks(_ texts: [String]) -> [SharedBlock] {
        texts.enumerated().map { SharedBlock(order: Double($0.offset + 1), text: $0.element) }
    }

    @Test func untouchedParagraphsAreNotPosted() {
        let base = blocks(["A", "B", "C"])
        let current = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
        let changes = DocBlocks.changes(from: base, to: "A\n\nB changed\n\nC", current: current)
        #expect(changes.count == 1)
        #expect(changes[0].id == base[1].id)
        #expect(changes[0].text == "B changed")
        #expect(changes[0].rev == 2)
    }

    @Test func insertsGoBetweenTheirNeighbours() {
        let base = blocks(["A", "C"])
        let current = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
        let changes = DocBlocks.changes(from: base, to: "Z\n\nA\n\nB\n\nC\n\nD", current: current)
        #expect(changes.count == 3)
        var state = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
        for change in changes { state[change.id] = change }
        let ordered = state.values.filter { !$0.deleted }.sorted { $0.order < $1.order }.map(\.text)
        #expect(ordered == ["Z", "A", "B", "C", "D"])
    }

    /// The website's `mergeWords` has the same cases: both must give the same words.
    @Test(arguments: [
        ("Bring the stove and two gas cans", "Bring the stove and two gas cans and matches", " for shade Bring the stove and two gas cans", " for shade Bring the stove and two gas cans and matches"),
        ("a b c", "a b c d", "a b c e", "a b c d e"),
        ("a b c", "a X c", "a b c d", "a X c d"),
        ("one", "one two", "ONE", "ONE two"),
        ("one", "uno", "ein", "ein"),
        ("a b c", "a c", "a b c d", "a c d"),
        ("", "mine", "theirs", "mine theirs"),
        ("café at ten", "café at nine", "the café at ten", "the café at nine"),
        ("red car", "blue car", "red", "blue"),
        ("red car", "red", "blue car", "blue"),
        ("a", "a b c", "a b", "a b c"),
        ("one two", "ONE two", "two", "ONE two"),
        ("a b c", "a b X c", "a c", "a X c"),
        ("a", "a \u{e9}", "a e\u{301}", "a \u{e9} e\u{301}"),
        // The same words added by both, one of them while rewriting the word beside them.
        ("red blue", "red green blue", "red green black", "red green black"),
        ("red blue", "red green black", "red green blue", "red green black"),
        ("red blue", "red blue green", "red black green", "red black green"),
        ("red blue", "red light green blue", "red green black", "red light green black"),
        // Different words taken away by each: both are gone.
        ("a b c d", "a c d", "a b d", "a d"),
        ("a b c", "a c", "a b", "a "),
        ("a b c d", "a d", "a b d", "a d"),
        ("red blue", "red green blue", "red green", "red green"),
        ("red", "red green", "green", "green"),
        ("red blue", "red big green blue", "red green", "red big green"),
    ])
    func twoChangesToOneParagraphBothStay(base: String, mine: String, theirs: String, together: String) {
        #expect(Array(WordMerge.merge(base: base, mine: mine, theirs: theirs).utf8) == Array(together.utf8))
    }

    @Test func aLongParagraphKeepsChangesAtBothEnds() {
        let long = (0..<1500).map { "w\($0)" }.joined(separator: " ")
        #expect(WordMerge.merge(base: long, mine: "First \(long)", theirs: "\(long) last") == "First \(long) last")
        // Changed at both ends by one, and in the middle by the other.
        let ends = "First " + (1..<1499).map { "w\($0)" }.joined(separator: " ") + " last"
        let middle = long.replacingOccurrences(of: " w700 ", with: " middle ")
        let both = ends.replacingOccurrences(of: " w700 ", with: " middle ")
        #expect(WordMerge.merge(base: long, mine: ends, theirs: middle) == both)
        #expect(WordMerge.merge(base: long, mine: middle, theirs: ends) == both)
    }

    @Test func aLongParagraphOfOneRepeatedWordKeepsBothChanges() {
        var ends = Array(repeating: "x", count: 501), middle = ends, both = ends
        ends[0] = "A"; ends[500] = "B"
        middle[250] = "C"
        both[0] = "A"; both[250] = "C"; both[500] = "B"
        let base = Array(repeating: "x", count: 501).joined(separator: " ")
        #expect(WordMerge.merge(base: base, mine: ends.joined(separator: " "), theirs: middle.joined(separator: " ")) == both.joined(separator: " "))
    }

    @Test func editsMadeAtTheSameTimeAreKeptInARoom() {
        let id = UUID(), doc = UUID()
        var state = SharedDocState(room: "!r")
        state.apply(.roles(["a": 100, "b": 50]))
        state.apply(SharedDocPost(kind: .doc, docID: doc, title: "T", titleRev: 1, blocks: [SharedBlock(id: id, order: 1, text: "Bring rope")]), sender: "a", date: .now)
        let base = state.visibleBlocks
        let hers = DocBlocks.changes(from: base, to: "Bring rope and tape", current: state.blocks)
        let his = DocBlocks.changes(from: base, to: "Please Bring rope", current: state.blocks)
        #expect(hers[0].was == "Bring rope")
        state.apply(SharedDocPost(kind: .blocks, docID: doc, blocks: hers), sender: "a", date: .now)
        state.apply(SharedDocPost(kind: .blocks, docID: doc, blocks: his), sender: "b", date: .now)
        #expect(state.text == "Please Bring rope and tape")
        #expect(state.visibleBlocks[0].was == nil)
        // A copy of the same change arriving twice adds nothing.
        state.apply(SharedDocPost(kind: .blocks, docID: doc, blocks: hers), sender: "a", date: .now)
        #expect(state.text == "Please Bring rope and tape")
    }

    @Test func deletingLeavesATombstone() {
        let base = blocks(["A", "B", "C"])
        let current = Dictionary(uniqueKeysWithValues: base.map { ($0.id, $0) })
        let changes = DocBlocks.changes(from: base, to: "A\n\nC", current: current)
        #expect(changes.count == 1)
        #expect(changes[0].id == base[1].id && changes[0].deleted)
    }

    @Test func aBigDocSplitsIntoPostsUnderTheLimit() throws {
        let paragraph = String(repeating: "word ", count: 2_000)
        let many = blocks(Array(repeating: paragraph, count: 30))
        let posts = try #require(try SharedDocPost.chunked(many, first: SharedDocPost(kind: .doc, docID: UUID(), title: "T", titleRev: 1), rest: .blocks))
        #expect(posts.count > 1)
        #expect(posts.allSatisfy { $0.utf8.count <= SharedDocPost.byteLimit })
        #expect(posts.compactMap(SharedDocPost.decode).flatMap { $0.blocks ?? [] }.count == 30)
    }

    @Test func oneHugeParagraphIsRefused() throws {
        let huge = blocks([String(repeating: "x", count: SharedDocPost.byteLimit + 10)])
        #expect(try SharedDocPost.chunked(huge, first: SharedDocPost(kind: .doc, docID: UUID()), rest: .blocks) == nil)
    }
}

@MainActor
@Suite("Shared docs: two users", ScratchFolder())
struct SharedDocTwoUserTests {
    let server = FakeServer()

    @Test func liveDocCardsRequireCurrentJoinedAccessAndTheCorrectItemID() async throws {
        let (owner, friend, room) = await pair()
        let outsider = SharedDocsModel(rooms: server.device(for: "mara"))
        let id = try #require(friend.doc(room)?.docID)
        let link = try #require(SharedRoomLink(kind: .doc, room: room, item: id))
        let card = try await friend.linkedCard(link, opening: true)
        #expect(card.title == "Moab trip plan" && card.status == "Can edit · 2 people")
        #expect(card.excerpt?.contains("Leave Friday") == true)
        await #expect(throws: SharedRoomError.notAllowed) { try await outsider.linkedCard(link) }
        let wrong = try #require(SharedRoomLink(kind: .doc, room: room, item: UUID()))
        await #expect(throws: SharedRoomError.notAllowed) { try await friend.linkedCard(wrong) }
        await owner.reload(room)
        await owner.remove("jonah", from: room)
        await #expect(throws: SharedRoomError.notAllowed) { try await friend.linkedCard(link, opening: true) }
    }

    private func pair() async -> (owner: SharedDocsModel, friend: SharedDocsModel, room: String) {
        let owner = SharedDocsModel(rooms: server.device(for: "mckay"))
        let friend = SharedDocsModel(rooms: server.device(for: "jonah"))
        await owner.refresh()
        await friend.refresh()
        let room = await owner.share(title: "Moab trip plan", text: "Leave Friday.\n\nArches Saturday.", with: ["jonah": .editor])!
        await friend.refresh()
        await friend.accept(friend.invites[0])
        return (owner, friend, room)
    }

    @Test func twoPeopleCommentOnADocSharedOutsideAGroup() async throws {
        let (owner, friend, room) = await pair()
        await owner.reload(room)
        let text = owner.doc(room)?.text
        #expect(await friend.comment(try GroupDocCommentPost(text: "Gas first?").encoded(), in: room))
        await owner.reload(room)
        let first = try #require(owner.doc(room)?.comments.first)
        #expect(first.author == "jonah" && first.text == "Gas first?")
        // Only its writer edits or deletes; the owner may resolve.
        #expect(await owner.comment(try GroupCommentChange(.edit, event: first.id, text: "No").encoded(), in: room) == false)
        #expect(await owner.comment(try GroupCommentChange(.delete, event: first.id).encoded(), in: room) == false)
        #expect(await friend.comment(try GroupCommentChange(.edit, event: first.id, text: "Gas in Green River?").encoded(), in: room))
        #expect(await owner.comment(try GroupCommentChange(.resolve, event: first.id).encoded(), in: room))
        await friend.reload(room)
        #expect(friend.doc(room)?.comments.first?.text == "Gas in Green River?")
        #expect(friend.doc(room)?.comments.first?.resolved == true)
        #expect(await friend.comment(try GroupCommentChange(.delete, event: first.id).encoded(), in: room))
        await owner.reload(room)
        #expect(owner.doc(room)?.comments.isEmpty == true)
        // Comments are never part of the doc, so an app without them opens it as before.
        #expect(owner.doc(room)?.text == text)
        #expect(SharedDocPost.decode(try GroupDocCommentPost(text: "x").encoded()) == nil)
    }

    @Test func aViewerCommentsAndSomeoneRemovedCannot() async throws {
        let (owner, friend, room) = await pair()
        await owner.reload(room)
        await owner.setRole(.viewer, for: "jonah", in: room)
        #expect(await friend.comment(try GroupDocCommentPost(text: "Looks good").encoded(), in: room))
        await owner.remove("jonah", from: room)
        // Jonah's phone hasn't heard yet: the check before sending is what stops it.
        #expect(friend.doc(room) != nil)
        #expect(await friend.comment(try GroupDocCommentPost(text: "Still here").encoded(), in: room) == false)
        #expect(friend.doc(room) == nil)
        await owner.reload(room)
        #expect(owner.doc(room)?.comments.map(\.text) == ["Looks good"])
    }

    @Test func acceptingFromTheListOpensTheDoc() async throws {
        let owner = SharedDocsModel(rooms: server.device(for: "mckay"))
        let friend = SharedDocsModel(rooms: server.device(for: "jonah"))
        await owner.refresh()
        _ = await owner.share(title: "Cabin rules", text: "Boots off.", with: ["jonah": .editor])
        await friend.refresh()
        await friend.acceptAndOpen(friend.invites[0])
        #expect(friend.invites.isEmpty)
        #expect(friend.requestedLinkedRoom == friend.docs.first?.room && friend.docs.count == 1)
    }

    @Test func aSharedDocReachesTheFriend() async throws {
        let (_, friend, room) = await pair()
        let doc = try #require(friend.doc(room))
        #expect(doc.title == "Moab trip plan")
        #expect(doc.text == "Leave Friday.\n\nArches Saturday.")
        #expect(friend.canEdit(room))
    }

    @Test func theAppsBeatReadsSharedDocsOnlyOnTheReadersInterval() async throws {
        let (owner, friend, room) = await pair()
        await owner.reload(room)
        let start = ContinuousClock.now
        await friend.refreshIfDue(now: start)
        _ = await owner.save(room, base: owner.doc(room)!.visibleBlocks, text: "Leave Friday at 3.\n\nArches Saturday.")
        await friend.refreshIfDue(now: start + .seconds(60))
        #expect(friend.doc(room)?.text.contains("at 3") == false)
        await friend.refreshIfDue(now: start + .seconds(900))
        #expect(friend.doc(room)?.text.contains("at 3") == true)
    }

    @Test func editsToDifferentParagraphsBothStand() async throws {
        let (owner, friend, room) = await pair()
        await owner.reload(room)
        let ownerBase = owner.doc(room)!.visibleBlocks
        let friendBase = friend.doc(room)!.visibleBlocks
        // Both edit from the same copy, without seeing each other's change.
        _ = await owner.save(room, base: ownerBase, text: "Leave Friday at 3.\n\nArches Saturday.")
        _ = await friend.save(room, base: friendBase, text: "Leave Friday.\n\nArches Saturday, then Fiery Furnace.")
        await owner.reload(room)
        #expect(owner.doc(room)?.text == "Leave Friday at 3.\n\nArches Saturday, then Fiery Furnace.")
    }

    @Test func savingDoesNotTakeBackAChangeNotShownYet() async throws {
        let (owner, friend, room) = await pair()
        await owner.reload(room)
        let ownerBase = owner.doc(room)!.visibleBlocks
        let friendBase = friend.doc(room)!.visibleBlocks
        _ = await owner.save(room, base: ownerBase, text: "Leave Friday at 3.\n\nArches Saturday.")
        // The friend's page still says "Leave Friday.", though their phone reads the owner's change as it saves.
        let after = try #require(await friend.save(room, base: friendBase, text: "Leave Friday.\n\nArches Saturday.\n\nRope."))
        #expect(after.map(\.text) == ["Leave Friday.", "Arches Saturday.", "Rope."])
        _ = await friend.save(room, base: after, text: "Leave Friday.\n\nArches Saturday.\n\nRope and stove.")
        await owner.reload(room)
        #expect(owner.doc(room)?.text == "Leave Friday at 3.\n\nArches Saturday.\n\nRope and stove.")
    }

    @Test func theSameParagraphGoesToTheLaterWriter() async throws {
        let (owner, friend, room) = await pair()
        await owner.reload(room)
        let ownerBase = owner.doc(room)!.visibleBlocks
        let friendBase = friend.doc(room)!.visibleBlocks
        _ = await owner.save(room, base: ownerBase, text: "Leave Thursday.\n\nArches Saturday.")
        _ = await friend.save(room, base: friendBase, text: "Leave Sunday.\n\nArches Saturday.")
        await owner.reload(room)
        #expect(owner.doc(room)?.text == "Leave Sunday.\n\nArches Saturday.")
    }

    @Test func aViewersEditIsDroppedByEveryDevice() async throws {
        let owner = SharedDocsModel(rooms: server.device(for: "mckay"))
        let viewerRooms = server.device(for: "eli")
        let viewer = SharedDocsModel(rooms: viewerRooms)
        await owner.refresh()
        let room = await owner.share(title: "Plan", text: "One", with: ["eli": .viewer])!
        await viewer.refresh()
        await viewer.accept(viewer.invites[0])
        #expect(!viewer.canEdit(room))
        #expect(await viewer.save(room, base: viewer.doc(room)!.visibleBlocks, text: "Hacked") == nil)
        // Even sent straight to the room, which the server allows, it doesn't count.
        let forged = SharedDocPost(kind: .blocks, docID: viewer.doc(room)!.docID, blocks: [SharedBlock(id: viewer.doc(room)!.visibleBlocks[0].id, order: 1, text: "Hacked", rev: 99)])
        try await viewerRooms.post(try forged.encoded(), to: room)
        await owner.reload(room)
        #expect(owner.doc(room)?.text == "One")
        #expect(owner.doc(room)?.refused == 1)
    }

    /// Home search finds a doc on the owner's phone and on the phone it's shared with, by title or text.
    @Test func searchFindsASharedDocForBothPeople() async throws {
        let owner = SharedDocsModel(rooms: server.device(for: "mckay"))
        let friend = SharedDocsModel(rooms: server.device(for: "jonah"))
        await owner.refresh()
        let room = await owner.share(title: "Moab trip plan", text: "Leave Friday.\n\nGas in Green River.", with: ["jonah": .viewer])!
        await friend.refresh()
        #expect(try await SharedDocSearcher(model: friend).search("moab").isEmpty)
        await friend.accept(friend.invites[0])
        for model in [owner, friend] {
            let searcher = SharedDocSearcher(model: model)
            let hits = try await searcher.search("moab river")
            #expect(hits.map(\.title) == ["Moab trip plan"])
            #expect(hits.first.flatMap { SharedDocSearcher.room(from: $0.itemID) } == room)
            #expect(try await searcher.search("moab lake").isEmpty)
            #expect(try await searcher.search("  ").isEmpty)
        }
        #expect(SharedDocSearcher.room(from: UUID().uuidString) == nil)
        // Removed, and gone from search at once, before the list is read again.
        server.rooms[room]!.joined.removeAll { $0 == "jonah" }
        #expect(friend.doc(room) != nil)
        #expect(try await SharedDocSearcher(model: friend).search("moab").isEmpty)
        #expect(try await SharedDocSearcher(model: owner).search("moab").count == 1)
    }

    @Test func aLateJoinerAsksAndGetsACopy() async throws {
        let owner = SharedDocsModel(rooms: server.device(for: "mckay"))
        let friend = SharedDocsModel(rooms: server.device(for: "jonah"))
        await owner.refresh()
        let room = await owner.share(title: "Plan", text: "One\n\nTwo", with: ["jonah": .editor])!
        // As Matrix may: everything sent before the friend joined is unreadable to them.
        let before = server.rooms[room]!.events.count
        await friend.refresh()
        await friend.accept(friend.invites[0])
        #expect(friend.doc(room)?.isComplete == true)
        server.hidden[room] = (before, "jonah")
        await friend.reload(room)
        #expect(friend.doc(room)?.isComplete == false)
        #expect(friend.doc(room)?.waitingForCopy.contains("jonah") == true)
        // The owner's device answers when it next reads the doc.
        await owner.reload(room)
        await friend.reload(room)
        #expect(friend.doc(room)?.isComplete == true)
        #expect(friend.doc(room)?.text == "One\n\nTwo")
        #expect(friend.doc(room)?.title == "Plan")
    }

    @Test func aSnapshotNeverUndoesANewerEdit() {
        var state = SharedDocState(room: "!r")
        let id = UUID()
        let doc = UUID()
        state.apply(.roles(["a": 100, "b": 50]))
        state.apply(SharedDocPost(kind: .doc, docID: doc, title: "T", titleRev: 1, blocks: [SharedBlock(id: id, order: 1, text: "old")]), sender: "a", date: .now)
        state.apply(SharedDocPost(kind: .blocks, docID: doc, blocks: [SharedBlock(id: id, order: 1, text: "new", rev: 2)]), sender: "b", date: .now)
        state.apply(SharedDocPost(kind: .snapshot, docID: doc, title: "T", titleRev: 1, blocks: [SharedBlock(id: id, order: 1, text: "old")]), sender: "a", date: .now)
        #expect(state.text == "new")
    }

    @Test func removingSomeoneTakesTheDocFromTheirReader() async {
        let (owner, friend, room) = await pair()
        await owner.reload(room)
        await owner.remove("jonah", from: room)
        await friend.refresh()
        #expect(friend.doc(room) == nil)
        // What's written afterwards never reaches them either.
        let base = owner.doc(room)?.visibleBlocks ?? []
        _ = await owner.save(room, base: base, text: "Leave Friday.\n\nThe gate code is 4417.")
        #expect(owner.doc(room)?.text.contains("4417") == true)
        await friend.reload(room)
        await friend.refresh()
        #expect(friend.doc(room) == nil)
        await #expect(throws: SharedRoomError.self) { try await server.device(for: "jonah").history(of: room) }
    }

    @Test func stoppingSharingClosesItForEveryoneAndHandsBackTheText() async {
        let (owner, friend, room) = await pair()
        await owner.reload(room)
        let kept = await owner.stopSharing(room)
        #expect(kept?.text == "Leave Friday.\n\nArches Saturday.")
        #expect(owner.doc(room) == nil)
        await friend.refresh()
        #expect(friend.docs.isEmpty)
    }

    @Test func onlyTheOwnerCanCloseIt() async {
        let (owner, friend, room) = await pair()
        #expect(await friend.stopSharing(room) == nil)
        let forged = try! SharedDocPost(kind: .close).encoded()
        try? await server.device(for: "jonah").post(forged, to: room)
        await owner.reload(room)
        #expect(owner.doc(room)?.isClosed == false)
    }

    @Test func renamesTravel() async {
        let (owner, friend, room) = await pair()
        await friend.rename(room, to: "Moab, March")
        await owner.reload(room)
        #expect(owner.doc(room)?.title == "Moab, March")
    }

    @Test func aTitleThatDidntReachTheRoomSaysSo() async {
        let (owner, friend, room) = await pair()
        #expect(await friend.rename(room, to: "Moab, March"))
        await owner.reload(room)
        await owner.remove("jonah", from: room)
        #expect(await friend.rename(room, to: "Moab, April") == false)
        await owner.reload(room)
        #expect(owner.doc(room)?.title == "Moab, March")
    }

    #if DEBUG
    @MainActor @Test func trailPreviewDecoratesOnlyTheCollaboratorParagraph() throws {
        let room = "!sample-doc-notes:totality.app"
        let block = SharedBlock(order: 2, text: "Dana is typing here and the turn is easy to miss.")
        #expect(ReaderGroupDocHost.sampleCaret(room: room, state: "sample", block: block))
        #expect(!ReaderGroupDocHost.sampleCaret(room: room, state: nil, block: block))
        #expect(!ReaderGroupDocHost.sampleCaret(room: "other", state: "sample", block: block))
        let text = SharedBlockText.attributed("Leave the [Lake Blanche](https://maps.apple.com/?q=Lake%20Blanche%20Utah) lot")
        let link = try #require(text.runs.first { $0.link != nil })
        #expect(String(text[link.range].characters) == "Lake Blanche")
        #expect(link.underlineStyle != nil)
    }
    #endif

    @Test func viewerLinksOnlyKeepWebAddresses() {
        let text = SharedBlockText.attributed("[safe](https://usetotality.com) and [bad](javascript:alert(1))")
        let links = text.runs.compactMap(\.link)
        #expect(links == [URL(string: "https://usetotality.com")!])
    }
}

extension SharedDocTwoUserTests {
    @Test func offlineGroupParagraphKeepsBothEditsAfterSealedReplay() async throws {
        let directory = ScratchFolder.root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = try ContentRootKey.generate()
        let store = SavedSnapshotStore.encrypted(rootKey: key, account: "dana", baseDirectory: directory)
        let id = UUID(), block = SharedBlock(order: 1, text: "Meet at the bridge on Friday.")
        let start = SharedDocPost(kind: .doc, docID: id, title: "Route", blocks: [block])
        func edit(_ text: String) throws -> String {
            let changes = DocBlocks.changes(from: [block], to: text, current: [block.id: block])
            return try SharedDocPost(kind: .blocks, docID: id, blocks: changes).encoded()
        }
        let text = "Meet at the bridge on Saturday."
        let draft = GroupDocDraft(group: "crew", room: "route", docID: id, title: "Route", text: text, payloads: [try edit(text)])
        try await store.keepDraft(draft)
        let reopened = SavedSnapshotStore.encrypted(rootKey: key, account: "dana", baseDirectory: directory)
        let pending = try #require(await reopened.docDrafts()["route"])
        let history = SharedRoomHistory(events: [
            .roles(["sam": 100, "dana": 50]),
            .post(id: "start", sender: "sam", date: .now, body: try start.encoded()),
            .post(id: "first", sender: "sam", date: .now, body: try edit("Meet at the trailhead on Friday.")),
            .post(id: "second", sender: "dana", date: .now, body: pending.payloads[0])
        ], members: [], isEncrypted: true)
        let replay = GroupDocReplay.replay(history, expectedDocID: id, owner: "sam")
        let state = SharedDocState.build(room: "route", history: replay.sanitizedHistory)
        #expect(state.text == "Meet at the trailhead on Saturday.")
        #expect(state.editors[block.id]?.0 == "dana")
        let newer = GroupDocDraft(group: "crew", room: "route", docID: id, title: "Route", text: "Keep this too", payloads: [])
        try await reopened.keepDraft(newer)
        try await reopened.finishDraft(pending)
        #expect(await reopened.docDrafts()["route"]?.id == newer.id)
        let other = SavedSnapshotStore.encrypted(rootKey: key, account: "sam", baseDirectory: directory)
        #expect(await other.docDrafts().isEmpty)
    }
}
