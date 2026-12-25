import Foundation
import SwiftUI
import Testing
import TotalityCore
@testable import TotalityGroups

/// Copies a views room the way the database's own host does: one post with every view's name in it.
private struct ViewsHost: GroupDocHosting {
    let docKind: GroupDocKind = .databaseViews

    func preview(room: String, replay: GroupDocReplay) -> GroupDocPreview {
        GroupDocPreview(docID: replay.docID, title: "Views", isComplete: replay.isComplete, isClosed: replay.isClosed,
                        hasUnreadable: replay.hasUnreadable)
    }

    func snapshotPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        guard let id = replay.docID else { return [] }
        return [Post(kind: "snapshot", docID: id, names: names(replay)).body]
    }

    func initialPayloads(title: String, from ref: ContentRef?) async throws -> (docID: UUID, payloads: [String]) {
        throw SharedRoomError.notAllowed
    }

    @MainActor func view(room: String, accessLevel: Int, replay: GroupDocReplay, postMutation: @escaping GroupDocEventPoster,
                         postComment: @escaping GroupDocCommentPoster) -> AnyView { AnyView(EmptyView()) }
}

private struct Post: Codable {
    var v = 1
    var kind: String
    var docID: UUID
    var names: [String]?

    var body: String { String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self) }
}

/// The views a phone reads from the room, in order.
private func names(_ replay: GroupDocReplay?) -> [String] {
    var names: [String] = []
    for case .post(_, _, _, let body) in replay?.sanitizedHistory.events ?? [] {
        for name in (try? JSONDecoder().decode(Post.self, from: Data(body.utf8)))?.names ?? [] where !names.contains(name) {
            names.append(name)
        }
    }
    return names
}

private let databaseID = UUID(uuidString: "6B1F0C52-7A0E-4C39-9E0B-2F6C1B7D9A11")!
private let viewsID = GroupDocKind.editorViewsID(for: databaseID, in: "!d:totality")
private struct NoGroup: Error {}

@MainActor private func live(_ phone: GroupsModel, _ room: String) throws -> TotalityGroups.Group {
    guard let group = phone.group(room) else { throw NoGroup() }
    return group
}

/// McKay's group with one database, "Garden plan". In the restricted one every Member can edit and Sam can only view.
@MainActor
private struct Garden {
    let rooms = FakeRooms()
    let owner: GroupsModel
    let room: String
    var phones: [String: GroupsModel] = [:]

    init(restricted: Bool = true, people: [String: GroupRole] = ["priya": .member, "sam": .member]) async throws {
        owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.databaseViews: ViewsHost()]
        room = try #require(await owner.create(name: "Garden Club", template: .empty, showStatus: false))
        for (person, role) in people.sorted(by: { $0.key < $1.key }) {
            #expect(await owner.invite(person, as: role, to: try live(owner, room)))
            rooms.me = person
            try await rooms.accept(room)
            phones[person] = GroupsModel(rooms: rooms)
            phones[person]?.docHosts = owner.docHosts
            await phones[person]?.load()
            rooms.me = "mckay"
        }
        #expect(await owner.topUpDocPool(in: try live(owner, room)))
        let grants = GroupDocGrants(roleGrants: [.member: .edit], userGrants: people["sam"] == nil ? [:] : ["sam": .view])
        let made = await owner.createDoc(
            kind: .database, restricted: restricted, grants: restricted ? grants : nil,
            initialPayloads: { id in [Post(kind: "doc", docID: id).body] }, in: try live(owner, room)
        )
        _ = try #require(made)
        #expect(await owner.topUpDocPool(in: try live(owner, room)))
        for person in people.keys.sorted() { try await use(person) }
        try await use("mckay")
    }

    /// Picks up someone's phone and lets it catch up.
    @discardableResult
    func use(_ person: String) async throws -> GroupsModel {
        rooms.me = person
        var phone = owner
        if person != "mckay" { phone = try #require(phones[person]) }
        await phone.load()
        return phone
    }

    func group(_ phone: GroupsModel) throws -> TotalityGroups.Group { try live(phone, room) }

    func database(_ phone: GroupsModel) throws -> GroupDoc {
        try #require(try group(phone).docs.first { $0.docKind == .database })
    }

    func store(_ phone: GroupsModel, level: Int = 50) throws -> EditorViewsStore {
        try #require(phone.editorViewsStore(for: try database(phone), accessLevel: level, in: try group(phone)))
    }

    func post(_ name: String, by phone: GroupsModel) throws -> String {
        Post(kind: "dbView", docID: try id(phone), names: [name]).body
    }

    /// The database's ID and room are made with it, so the views' ID follows from those.
    func id(_ phone: GroupsModel) throws -> UUID {
        let database = try database(phone)
        return GroupDocKind.editorViewsID(for: try #require(database.docID), in: database.room)
    }

    /// The owner changes what one person can do in the database, as this version of the app does.
    func set(_ level: GroupDocAccess, for person: String) async throws -> Bool {
        let access = try await owner.docAccessSnapshot(try database(owner), in: try group(owner))
        let member = try #require(access.roster.first { $0.username == person })
        return await owner.saveDocAccess(access.setting(level, for: member), for: access, in: try group(owner))
    }

    /// The owner opens the database, which makes the room. Returns the room.
    @discardableResult
    func makeViews() async throws -> String {
        try await store(owner, level: 100).make([Post(kind: "doc", docID: try id(owner), names: ["All plants"]).body])
        return try #require(owner.editorViewsRoom(for: try database(owner), in: try group(owner))).room
    }

    func inside(_ views: String) -> Set<String> {
        let held = rooms.rooms[views]
        return (held?.joined ?? []).union(held?.invited ?? [])
    }
}

@MainActor
@Suite struct EditorViewsTests {
    @Test func everyoneWorksOutTheSameRoomAndItIsNotTheDatabase() {
        #expect(GroupDocKind.editorViewsID(for: databaseID, in: "!d:totality") == viewsID)
        #expect(viewsID != databaseID)
        #expect(GroupDocKind.editorViewsID(for: UUID(), in: "!d:totality") != viewsID)
        #expect(GroupDocKind.editorViewsID(for: databaseID, in: "!other:totality") != viewsID)
        #expect(GroupDocKind.databaseViews.isCompanion && !GroupDocKind.database.isCompanion)
    }

    @Test func aLevelKeptForSomeoneWhoLeftIsNotCarriedOver() {
        let access = GroupDocAccessSnapshot(
            doc: GroupDoc(room: "!d:totality", docKind: .database, restricted: true, order: 0, docID: databaseID), restricted: true,
            roster: [GroupMember(username: "priya", role: .member), GroupMember(username: "sam", role: .member)],
            grants: GroupDocGrants(roleGrants: [.member: .comment], userGrants: ["priya": .edit, "sam": .view, "lee": .edit]),
            docDefault: .edit, callerIsOwner: true
        )
        let grants = GroupsModel.editorViewsGrants(for: access)
        #expect(grants.userGrants == ["priya": .edit, "sam": .noAccess])
        #expect(grants.roleGrants == [.admin: .edit, .member: .noAccess, .guest: .noAccess])
    }

    @Test func onlyTheFirstListedRoomCountsAndNeverAnOpenOne() throws {
        func listing(_ room: String, restricted: Bool = true) throws -> String {
            try GroupPost.doc(room, docKind: .databaseViews, restricted: restricted, order: 1, docID: viewsID).encoded()
        }
        let bodies = [
            try GroupPost.group(name: "Garden Club", template: .club, showStatus: false).encoded(),
            try GroupPost.docPool("!first:totality", order: 0).encoded(),
            try GroupPost.docPool("!second:totality", order: 1).encoded(),
            try listing("!second:totality", restricted: false),
            try listing("!first:totality"),
            try listing("!second:totality"),
            // The room can't be opened to the whole group afterwards either.
            try listing("!first:totality", restricted: false),
        ]
        let events = bodies.enumerated().map { SharedRoomEvent.post(id: "\($0.offset)", sender: "mckay", date: .now, body: $0.element) }
        let history = SharedRoomHistory(events: [.roles(["mckay": 100])] + events,
                                        members: [SharedRoomMember(username: "mckay", level: 100)], isEncrypted: true)
        let group = try #require(Group.reading(history, room: "!g:totality"))
        #expect(group.docs.map(\.room) == ["!first:totality"])
        #expect(group.docs.first?.restricted == true)
        #expect(group.docPool.map(\.room) == ["!second:totality"])
    }

    @Test func twoPhonesMakingOneAtOnceEndWithOneRoom() async throws {
        let garden = try await Garden(people: ["ana": .admin, "priya": .member])
        let rooms = garden.rooms, owner = garden.owner
        let pool = owner.poolDocs(of: try garden.group(owner)).map(\.room)
        #expect(pool.count == 2)
        let id = try garden.id(owner)
        // Ana's phone claims the other room a moment before McKay's claim arrives.
        let claim = try GroupPost.doc(pool[1], docKind: .databaseViews, restricted: true, order: 9, docID: id).encoded()
        rooms.beforeDocClaimPost = { [weak rooms] _, _ in
            rooms?.beforeDocClaimPost = nil
            rooms?.post(claim, to: garden.room, as: "ana")
        }
        await #expect(throws: SharedRoomError.self) { try await garden.makeViews() }
        await owner.load()
        let group = try garden.group(owner)
        #expect(group.docs.filter { $0.docKind == .databaseViews }.map(\.room) == [pool[1]])
        #expect(group.docPool.contains { $0.room == pool[0] }, "the room that lost is still free")

        // Ana's phone stopped there, so nothing is in it yet. The next admin's phone fills it in.
        let store = try garden.store(owner, level: 100)
        #expect(try await store.load() == nil)
        try await store.make([Post(kind: "doc", docID: id, names: ["All plants"]).body])
        #expect(names(try await store.load()) == ["All plants"])
        #expect(garden.inside(pool[1]) == ["mckay", "ana", "priya"])
    }

    @Test func aSecondDatabaseWithTheSameIDNeverGetsTheFirstOnesViews() async throws {
        let garden = try await Garden()
        let views = try await garden.makeViews()
        let owner = garden.owner
        let first = try garden.database(owner)
        // Sam can edit the second one, and it says it has the first one's ID.
        let made = await owner.createDocImpl(
            kind: .database, docID: first.docID, restricted: true, grants: GroupDocGrants(roleGrants: [.member: .edit]),
            initialPayloads: { id in [Post(kind: "doc", docID: id).body] }, in: try garden.group(owner)
        )
        let second = try #require(try garden.group(owner).docs.first { $0.room == made })
        #expect(second.docID == first.docID && second.room != first.room)
        #expect(owner.editorViewsRoom(for: second, in: try garden.group(owner)) == nil)
        let store = try #require(owner.editorViewsStore(for: second, accessLevel: 100, in: try garden.group(owner)))
        #expect(try await store.load() == nil)
        #expect(owner.editorViewsRoom(for: first, in: try garden.group(owner))?.room == views)
        #expect(garden.inside(views) == ["mckay", "priya"])
    }

    @Test func aRoomLeftHalfMadeIsFinishedByTheNextAdminsPhone() async throws {
        let garden = try await Garden()
        let owner = garden.owner
        let id = try garden.id(owner)
        // The room is claimed, and the phone stops before saying who may be in it.
        garden.rooms.failPostTo = Set(owner.poolDocs(of: try garden.group(owner)).map(\.room))
        await #expect(throws: SharedRoomError.self) { try await garden.makeViews() }
        garden.rooms.failPostTo = []
        await owner.load()
        let room = try #require(owner.editorViewsRoom(for: try garden.database(owner), in: try garden.group(owner)))
        // One made by an earlier version already let Priya in, so no phone would read it.
        try await garden.rooms.invite("priya", level: 50, to: room.room)
        await #expect(throws: SharedRoomError.self) { _ = try await owner.readDoc(room, in: try garden.group(owner)) }

        let rotations = garden.rooms.rooms[room.room]?.sessionRotations ?? 0
        let store = try garden.store(owner, level: 100)
        #expect(try await store.load() == nil)
        #expect((garden.rooms.rooms[room.room]?.sessionRotations ?? 0) > rotations)
        try await store.make([Post(kind: "snapshot", docID: id, names: ["All plants"]).body])
        #expect(names(try await store.load()) == ["All plants"])
        #expect(garden.inside(room.room) == ["mckay", "priya"])
        let priya = try await garden.use("priya")
        #expect(names(try await garden.store(priya).load()) == ["All plants"])
    }

    @Test func onlyAnAdminHoldsSomeoneOutAndNotForever() throws {
        let hold = EditorViewsHold(id: UUID(), people: ["priya"])
        let over = EditorViewsHold(id: hold.id, people: [])
        func reading(_ posts: [(EditorViewsHold, String)], age: TimeInterval = 0) throws -> Set<String> {
            let events = try posts.enumerated().map {
                SharedRoomEvent.post(id: "\($0.offset)", sender: $0.element.1, date: .now.addingTimeInterval(-age), body: try $0.element.0.encoded())
            }
            return EditorViewsHold.reading(SharedRoomHistory(
                events: [.roles(["mckay": 100, "ana": 75, "sam": 50])] + events, members: [], isEncrypted: true
            )).people
        }
        #expect(try reading([(hold, "ana")]) == ["priya"])
        #expect(try reading([(hold, "sam")]).isEmpty)
        #expect(try reading([(hold, "ana"), (over, "sam")]) == ["priya"])
        #expect(try reading([(hold, "ana"), (over, "ana")]).isEmpty)
        #expect(try reading([(hold, "ana")], age: EditorViewsHold.lifetime + 1).isEmpty)
        // An admin's post this phone can't open might be one, so nobody is let in on a guess.
        let unread = SharedRoomHistory(events: [.roles(["mckay": 100, "ana": 75]), .unreadable(id: "1", sender: "ana", date: .now)],
                                       members: [], isEncrypted: true)
        #expect(!EditorViewsHold.reading(unread).isKnown)
    }

    @Test func theRoomIsNeverListedSearchedExportedOrAskedFor() async throws {
        let garden = try await Garden()
        let views = try await garden.makeViews()
        let owner = garden.owner
        await owner.loadDocs(in: try garden.group(owner))
        guard case .ready(let rows) = owner.docsLoadState[garden.room] else { Issue.record("no docs"); return }
        #expect(rows.map(\.doc.docKind) == [.database])
        #expect(owner.docs(of: try garden.group(owner)).contains { $0.room == views })
        #expect(!owner.listedDocs(of: try garden.group(owner)).contains { $0.room == views })

        // A link made by hand opens nothing and asks for nothing, and a request sent anyway is never shown.
        let sam = try await garden.use("sam")
        let link = try #require(GroupDocLink(group: garden.room, doc: views))
        #expect(await sam.openDocLink(link.url) == nil)
        #expect(await sam.docLinkState(link) == .noAccess)
        #expect(await !sam.requestDocAccess(link))
        #expect(garden.rooms.privateMessages.isEmpty)
        garden.rooms.post(try GroupDocAccessPost.request(views).encoded(), to: garden.room, as: "sam")
        try await garden.use("mckay")
        #expect(await owner.reviewableRequests(in: try garden.group(owner)).isEmpty)
    }

    @Test func aRoomThatCantBeReadIsNotListedAsABrokenDoc() async throws {
        let garden = try await Garden()
        let views = try await garden.makeViews()
        garden.rooms.rooms[views]?.touchedPinnedState = true
        garden.rooms.rooms[views]?.levels["lee"] = 50
        garden.rooms.rooms[views]?.joined.insert("lee")
        await garden.owner.loadDocs(in: try garden.group(garden.owner))
        guard case .ready(let rows) = garden.owner.docsLoadState[garden.room] else { Issue.record("no docs"); return }
        #expect(rows.map(\.doc.docKind) == [.database])
    }

    @Test func offlineNothingIsReadSentOrChanged() async throws {
        let garden = try await Garden()
        let views = try await garden.makeViews()
        let owner = garden.owner
        let store = try garden.store(owner, level: 100)
        let access = try await owner.docAccessSnapshot(try garden.database(owner), in: try garden.group(owner))
        let priya = try #require(access.roster.first { $0.username == "priya" })
        let before = garden.rooms.rooms[views]?.timeline.count
        garden.rooms.offline = true
        await #expect(throws: SharedRoomError.self) { _ = try await store.load() }
        let post = try garden.post("Needs watering", by: owner)
        await #expect(throws: SharedRoomError.self) { try await store.post(post) }
        #expect(await !owner.saveDocAccess(access.setting(.view, for: priya), for: access, in: try garden.group(owner)))
        garden.rooms.offline = false
        #expect(garden.rooms.rooms[views]?.timeline.count == before)
        #expect(garden.inside(views).contains("priya"))
    }
}

/// Two people and one database: someone who can edit it, and someone who stops being able to.
@MainActor
@Suite struct EditorViewsTwoUserTests {
    @Test func anEditorGetsTheViewsAndAViewersPhoneNeverDoes() async throws {
        let garden = try await Garden()
        let views = try await garden.makeViews()
        #expect(garden.inside(views) == ["mckay", "priya"])

        let priya = try await garden.use("priya")
        let store = try garden.store(priya)
        #expect(!store.canMake)
        try await store.post(try garden.post("Needs watering", by: priya))
        #expect(names(try await store.load()) == ["All plants", "Needs watering"])

        let sam = try await garden.use("sam")
        #expect(garden.rooms.membership(in: views) == .left)
        #expect(sam.editorViewsStore(for: try garden.database(sam), accessLevel: 0, in: try garden.group(sam)) == nil)
        #expect(sam.editorViewsStore(for: try garden.database(sam), accessLevel: 25, in: try garden.group(sam)) == nil)
        // Even a screen that still thinks Sam can edit gets nothing.
        let stale = try garden.store(sam)
        #expect(stale.changes < 0)
        await #expect(throws: SharedRoomError.self) { _ = try await stale.load() }
        let post = try garden.post("Sneaked in", by: sam)
        await #expect(throws: SharedRoomError.self) { try await stale.post(post) }

        // One forced into the room anyway is ignored on every phone.
        garden.rooms.post(post, to: views, as: "sam")
        try await garden.use("priya")
        #expect(names(try await store.load()) == ["All plants", "Needs watering"])
    }

    @Test func someoneMadeAnEditorIsLetInAndSentACopy() async throws {
        let garden = try await Garden()
        let views = try await garden.makeViews()
        // As on the real server, nobody can open what was posted before they came in.
        garden.rooms.hidesEarlierPosts = true
        let owner = garden.owner
        let access = try await owner.docAccessSnapshot(try garden.database(owner), in: try garden.group(owner))
        let person = try #require(access.roster.first { $0.username == "sam" })
        #expect(await owner.saveDocAccess(access.setting(.edit, for: person), for: access, in: try garden.group(owner)))
        #expect(garden.inside(views) == ["mckay", "priya", "sam"])
        let copied = garden.rooms.rooms[views]?.timeline.contains {
            if case .post(_, "mckay", _, let body) = $0 { body.contains("\"snapshot\"") && body.contains("All plants") } else { false }
        }
        #expect(copied == true)
        let sam = try await garden.use("sam")
        #expect(names(try await garden.store(sam).load()) == ["All plants"])
    }

    @Test func accessThatNeverReachedTheDatabaseLetsNobodyIn() async throws {
        let garden = try await Garden()
        let views = try await garden.makeViews()
        let owner = garden.owner
        // The database's settings say Sam can edit, but the server never raised Sam's level there.
        let database = try garden.database(owner)
        garden.rooms.post(try GroupDocGrantsPost(grants: GroupDocGrants(roleGrants: [.member: .edit])).encoded(), to: database.room, as: "mckay")
        #expect(garden.rooms.rooms[database.room]?.levels["sam"] == 0)
        #expect(names(try await garden.store(owner, level: 100).load()) == ["All plants"])
        #expect(garden.inside(views) == ["mckay", "priya"])

        // Nor does a change that fails on the way.
        garden.rooms.failLevel = [database.room]
        _ = try await garden.set(.edit, for: "sam")
        #expect(garden.rooms.rooms[database.room]?.levels["sam"] == 0)
        #expect(garden.inside(views) == ["mckay", "priya"])
    }

    @Test func anotherAdminsPhoneNeverLetsSomeoneBackInWhileTheyAreBeingTakenOut() async throws {
        let garden = try await Garden(people: ["ana": .admin, "priya": .member])
        let views = try await garden.makeViews()
        let ana = try await garden.use("ana")
        let store = try garden.store(ana, level: 75)
        #expect(names(try await store.load()) == ["All plants"])
        try await garden.use("mckay")
        let database = try garden.database(garden.owner).room

        // Priya is out of the views, the database still says Priya can edit, and Ana opens it right then.
        var opened = false
        garden.rooms.beforeFreshMembers = { [weak rooms = garden.rooms] room in
            guard let rooms, !opened, room == database, rooms.rooms[database]?.levels["priya"] == 50,
                  let held = rooms.rooms[views], !held.joined.union(held.invited).contains("priya") else { return }
            opened = true
            rooms.me = "ana"
            _ = try? await store.load()
            rooms.me = "mckay"
            let after = rooms.rooms[views]
            #expect(after?.joined.contains("priya") == false && after?.invited.contains("priya") == false)
        }
        #expect(try await garden.set(.view, for: "priya"))
        garden.rooms.beforeFreshMembers = nil
        #expect(opened)
        #expect(garden.inside(views) == ["mckay", "ana"])
        #expect(garden.rooms.rooms[database]?.levels["priya"] == 0)

        // Once it's over, being made an editor again works.
        #expect(try await garden.set(.edit, for: "priya"))
        #expect(garden.inside(views) == ["mckay", "ana", "priya"])
    }

    @Test func whatSomeonePostsAfterTheyStopEditingNeverCounts() async throws {
        let garden = try await Garden(people: ["ana": .member, "priya": .member])
        let views = try await garden.makeViews()
        let owner = garden.owner
        // An older version of the app lowers Priya in the database only, and Priya's phone keeps posting.
        let access = try await owner.docAccessSnapshot(try garden.database(owner), in: try garden.group(owner))
        let person = try #require(access.roster.first { $0.username == "priya" })
        #expect(await owner.setDocAccess(access.doc, grants: access.setting(.view, for: person), in: try garden.group(owner)))
        garden.rooms.post(try garden.post("Sneaked in", by: owner), to: views, as: "priya")

        // The owner's phone takes Priya out and sends a copy without it, which every other phone goes by.
        #expect(names(try await garden.store(owner, level: 100).load()) == ["All plants"])
        #expect(garden.inside(views) == ["mckay", "ana"])
        let ana = try await garden.use("ana")
        let read = try #require(try await garden.store(ana).load())
        #expect(names(read) == ["All plants"])
        #expect(!read.hasUncoveredGap)
    }

    @Test func whatSomeoneSavedWhileTheyCouldEditStays() async throws {
        let garden = try await Garden(people: ["ana": .member, "priya": .member])
        try await garden.makeViews()
        let priya = try await garden.use("priya")
        try await garden.store(priya).post(try garden.post("Needs watering", by: priya))
        try await garden.use("mckay")
        #expect(try await garden.set(.view, for: "priya"))
        let ana = try await garden.use("ana")
        #expect(names(try await garden.store(ana).load()) == ["All plants", "Needs watering"])
    }

    @Test func accessWaitsUntilWhatSomeoneSavedIsKept() async throws {
        let garden = try await Garden(people: ["ana": .member, "priya": .member])
        let views = try await garden.makeViews()
        let priya = try await garden.use("priya")
        try await garden.store(priya).post(try garden.post("Needs watering", by: priya))
        try await garden.use("mckay")
        // The copy that keeps Priya's view can't be sent.
        garden.rooms.failDocPost = { $0.contains("snapshot") }
        #expect(try await !garden.set(.view, for: "priya"))
        let database = try garden.database(garden.owner).room
        #expect(garden.rooms.rooms[database]?.levels["priya"] == 50)
        garden.rooms.failDocPost = nil
        #expect(try await garden.set(.view, for: "priya"))
        #expect(garden.rooms.rooms[database]?.levels["priya"] == 0)
        #expect(garden.inside(views) == ["mckay", "ana"])
        let ana = try await garden.use("ana")
        #expect(names(try await garden.store(ana).load()) == ["All plants", "Needs watering"])
    }

    @Test func someoneWhoStopsEditingIsOutBeforeTheirAccessChanges() async throws {
        let garden = try await Garden()
        let views = try await garden.makeViews()
        let owner = garden.owner
        let access = try await owner.docAccessSnapshot(try garden.database(owner), in: try garden.group(owner))
        let person = try #require(access.roster.first { $0.username == "priya" })
        let next = access.setting(.view, for: person)

        // The server doesn't take Priya out: nothing else changes, and it says so.
        garden.rooms.ignoreKick = ["priya"]
        #expect(await !owner.saveDocAccess(next, for: access, in: try garden.group(owner)))
        #expect(owner.notice == GroupsModel.editorViewsStillOpen)
        #expect(garden.rooms.rooms[access.doc.room]?.levels["priya"] == 50)

        garden.rooms.ignoreKick = []
        let rotations = garden.rooms.rooms[views]?.sessionRotations ?? 0
        #expect(await owner.saveDocAccess(next, for: access, in: try garden.group(owner)))
        #expect(garden.inside(views) == ["mckay"])
        #expect((garden.rooms.rooms[views]?.sessionRotations ?? 0) > rotations, "what's posted next has a new key")
        #expect(garden.rooms.rooms[access.doc.room]?.levels["priya"] == 0)
    }

    @Test func nobodyReadsOrPostsWhileSomeoneWhoCantEditIsStillInside() async throws {
        let garden = try await Garden(people: ["ana": .member, "priya": .member])
        let views = try await garden.makeViews()
        let owner = garden.owner
        // An older version of the app changes the database's access and knows nothing of the views' room.
        let access = try await owner.docAccessSnapshot(try garden.database(owner), in: try garden.group(owner))
        let person = try #require(access.roster.first { $0.username == "priya" })
        #expect(await owner.setDocAccess(access.doc, grants: access.setting(.view, for: person), in: try garden.group(owner)))
        #expect(garden.inside(views).contains("priya"))

        let ana = try await garden.use("ana")
        let store = try garden.store(ana)
        await #expect(throws: SharedRoomError.self) { _ = try await store.load() }
        let post = try garden.post("Needs watering", by: ana)
        await #expect(throws: SharedRoomError.self) { try await store.post(post) }

        // The owner's phone opening the database puts it right.
        try await garden.use("mckay")
        #expect(names(try await garden.store(owner, level: 100).load()) == ["All plants"])
        #expect(garden.inside(views) == ["mckay", "ana"])
        try await garden.use("ana")
        try await store.post(post)
        #expect(names(try await store.load()) == ["All plants", "Needs watering"])
    }

    @Test func aNewRoleAndLeavingTheGroupCountToo() async throws {
        let garden = try await Garden(restricted: false, people: ["ana": .member, "priya": .member])
        let views = try await garden.makeViews()
        let owner = garden.owner
        #expect(garden.inside(views) == ["mckay", "ana", "priya"])
        func member(_ name: String) throws -> GroupMember {
            try #require(try garden.group(owner).members.first { $0.username == name })
        }
        #expect(await owner.setRole(.guest, for: try member("priya"), in: try garden.group(owner)))
        #expect(garden.inside(views) == ["mckay", "ana"])
        #expect(await owner.setRole(.member, for: try member("priya"), in: try garden.group(owner)))
        #expect(garden.inside(views) == ["mckay", "ana", "priya"])
        #expect(await owner.remove(try member("ana"), from: try garden.group(owner)))
        #expect(garden.inside(views) == ["mckay", "priya"])
        // The group's own default counts for a database that follows it.
        #expect(await owner.setDocDefault(.view, in: try garden.group(owner)))
        #expect(garden.inside(views) == ["mckay"])
    }

    @Test func anAdminsRoleChangeLeavesTheViewsToTheOwnersPhone() async throws {
        let garden = try await Garden(restricted: false, people: ["ana": .admin, "priya": .member])
        let views = try await garden.makeViews()
        let owner = garden.owner
        await owner.askAboutRoles(in: try garden.group(owner))
        for name in ["ana", "priya", "mckay"] { await (try await garden.use(name)).settleRoles() }
        let reader = GroupCustomRole(name: "Reader", docs: .view)
        #expect(await owner.saveRole(reader, in: try garden.group(owner)))
        let ana = try await garden.use("ana")
        func priya(on phone: GroupsModel) throws -> GroupMember {
            try #require(try garden.group(phone).members.first { $0.username == "priya" })
        }
        _ = await ana.give(.custom(reader.id), to: try priya(on: ana), in: try garden.group(ana))
        #expect(garden.inside(views) == ["mckay", "ana", "priya"])
        await (try await garden.use("mckay")).settleRoles()
        #expect(garden.inside(views) == ["mckay", "ana"])
    }

    @Test("Two-user live: editors' views reach an editor and never a viewer",
          .disabled("Waits for the second account on another iPhone."))
    func live() {}
}
