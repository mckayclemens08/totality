import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite("Restricted doc links and access requests")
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
        #expect(await member.docLinkState(link) == .noAccess)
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
        #expect(await member.docLinkState(link) == .noAccess)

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
