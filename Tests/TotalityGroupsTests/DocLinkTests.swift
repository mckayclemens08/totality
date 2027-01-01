import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite("Restricted doc links and access requests", ScratchFolder())
struct DocLinkTests {
    @Test func linkRoundTripsAndRejectsJunk() throws {
        let link = try #require(GroupDocLink(group: "!g:usetotality.com", doc: "!d:usetotality.com"))
        #expect(GroupDocLink(link.url) == link)
        #expect(GroupDocLink(group: "!g:x", doc: "!g:x") == nil)
        #expect(GroupDocLink(URL(string: "totality://groupdoc?group=!g:x")!) == nil)
        #expect(GroupDocLink(URL(string: "https://groupdoc?group=!g:x&doc=!d:x")!) == nil)
        #expect(GroupDocLink(URL(string: "totality://groupdoc?group=!g:x&doc=nope")!) == nil)
    }

    @Test func postsCarryNoTitleAndRejectBadShapes() throws {
        let body = try GroupDocAccessPost.request("!d:x").encoded()
        #expect(GroupDocAccessPost.decode(body)?.level == .view)
        #expect(!body.contains("title"))
        #expect(GroupDocAccessPost.decode(#"{"v":1,"kind":"docAccessRequest","id":"\#(UUID().uuidString)","room":"!d:x","level":"noAccess"}"#) == nil)
        #expect(GroupDocAccessPost.decode(#"{"v":1,"kind":"docAccessAnswer","id":"\#(UUID().uuidString)","room":"!d:x"}"#) == nil)
        // Links ask for view only, so a request for edit is dropped.
        #expect(GroupDocAccessPost.decode(#"{"v":1,"kind":"docAccessRequest","id":"\#(UUID().uuidString)","room":"!d:x","level":"edit"}"#) == nil)
    }

    @Test func ledgerCountsMembersRequestsAndAdminAnswersOnly() throws {
        let first = GroupDocAccessPost.request("!d:x")
        let second = GroupDocAccessPost.request("!d:x")
        let outsider = GroupDocAccessPost.request("!d:x")
        let request = GroupDocAccessRequest(id: second.id, room: "!d:x", username: "priya", level: .view, date: .now)
        let forged = GroupDocAccessPost.answer(request, approved: true)
        let history = SharedRoomHistory(events: [
            .roles(["mckay": 100, "priya": 50, "sam": 50]),
            .post(id: "1", sender: "priya", date: .now, body: try first.encoded()),
            .post(id: "2", sender: "priya", date: .now, body: try second.encoded()),
            .post(id: "3", sender: "eve", date: .now, body: try outsider.encoded()),
            .post(id: "4", sender: "sam", date: .now, body: try forged.encoded()),
        ], members: [], isEncrypted: true)
        let ledger = GroupDocAccessLedger.reading(history, own: "priya", members: ["mckay", "priya", "sam"])
        #expect(ledger.open.map(\.id) == [second.id])
        #expect(ledger.ownPending == ["!d:x"])

        let answered = SharedRoomHistory(events: history.events + [
            .post(id: "5", sender: "mckay", date: .now, body: try GroupDocAccessPost.answer(request, approved: false).encoded()),
        ], members: [], isEncrypted: true)
        #expect(GroupDocAccessLedger.reading(answered, own: "priya", members: ["mckay", "priya", "sam"]).open.isEmpty)
        // An admin who doesn't manage the doc can't close it for those who do.
        #expect(GroupDocAccessLedger.reading(answered, own: nil, members: ["mckay", "priya", "sam"], managers: ["!d:x": ["ana"]]).open.count == 1)
        // An answer naming another doc doesn't close this one.
        var otherRoom = GroupDocAccessPost.answer(request, approved: true)
        otherRoom.room = "!other:x"
        let misdirected = SharedRoomHistory(events: history.events + [
            .post(id: "6", sender: "mckay", date: .now, body: try otherRoom.encoded()),
        ], members: [], isEncrypted: true)
        #expect(GroupDocAccessLedger.reading(misdirected, own: "priya", members: ["mckay", "priya", "sam"]).open.count == 1)
    }

    @Test func privateDecisionClearsPendingWithoutGroupPosts() async throws {
        let (rooms, owner, room, docRoom) = try await setUp()
        let link = try #require(GroupDocLink(group: room, doc: docRoom))
        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        member.docHosts = owner.docHosts
        await member.load()
        let before = rooms.rooms[room]?.timeline.count
        #expect(await member.requestDocAccess(link))
        rooms.me = "mckay"
        let group = try live(owner, room)
        let doc = try #require(group.docs.first { $0.room == docRoom })
        let request = try #require(await owner.reviewableRequests(in: group).first)
        let snapshot = try await owner.docAccessSnapshot(doc, in: group)
        #expect(try await owner.accessRequests(for: snapshot, in: group).first?.id == request.id)
        #expect(await owner.answer(request, approve: false, snapshot: snapshot, in: group))
        #expect(rooms.rooms[room]?.timeline.count == before)
        rooms.me = "priya"
        guard case .declined(let decline) = await member.docLinkState(link) else {
            Issue.record("A declined request reset")
            return
        }
        #expect(decline.by == "mckay")
        #expect(!member.localPendingDocRequests.contains(docRoom))
    }

    @Test func requestApproveAndDecline() async throws {
        let (rooms, owner, room, docRoom) = try await setUp()
        let link = try #require(GroupDocLink(group: room, doc: docRoom))

        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        member.docHosts = owner.docHosts
        await member.load()
        #expect(await member.openDocLink(link.url) == room)
        #expect(await member.docLinkState(link) == .noAccess)
        // Decision A1 (X3): restricted doc requests go privately to the owner, never to the whole group room.
        let timelineBefore = rooms.rooms[room]?.timeline.count
        #expect(await member.requestDocAccess(link))
        #expect(await member.docLinkState(link) == .pending)
        #expect(rooms.rooms[room]?.timeline.count == timelineBefore)
        #expect(rooms.privateMessages.count == 1)
        #expect(rooms.privateMessages[0].recipients == ["mckay"])
        #expect(rooms.privateMessages[0].text.contains(link.url.absoluteString))
        #expect(!rooms.privateMessages[0].text.contains("Board minutes"))
        // Repeating the request is a no-op while pending.
        #expect(await member.requestDocAccess(link))
        #expect(rooms.privateMessages.count == 1)
        #expect(rooms.rooms[room]?.timeline.count == timelineBefore)

        // Ledger still handles historical group-room requests for approval and decline.
        let historical = GroupDocAccessPost.request(docRoom)
        rooms.post(try historical.encoded(), to: room, as: "priya")
        rooms.me = "mckay"
        await owner.load()
        let doc = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        let requests = await owner.reviewableRequests(in: try live(owner, room))
        #expect(requests.map(\.username) == ["priya"])
        let snap = try await owner.docAccessSnapshot(doc, in: try live(owner, room))
        #expect(try await owner.accessRequests(for: snap, in: try live(owner, room)).count == 1)
        #expect(await owner.answer(requests[0], approve: false, snapshot: snap, in: try live(owner, room)))
        rooms.me = "priya"
        member.localPendingDocRequests.remove(docRoom)
        guard case .declined = await member.docLinkState(link) else {
            Issue.record("A declined request reset")
            return
        }

        // Approved: Priya gets view access and the link opens.
        let historical2 = GroupDocAccessPost.request(docRoom)
        rooms.post(try historical2.encoded(), to: room, as: "priya")
        rooms.me = "mckay"
        let again = await owner.reviewableRequests(in: try live(owner, room))
        let snap2 = try await owner.docAccessSnapshot(doc, in: try live(owner, room))
        #expect(await owner.answer(try #require(again.first), approve: true, snapshot: snap2, in: try live(owner, room)))
        #expect(rooms.rooms[docRoom]?.levels["priya"] == 0)
        #expect(await owner.reviewableRequests(in: try live(owner, room)).isEmpty)
        rooms.me = "priya"
        await member.load()
        guard case .canOpen(let opened) = await member.docLinkState(link) else {
            Issue.record("Approved link didn't open")
            return
        }
        #expect(opened.room == docRoom)
    }

    /// GRP-11, two people: ask, decline, approve, revoke. Activity hears each step and never the doc's name.
    @Test func activityFollowsARequest() async throws {
        let (rooms, owner, room, docRoom) = try await setUp()
        let link = try #require(GroupDocLink(group: room, doc: docRoom))
        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        member.docHosts = owner.docHosts
        await member.load()
        func notes(_ who: String, _ model: GroupsModel) async -> [AppNotification] {
            rooms.me = who
            return await model.docAccessNotes(owner: who)
        }
        func answer(_ approve: Bool) async throws {
            rooms.me = "mckay"
            let group = try live(owner, room)
            let doc = try #require(group.docs.first { $0.room == docRoom })
            let request = try #require(await owner.reviewableRequests(in: group).first)
            let snapshot = try await owner.docAccessSnapshot(doc, in: group)
            #expect(await owner.answer(request, approve: approve, snapshot: snapshot, in: group))
        }
        #expect(await member.requestDocAccess(link))
        let asked = await notes("mckay", owner)
        #expect(asked.map(\.title) == ["@priya asked for access"])
        #expect(asked.first?.target.item == docRoom)
        #expect(asked.first?.target.event == room)
        #expect(await notes("priya", member).isEmpty)

        try await answer(false)
        let declined = await notes("priya", member)
        #expect(declined.map(\.title) == ["@mckay declined your request"])
        #expect(await notes("mckay", owner).isEmpty)

        // Asking again after a no isn't allowed, so the manager lets them in from the request the group room holds.
        rooms.me = "mckay"
        rooms.post(try GroupDocAccessPost.request(docRoom).encoded(), to: room, as: "priya")
        try await answer(true)
        rooms.me = "priya"
        await member.load()
        let approved = await notes("priya", member)
        #expect(approved.map(\.title) == ["@mckay gave you access"])
        for note in asked + declined + approved { #expect(!(note.title + note.body).contains("Board minutes")) }

        // Taken back again: opening the answer can't open the doc, only the link's sheet.
        rooms.me = "mckay"
        let group = try live(owner, room)
        let doc = try #require(group.docs.first { $0.room == docRoom })
        let snapshot = try await owner.docAccessSnapshot(doc, in: group)
        let priya = try #require(snapshot.roster.first { $0.username == "priya" })
        #expect(await owner.setDocAccess(doc, grants: snapshot.setting(.noAccess, for: priya), in: group))
        rooms.me = "priya"
        await member.load()
        member.openDocAccess(try #require(approved.first).target)
        #expect(member.openingDoc == nil)
        #expect(member.linkedDoc == link)
    }

    @Test func siblingFilesAreSeparatePlaces() throws {
        let a = try #require(GroupDocLink(group: "!g:x", doc: "!d:x", file: UUID()))
        let b = try #require(GroupDocLink(group: "!g:x", doc: "!d:x", file: UUID()))
        let room = try #require(GroupDocLink(group: "!g:x", doc: "!d:x"))
        #expect(Set([a.id, b.id, room.id]).count == 3)
        #expect(GroupDocLink(a.url) == a && GroupDocLink(b.url) == b)
        #expect(GroupDocLink(URL(string: "totality://groupdoc?group=!g:x&doc=!d:x")!) == room)
    }

    /// A no is told once: it survives a restart and lost messages, belongs to one account, and can't be asked again.
    @Test func declinedStaysDeclined() async throws {
        let (rooms, owner, room, docRoom) = try await setUp()
        let link = try #require(GroupDocLink(group: room, doc: docRoom))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let account = UUID()
        // Each launch reads the same sealed copy, where declines are kept.
        let folder = ScratchFolder.root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rootKey = try ContentRootKey.generate()
        var opened: [GroupsModel] = []
        func phone() async -> GroupsModel {
            rooms.me = "priya"
            let model = GroupsModel(rooms: rooms, defaults: defaults, accountID: account)
            model.docHosts = owner.docHosts
            for earlier in opened { await earlier.savingSaved?.value }
            opened.append(model)
            model.snapshotStore = .encrypted(rootKey: rootKey, account: account.uuidString, baseDirectory: folder)
            await model.restoreSaved()
            await model.load()
            return model
        }
        let member = await phone()
        #expect(await member.requestDocAccess(link))
        #expect(await member.ownDocRequests(in: try live(member, room)).map(\.room) == [docRoom])
        rooms.me = "mckay"
        let group = try live(owner, room)
        let doc = try #require(group.docs.first { $0.room == docRoom })
        let request = try #require(await owner.reviewableRequests(in: group).first)
        let snapshot = try await owner.docAccessSnapshot(doc, in: group)
        #expect(await owner.answer(request, approve: false, snapshot: snapshot, in: group))
        rooms.me = "priya"
        guard case .declined(let first) = await member.docLinkState(link) else {
            Issue.record("Not declined")
            return
        }
        rooms.privateMessages = []
        let restarted = await phone()
        #expect(await restarted.docLinkState(link) == .declined(first))
        #expect(await restarted.ownDocRequests(in: try live(restarted, room)).first?.declined == first)
        #expect(await restarted.requestDocAccess(link) == false)
        #expect(rooms.privateMessages.isEmpty)
        // Another account on the same phone hasn't been told anything.
        let other = GroupsModel(rooms: rooms, defaults: defaults, accountID: UUID())
        other.docHosts = owner.docHosts
        await other.load()
        #expect(await other.docLinkState(link) == .noAccess)
    }

    /// A phone waiting on a copy shows when it asked, and one copy answers everyone once.
    @Test func askingForAnOlderCopy() async throws {
        let ask = #"{"v":1,"kind":"askForCopy"}"#
        let asked = Date(timeIntervalSince1970: 1_000)
        var events: [SharedRoomEvent] = [.post(id: "1", sender: "priya", date: asked, body: ask)]
        var history = SharedRoomHistory(events: events, members: [], isEncrypted: true)
        #expect(GroupsModel.askedForCopy(history, by: "priya") == asked)
        #expect(GroupsModel.askedForCopy(history, by: "mckay") == nil)
        events.append(.post(id: "2", sender: "mckay", date: asked, body: #"{"v":1,"kind":"snapshot"}"#))
        history = SharedRoomHistory(events: events, members: [], isEncrypted: true)
        #expect(GroupsModel.askedForCopy(history, by: "priya") == nil)

        let (rooms, owner, room, docRoom) = try await setUp()
        let doc = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        let snapshot = try await owner.docAccessSnapshot(doc, in: try live(owner, room))
        let priya = try #require(snapshot.roster.first { $0.username == "priya" })
        #expect(await owner.saveDocAccess(snapshot.setting(.edit, for: priya), for: snapshot, in: try live(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(docRoom)
        try await rooms.post(ask, msgtype: SharedRoomMarker.groupDoc.messageType, to: docRoom)
        rooms.me = "mckay"
        let before = rooms.rooms[docRoom]?.timeline.count ?? 0
        await owner.load()
        await owner.loadDocs(in: try live(owner, room))
        let sent = rooms.rooms[docRoom]?.timeline.count ?? 0
        #expect(sent > before)
        await owner.loadDocs(in: try live(owner, room))
        #expect(rooms.rooms[docRoom]?.timeline.count == sent)
    }

    @Test func outsidersCantOpenLinks() async throws {
        let (rooms, _, room, docRoom) = try await setUp()
        rooms.me = "eve"
        let outsider = GroupsModel(rooms: rooms)
        await outsider.load()
        let link = try #require(GroupDocLink(group: room, doc: docRoom))
        #expect(await outsider.openDocLink(link.url) == nil)
        #expect(await outsider.docLinkState(link) == .noAccess)
        #expect(await outsider.requestDocAccess(link) == false)
    }

    /// Owner with Priya as a member and one restricted doc only the owner can open.
    private func setUp() async throws -> (FakeRooms, GroupsModel, String, String) {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try live(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.topUpDocPool(in: try live(owner, room)))
        let docRoom = try #require(await owner.createHostedDoc(
            kind: .reader, title: "Board minutes", restricted: true, grants: GroupDocGrants(), in: try live(owner, room)
        ))
        await owner.load()
        return (rooms, owner, room, docRoom)
    }
}

private struct NoLinkGroup: Error {}

@MainActor private func live(_ model: GroupsModel, _ room: String) throws -> Group {
    guard let group = model.group(room) else { throw NoLinkGroup() }
    return group
}
