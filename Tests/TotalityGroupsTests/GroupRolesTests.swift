import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// One group on several phones: mckay owns it, dana is an admin, sam and leo are members.
@MainActor
final class Crew {
    let rooms = FakeRooms()
    var phones: [String: GroupsModel] = [:]
    var room = ""

    init() async throws {
        let owner = phone("mckay")
        room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        await fillPool()
        for name in ["budget", "gear"] { #expect(await owner.addChannel(name, to: try group("mckay"))) }
        for (name, role) in [("dana", GroupRole.admin), ("sam", .member), ("leo", .member)] {
            #expect(await owner.invite(name, as: role, to: try group("mckay")))
        }
        for name in ["dana", "sam", "leo"] {
            let model = phone(name)
            await model.load()
            await model.accept(try #require(model.invites.first))
        }
        phone("mckay")
    }

    /// The owner's phone keeps doc rooms ready in the background. Done now, so it never runs as someone else.
    func fillPool() async {
        let owner = phone("mckay")
        await owner.poolTopUpTask?.value
        await owner.docLevelsTask?.value
        if let group = owner.group(room), owner.poolDocs(of: group).count < 2 { _ = await owner.topUpDocPool(in: group) }
        await owner.poolTopUpTask?.value
    }

    /// Everything after this happens on `name`'s phone.
    @discardableResult
    func phone(_ name: String) -> GroupsModel {
        rooms.me = name
        if let model = phones[name] { return model }
        let model = GroupsModel(rooms: rooms)
        model.renameRecheck = .milliseconds(1)
        model.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        phones[name] = model
        return model
    }

    /// The app's own load, with the settling that follows it.
    @discardableResult
    func open(_ name: String) async -> GroupsModel {
        let model = phone(name)
        await model.load()
        await model.docLevelsTask?.value
        await model.settleRoles()
        await model.load()
        await model.docLevelsTask?.value
        return model
    }

    func everyoneOpens() async { for name in ["dana", "sam", "leo", "mckay"] { await open(name) } }

    /// The owner opens the roles page, which asks everyone who can manage the group, and then every phone is on.
    func everyoneUpdates() async {
        await opensRoles("mckay")
        await everyoneOpens()
    }

    func opensRoles(_ name: String) async {
        let model = await open(name)
        if let group = model.group(room) { await model.askAboutRoles(in: group) }
    }

    func kinds() -> [GroupPost.Kind] {
        (rooms.rooms[room]?.timeline ?? []).compactMap { if case .post(_, _, _, let body) = $0 { GroupPost.decode(body)?.kind } else { nil } }
    }

    /// Another phone's post, which this one hasn't seen.
    func say(_ post: GroupPost, as name: String) throws { rooms.post(try post.encoded(), to: room, as: name) }

    func group(_ name: String) throws -> Group { try #require(phones[name]?.group(room)) }
    func channel(_ name: String) throws -> String { try #require(try group("mckay").channels.first { $0.name == name }).room }
    func member(_ name: String, on phone: String) throws -> GroupMember { try #require(try group(phone).members.first { $0.username == name }) }
    func isIn(_ name: String, _ room: String) -> Bool { rooms.rooms[room].map { $0.joined.contains(name) || $0.invited.contains(name) } ?? false }

    func makeDoc() async throws -> String {
        let doc = try #require(await phone("mckay").createHostedDoc(kind: .reader, title: "Budget 2027", in: try group("mckay")))
        await fillPool()
        for name in ["dana", "sam", "leo"] { await open(name) }
        await open("mckay")
        return doc
    }

    /// Reads everywhere but #budget, which it can't open.
    func editor() throws -> GroupCustomRole {
        GroupCustomRole(name: "Editor", channels: .read, channelExceptions: [try channel("budget"): .noAccess], docs: .edit)
    }

    func post(_ words: String, as name: String, in room: String) async -> Bool {
        let before = rooms.me
        defer { rooms.me = before }
        rooms.me = name
        return (try? await rooms.post(words, to: room)) != nil
    }
}

@MainActor
@Suite("Custom group roles")
struct GroupRolesTests {
    // MARK: The rollout check

    @Test func nobodyChangesRolesUntilTheOwnerAndEveryAdminUnderstandThem() async throws {
        let crew = try await Crew()
        await crew.opensRoles("mckay")
        let owner = crew.phone("mckay")
        #expect(try owner.rolesWait(for: crew.group("mckay")).map(\.username) == ["dana"])
        #expect(await owner.saveRole(try crew.editor(), in: try crew.group("mckay")) == false)
        #expect(owner.notice?.contains("@dana") == true)
        #expect(try crew.group("mckay").roles.list.isEmpty)

        await crew.open("dana")
        await crew.open("mckay")
        #expect(try owner.rolesWait(for: crew.group("mckay")).isEmpty)
        #expect(await owner.saveRole(try crew.editor(), in: try crew.group("mckay")))
        #expect(try crew.group("mckay").roles.list.map(\.name) == ["Editor"])
    }

    @Test func someoneOnAnOlderVersionCantBecomeAdminOnceThereAreRoles() async throws {
        let crew = try await Crew()
        await crew.opensRoles("mckay")
        await crew.open("dana")
        let owner = await crew.open("mckay")
        #expect(await owner.saveRole(try crew.editor(), in: try crew.group("mckay")))
        #expect(await owner.setRole(.admin, for: try crew.member("leo", on: "mckay"), in: try crew.group("mckay")) == false)
        #expect(crew.rooms.rooms[crew.room]?.levels["leo"] == 50)
        #expect(await owner.invite("priya", as: .admin, to: try crew.group("mckay")) == false)
        await crew.open("leo")
        await crew.open("mckay")
        #expect(await owner.setRole(.admin, for: try crew.member("leo", on: "mckay"), in: try crew.group("mckay")))
    }

    @Test func aGroupWhereNobodyOpenedTheRolesPageSendsAndDoesNothingNew() async throws {
        let crew = try await Crew()
        await crew.everyoneOpens()
        let before = crew.rooms.rooms.mapValues(\.timeline.count)
        await crew.everyoneOpens()
        #expect(crew.rooms.rooms.mapValues(\.timeline.count) == before)
        #expect(Set(crew.kinds()).isDisjoint(with: [.rolesAsked, .supports, .rolesSettled]))
        for room in crew.rooms.rooms.values where room.kind != .doc {
            #expect(room.rules.eventsDefault == 0 && room.rules.invite == 75 && room.rules.kick == 75)
        }
        // An admin can't ask for channels, and a post that does isn't answered.
        let admin = crew.phone("dana")
        #expect(!admin.canAddChannels(in: try crew.group("dana")))
        #expect(await admin.requestChannel("party", in: try crew.group("dana")) == false)
        try crew.say(.channelRequest(UUID(), name: "party", access: [:]), as: "dana")
        await crew.open("mckay")
        #expect(try crew.group("mckay").roles.requests.isEmpty)
        #expect(try crew.group("mckay").channels.contains { $0.name == "party" } == false)
        // Neither does a snapshot say anything about roles.
        let snapshot = try GroupPost.snapshot(of: crew.group("mckay"))
        #expect(snapshot.roles == nil)
    }

    @Test func onlyAdminsAnswerTheRolesPageAndOnlyOnce() async throws {
        let crew = try await Crew()
        // A Member's question isn't one.
        try crew.say(.rolesAsked(UUID()), as: "sam")
        await crew.everyoneOpens()
        #expect(!crew.kinds().contains(.supports))
        await crew.everyoneUpdates()
        await crew.everyoneOpens()
        #expect(crew.kinds().count { $0 == .supports } == 2)
        #expect(try crew.group("mckay").roles.supports == ["mckay", "dana"])
        #expect(try crew.group("mckay").roles.everExisted == false)
        for room in crew.rooms.rooms.values where room.kind == .channel { #expect(room.rules.eventsDefault == 0) }
    }

    @Test func anAdminWhoJoinedLaterLearnsWhoUnderstandsRoles() async throws {
        let crew = try await Crew()
        crew.rooms.hidesEarlierPosts = true
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay")
        #expect(await owner.invite("priya", as: .admin, to: try crew.group("mckay")))
        let priya = crew.phone("priya")
        await priya.load()
        await priya.accept(try #require(priya.invites.first))
        await crew.opensRoles("priya")
        await crew.everyoneOpens()
        await crew.open("priya")
        #expect(try priya.rolesWait(for: crew.group("priya")).isEmpty)
        #expect(priya.canEditRoles(in: try crew.group("priya")))
    }

    // MARK: What the server enforces

    @Test func readOnlyIsTheServersRule() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay")
        let editor = try crew.editor(), gear = try crew.channel("gear"), budget = try crew.channel("budget")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(crew.rooms.rooms[gear]?.rules.eventsDefault == GroupRole.guest.rawValue)
        #expect(crew.rooms.rooms[gear]?.levels["sam"] == 0)
        #expect(await crew.post("Two tarps left", as: "sam", in: gear) == false)
        #expect(await crew.post("Two tarps left", as: "leo", in: gear))
        #expect(!crew.isIn("sam", budget))
        #expect(crew.isIn("leo", budget))

        let sam = await crew.open("sam")
        let group = try crew.group("sam")
        // The name still shows.
        let listed = try #require(group.channels.first { $0.room == budget })
        #expect(!sam.opens(listed, in: group))
        #expect(!sam.canPost(in: try #require(group.channels.first { $0.room == gear }), of: group))
        #expect(sam.channelState(in: group) == .ready)
        #expect(sam.customRole(in: group)?.name == "Editor")
        await #expect(throws: SharedRoomError.notAllowed) {
            try await sam.send(ForumPost(kind: .topic, id: UUID(), title: "Gear night", tags: [], body: ""), in: group)
        }
    }

    @Test func guestsKeepPostingWhereTheyWere() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), gear = try crew.channel("gear")
        #expect(await owner.setRole(.guest, for: try crew.member("leo", on: "mckay"), in: try crew.group("mckay")))
        _ = await owner.setGuestChannels([gear], for: try crew.member("leo", on: "mckay"), in: try crew.group("mckay"))
        await crew.open("leo")
        crew.phone("mckay")
        #expect(await owner.saveRole(try crew.editor(), in: try crew.group("mckay")))
        #expect(await crew.post("I have one", as: "leo", in: gear))
    }

    @Test func givingAMemberRoleBackOpensEverythingAgain() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor(), gear = try crew.channel("gear"), budget = try crew.channel("budget")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(await owner.give(.base(.member), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(try crew.member("sam", on: "mckay").customRole == nil)
        #expect(crew.rooms.rooms[gear]?.levels["sam"] == 50)
        #expect(crew.isIn("sam", budget))
    }

    // MARK: Nobody gives more than they hold

    @Test func adminsCantTouchEachOtherTheOwnerOrThemselves() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let admin = crew.phone("dana"), editor = try crew.editor()
        #expect(await admin.saveRole(editor, in: try crew.group("dana")))
        for name in ["mckay", "dana"] {
            #expect(await admin.give(.custom(editor.id), to: try crew.member(name, on: "dana"), in: try crew.group("dana")) == false)
        }
        // Not by posting it either, whatever the app would have allowed.
        for name in ["mckay", "dana"] {
            crew.rooms.post(try GroupPost.roleAssigned(editor.id, to: name).encoded(), to: crew.room, as: "dana")
        }
        await crew.open("mckay")
        #expect(try crew.group("mckay").roles.assigned.isEmpty)
        #expect(crew.rooms.rooms[crew.room]?.levels["dana"] == 75)
    }

    @Test func aMembersOwnPostsAboutRolesCountForNothing() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        let forged = [
            GroupPost.role(GroupCustomRole(name: "Boss", people: .inviteAndRemove, addsChannels: true)), .roleAssigned(editor.id, to: "leo"),
            .roleRemoved(editor.id), .memberInvited("eve"), .memberRemoved("leo"), .channelRequest(UUID(), name: "party", access: [:]),
        ]
        for post in forged { crew.rooms.post(try post.encoded(), to: crew.room, as: "sam") }
        await owner.load()
        let roles = try crew.group("mckay").roles
        #expect(roles.list.map(\.name) == ["Editor"])
        #expect(roles.assigned.isEmpty && roles.invited.isEmpty && roles.removed.isEmpty && roles.requests.isEmpty)
    }

    @Test func becomingAnAdminOrAGuestEndsACustomRole() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(await owner.give(.base(.guest), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(try crew.group("mckay").roles.assigned["sam"] == nil)
        #expect(try crew.member("sam", on: "mckay").role == .guest)
    }

    @Test func onlyTheOwnerMovesAnAdminToACustomRole() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor(), budget = try crew.channel("budget")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("dana", on: "mckay"), in: try crew.group("mckay")))
        #expect(crew.rooms.rooms[crew.room]?.levels["dana"] == 50)
        #expect(try crew.member("dana", on: "mckay").roleName == "Editor")
        #expect(!crew.isIn("dana", budget))
        let adminWiki = try #require(try crew.group("mckay").channels.first { $0.kind == .adminWiki })
        #expect(!crew.isIn("dana", adminWiki.room))
    }

    // MARK: Changes that stop half way

    @Test func aRoomThatDidntChangeIsNamedAndTriedAgain() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor(), budget = try crew.channel("budget")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        crew.rooms.failKick = [budget]
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")) == false)
        #expect(owner.roleWork[crew.room]?.phase == .failed("@sam can still read #budget."))
        #expect(crew.isIn("sam", budget))
        crew.rooms.failKick = []
        // Any admin's phone finishes it, not only the one that started.
        let admin = await crew.open("dana")
        #expect(!crew.isIn("sam", budget))
        #expect(admin.roleWork[crew.room] == nil)
        await crew.open("mckay")
        #expect(owner.roleWork[crew.room] == nil)
    }

    // MARK: Docs, which only the owner's phone changes

    @Test func anAdminsDocChangesWaitForTheOwnersPhoneAndTheDocStaysReadable() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let docRoom = try await crew.makeDoc()
        #expect(crew.rooms.rooms[docRoom]?.levels["sam"] == 50)
        let viewer = GroupCustomRole(name: "Viewer", docs: .view)
        let admin = await crew.open("dana")
        #expect(await admin.saveRole(viewer, in: try crew.group("dana")))
        #expect(await admin.give(.custom(viewer.id), to: try crew.member("sam", on: "dana"), in: try crew.group("dana")))
        // The server refused the level, and the page says so.
        #expect(crew.rooms.rooms[docRoom]?.levels["sam"] == 50)
        guard case .waiting(let detail)? = admin.roleWork[crew.room]?.phase else { Issue.record("Not waiting"); return }
        #expect(detail.contains("@sam") && detail.contains("1 doc") && detail.contains("@mckay"))
        // Sam's old level isn't taken for tampering meanwhile.
        for name in ["dana", "leo"] {
            let model = await crew.open(name)
            let doc = try #require(try crew.group(name).docs.first { $0.room == docRoom })
            #expect(try await model.readDoc(doc, in: try crew.group(name)).isVoided == false)
        }
        let owner = await crew.open("mckay")
        #expect(crew.rooms.rooms[docRoom]?.levels["sam"] == 0)
        #expect(owner.roleWork[crew.room] == nil)
        await crew.open("dana")
        #expect(admin.roleWork[crew.room] == nil)
    }

    @Test func aDocIsStillVoidedWhenSomeoneHoldsMoreThanTheGroupEverGave() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let docRoom = try await crew.makeDoc()
        let owner = crew.phone("mckay")
        #expect(await owner.saveRole(GroupCustomRole(name: "Viewer", docs: .view), in: try crew.group("mckay")))
        try await crew.rooms.setLevel(75, for: "sam", in: docRoom)
        await owner.load()
        let doc = try #require(try crew.group("mckay").docs.first { $0.room == docRoom })
        await #expect(throws: SharedRoomError.failed(GroupDocReplay.voidMessage)) {
            _ = try await owner.readDoc(doc, in: try crew.group("mckay"))
        }
    }

    @Test func aDocWithItsOwnListLeavesOutARoleNobodyAdded() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let docRoom = try await crew.makeDoc()
        let owner = crew.phone("mckay")
        let doc = try #require(try crew.group("mckay").docs.first { $0.room == docRoom })
        let before = try await owner.docAccessSnapshot(doc, in: try crew.group("mckay"))
        #expect(await owner.saveDocAccess(before.setting(.comment, for: .member), for: before, in: try crew.group("mckay")))
        let editor = GroupCustomRole(name: "Editor", docs: .edit)
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(!crew.isIn("sam", docRoom))
        #expect(crew.rooms.rooms[docRoom]?.levels["leo"] == 25)
    }

    @Test func aDocsListKeepsCustomRolesUnderTheirOwnKey() throws {
        let id = UUID()
        let grants = GroupDocGrants(roleGrants: [.member: .view], customRoles: [id: .edit])
        let data = try JSONEncoder().encode(grants)
        #expect(try JSONDecoder().decode(GroupDocGrants.self, from: data) == grants)
        #expect(grants.expectedLevel(for: GroupMember(username: "sam", role: .member, customRole: GroupCustomRole(id: id, name: "Editor"))) == 50)
        #expect(grants.expectedLevel(for: GroupMember(username: "leo", role: .member, customRole: GroupCustomRole(name: "Viewer"))) == nil)
        #expect(grants.expectedLevel(for: GroupMember(username: "priya", role: .member)) == 0)
        // One written before custom roles still reads.
        #expect(try JSONDecoder().decode(GroupDocGrants.self, from: Data(#"{"roleGrants":{"50":"view"},"userGrants":{}}"#.utf8)).customRoles.isEmpty)
    }

    // MARK: Inviting and removing

    private func lead(_ crew: Crew, people: RolePeopleAccess) async throws -> GroupCustomRole {
        let owner = crew.phone("mckay")
        let lead = GroupCustomRole(name: "Trail lead", people: people, addsChannels: true)
        #expect(await owner.saveRole(lead, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(lead.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        return lead
    }

    @Test func aRoleThatInvitesAsksAndAnAdminsPhoneInvites() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        _ = try await lead(crew, people: .invite)
        // Only admins may invite, as far as the server goes.
        #expect(crew.rooms.rooms[crew.room]?.rules.invite == 75)
        #expect(crew.rooms.rooms[crew.room]?.levels["sam"] == 50)
        // An app from before custom roles takes someone who removes people for a Member.
        #expect(GroupRole(level: 60) == .member)

        let sam = await crew.open("sam")
        await #expect(throws: SharedRoomError.notAllowed) { try await crew.rooms.inviteOnly("jo", to: crew.room) }
        #expect(await sam.inviteWithRole("jo", to: try crew.group("sam")))
        #expect(try crew.group("sam").roles.invited.map(\.username) == ["jo"])
        #expect(!crew.isIn("jo", crew.room))
        // Asked once.
        #expect(await sam.inviteWithRole("jo", to: try crew.group("sam")) == false)
        #expect(await sam.removeWithRole(try crew.member("leo", on: "sam"), from: try crew.group("sam")) == false)

        await crew.open("dana")
        #expect(crew.rooms.rooms[crew.room]?.invited.contains("jo") == true)
        #expect(crew.rooms.rooms[crew.room]?.levels["jo"] == 50)
        #expect(crew.isIn("jo", try crew.channel("gear")))
        #expect(try crew.group("dana").roles.invited.isEmpty && crew.group("dana").roles.adding.isEmpty)
    }

    // Review finding 1
    @Test func aFormerAdminAskedBackNeverGetsTheirOldLevel() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        _ = try await lead(crew, people: .invite)
        let owner = crew.phone("mckay")
        await crew.open("leo")
        await crew.open("mckay")
        #expect(await owner.setRole(.admin, for: try crew.member("leo", on: "mckay"), in: try crew.group("mckay")))
        // Dana leaves; the room still has their level.
        #expect(await crew.phone("dana").leave(try crew.group("dana")))
        #expect(crew.rooms.rooms[crew.room]?.levels["dana"] == 75)
        let sam = await crew.open("sam")
        #expect(await sam.inviteWithRole("dana", to: try crew.group("sam")))
        // An admin can't lower another admin's level, so it waits for the owner.
        let admin = await crew.open("leo")
        #expect(!crew.isIn("dana", crew.room))
        guard case .waiting(let detail)? = admin.roleWork[crew.room]?.phase else { Issue.record("Not waiting"); return }
        #expect(detail.contains("@dana") && detail.contains("@mckay"))
        await crew.open("mckay")
        #expect(crew.rooms.rooms[crew.room]?.invited.contains("dana") == true)
        #expect(crew.rooms.rooms[crew.room]?.levels["dana"] == 50)
    }

    @Test func aLevelLeftBehindIsCleared() {
        let roster = [GroupMember(username: "mckay", role: .owner), GroupMember(username: "leo", role: .admin)]
        var roles = GroupRoles()
        _ = roles.take(.role(GroupCustomRole(name: "Trail lead", people: .invite)), from: "mckay", levels: ["mckay": 100])
        #expect(roles.list.count == 1)
        let rules = RoomPowerSettings(eventsDefault: 0, users: ["leo": 75, "dana": 75, "sam": 50])
        let admin = GroupRolePlan.groupRoom(roster, levels: ["mckay": 100, "leo": 75], rules: rules, roles: roles, mine: 75)
        #expect(admin.change == RoomLevelChange(users: ["sam": 0]))
        let owner = GroupRolePlan.groupRoom(roster, levels: ["mckay": 100, "leo": 75], rules: rules, roles: roles, mine: 100)
        #expect(owner.change == RoomLevelChange(users: ["dana": 0, "sam": 0]))
    }

    // Review finding 2
    @Test func namingSomeoneWhoIsAlreadyHereChangesNothingAboutThem() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        let lead = GroupCustomRole(name: "Trail lead", people: .invite, joinAs: .role(editor.id))
        #expect(await owner.saveRole(lead, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(lead.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(await owner.setRole(.guest, for: try crew.member("leo", on: "mckay"), in: try crew.group("mckay")))
        try crew.say(.memberInvited("leo"), as: "sam")
        // Nor by claiming an admin's phone has begun.
        try crew.say(.memberAdded("leo", joinAs: .role(editor.id), before: nil), as: "sam")
        for name in ["dana", "mckay"] { await crew.open(name) }
        #expect(try crew.member("leo", on: "mckay").role == .guest)
        #expect(try crew.group("mckay").roles.assigned["leo"] == nil)
        #expect(crew.rooms.rooms[crew.room]?.levels["leo"] == 10)
        #expect(!crew.isIn("leo", try crew.channel("gear")))
        #expect(try crew.group("mckay").roles.invited.isEmpty)
    }

    @Test func anInvitationIsSentOnceAndGivesItsRoleOnce() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        let lead = GroupCustomRole(name: "Trail lead", people: .invite, joinAs: .role(editor.id))
        #expect(await owner.saveRole(lead, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(lead.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(await crew.open("sam").inviteWithRole("jo", to: try crew.group("sam")))
        // The channels fail, so it isn't finished, and meanwhile Jo says no.
        crew.rooms.failInvite = [try crew.channel("gear")]
        await crew.open("dana")
        #expect(try crew.group("dana").roles.assigned["jo"] == editor.id)
        #expect(try crew.group("dana").roles.adding["jo"] != nil)
        crew.rooms.failInvite = []
        crew.rooms.me = "jo"
        try await crew.rooms.leave(crew.room)
        for name in ["dana", "mckay", "dana"] { await crew.open(name) }
        #expect(!crew.isIn("jo", crew.room))
        #expect(crew.rooms.sentInvites.count { $0.who == "jo" && $0.room == crew.room } == 1)
        #expect(try crew.group("dana").roles.adding.isEmpty)
    }

    @Test func anInvitationThatNeverWentIsSentByTheNextPhone() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        _ = try await lead(crew, people: .invite)
        #expect(await crew.open("sam").inviteWithRole("jo", to: try crew.group("sam")))
        // Dana's phone says it's inviting Jo and stops there.
        crew.rooms.failInvite = [crew.room]
        await crew.open("dana")
        #expect(try crew.group("dana").roles.adding["jo"]?.isInvitation == true)
        crew.rooms.failInvite = []
        await crew.open("mckay")
        #expect(crew.rooms.rooms[crew.room]?.invited.contains("jo") == true)
        #expect(crew.isIn("jo", try crew.channel("gear")))
    }

    // Review finding 3
    @Test func aDemotionThatStopsHalfWayNeverGivesMore() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor(), gear = try crew.channel("gear")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        crew.rooms.failKick = [gear]
        #expect(await owner.setRole(.guest, for: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")) == false)
        // Still the restricted role, and nothing more than it, however often phones look again.
        for name in ["dana", "mckay"] { await crew.open(name) }
        #expect(try crew.member("sam", on: "mckay").customRole?.id == editor.id)
        #expect(crew.rooms.rooms[gear]?.levels["sam"] == 0)
        #expect(await crew.post("Two tarps left", as: "sam", in: gear) == false)
        #expect(!crew.isIn("sam", try crew.channel("budget")))
        crew.phone("mckay")
        crew.rooms.failKick = []
        // Any admin's phone finishes it.
        await crew.open("dana")
        #expect(!crew.isIn("sam", gear))
        #expect(crew.rooms.rooms[crew.room]?.levels["sam"] == 10)
        #expect(try crew.group("dana").roles.assigned["sam"] == nil && crew.group("dana").roles.lowering.isEmpty)
    }

    // Review finding 4
    @Test func aRoomThisPhoneCantSeeIsWaitedForNotSkipped() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let docRoom = try await crew.makeDoc()
        let owner = crew.phone("mckay")
        let doc = try #require(try crew.group("mckay").docs.first { $0.room == docRoom })
        let before = try await owner.docAccessSnapshot(doc, in: try crew.group("mckay"))
        var grants = before.setting(.noAccess, for: .admin)
        grants.roleGrants[.member] = .edit
        #expect(await owner.saveDocAccess(grants, for: before, in: try crew.group("mckay")))
        #expect(!crew.isIn("dana", docRoom))

        let admin = await crew.open("dana"), editor = try crew.editor()
        #expect(await admin.saveRole(editor, in: try crew.group("dana")))
        #expect(await admin.give(.custom(editor.id), to: try crew.member("sam", on: "dana"), in: try crew.group("dana")))
        guard case .waiting(let detail)? = admin.roleWork[crew.room]?.phase else { Issue.record("Not waiting"); return }
        #expect(detail.contains("1 channel or doc") && detail.contains("@mckay"))
        #expect(crew.isIn("sam", docRoom))
        await crew.open("mckay")
        #expect(!crew.isIn("sam", docRoom))
        await crew.open("dana")
        #expect(admin.roleWork[crew.room] == nil)
    }

    // Review finding 5
    @Test func accessTakenBackDuringACheckIsNeverGivenByIt() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor(), budget = try crew.channel("budget")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        let sent = crew.rooms.sentInvites.count
        // Dana takes it back just as the owner's phone is about to open #budget.
        let again = try GroupPost.roleAssigned(editor.id, to: "sam").encoded(), group = crew.room
        crew.rooms.beforeFreshMembers = { [weak rooms = crew.rooms] room in
            let given = (rooms?.rooms[group]?.timeline ?? []).compactMap { event -> GroupPost? in
                guard case .post(_, _, _, let body) = event, let post = GroupPost.decode(body), post.kind == .roleAssigned else { return nil }
                return post
            }
            guard room == budget, let last = given.last, last.roleID == nil else { return }
            rooms?.beforeFreshMembers = nil
            rooms?.post(again, to: group, as: "dana")
        }
        _ = await owner.give(.base(.member), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay"))
        #expect(!crew.rooms.sentInvites.dropFirst(sent).contains { $0.who == "sam" })
        #expect(!crew.isIn("sam", budget))
        #expect(crew.rooms.rooms[try crew.channel("gear")]?.levels["sam"] == 0)
        #expect(try crew.member("sam", on: "mckay").customRole?.id == editor.id)
        #expect(owner.roleWork[crew.room] == nil)
    }

    // Review finding 6
    @Test func whatSomeoneWritesInADocAfterLosingItCountsForNothing() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let docRoom = try await crew.makeDoc()
        func comment(_ text: String, as name: String) async throws {
            crew.phone(name)
            try await crew.rooms.post(GroupDocCommentPost(text: text).encoded(), msgtype: SharedRoomMarker.groupDocComment, to: docRoom)
        }
        func comments(on name: String) async throws -> [String] {
            let model = await crew.open(name)
            let doc = try #require(try crew.group(name).docs.first { $0.room == docRoom })
            return try await model.readDoc(doc, in: try crew.group(name)).comments.map(\.text)
        }
        try await comment("Tarps are $40", as: "sam")
        let viewer = GroupCustomRole(name: "Viewer", docs: .view)
        let admin = await crew.open("dana")
        #expect(await admin.saveRole(viewer, in: try crew.group("dana")))
        #expect(await admin.give(.custom(viewer.id), to: try crew.member("sam", on: "dana"), in: try crew.group("dana")))
        // The room still lets Sam, until the owner's phone is on. Everyone's phone refuses it.
        #expect(crew.rooms.rooms[docRoom]?.levels["sam"] == 50)
        try await comment("Make that $400", as: "sam")
        try await comment("Thanks", as: "leo")
        #expect(try await comments(on: "leo") == ["Tarps are $40", "Thanks"])
        #expect(try await comments(on: "mckay") == ["Tarps are $40", "Thanks"])
        #expect(crew.rooms.rooms[docRoom]?.levels["sam"] == 0)
        // And it doesn't come back once the levels are right.
        #expect(try await comments(on: "leo") == ["Tarps are $40", "Thanks"])
    }

    @Test func anotherPersonsOldAccessExcusesNobody() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let docRoom = try await crew.makeDoc()
        let owner = crew.phone("mckay")
        #expect(await owner.setDocDefault(.view, in: try crew.group("mckay")))
        let editor = GroupCustomRole(name: "Editor", docs: .edit), viewer = GroupCustomRole(name: "Viewer", docs: .view)
        for role in [editor, viewer] { #expect(await owner.saveRole(role, in: try crew.group("mckay"))) }
        // Sam once had Edit. Leo never did, and holds it anyway.
        for role in [editor, viewer] {
            #expect(await owner.give(.custom(role.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        }
        let doc = try #require(try crew.group("mckay").docs.first { $0.room == docRoom })
        #expect(try await owner.readDoc(doc, in: try crew.group("mckay")).isVoided == false)
        try await crew.rooms.setLevel(50, for: "leo", in: docRoom)
        await #expect(throws: SharedRoomError.failed(GroupDocReplay.voidMessage)) {
            _ = try await owner.readDoc(doc, in: try crew.group("mckay"))
        }
    }

    // Review finding 7
    @Test func joiningByLinkOpensOnlyWhatTheRoleOpens() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor(), gear = try crew.channel("gear"), budget = try crew.channel("budget")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        // Jo joined by link and the phone stopped before any channel. Then Jo is made an Editor.
        try await crew.rooms.invite("jo", level: 50, to: crew.room)
        crew.rooms.me = "jo"
        try await crew.rooms.accept(crew.room)
        crew.phone("mckay")
        await owner.load()
        let stale = try crew.group("mckay")
        try crew.say(.roleAssigned(editor.id, to: "jo"), as: "dana")
        #expect(await owner.openChannels(to: "jo", in: stale))
        #expect(!crew.isIn("jo", budget))
        #expect(crew.isIn("jo", gear) && crew.rooms.rooms[gear]?.levels["jo"] == 0)
        #expect(GroupRolePlan.channelLevel(editor, in: budget) == nil && GroupRolePlan.channelLevel(nil, in: budget) == 50)
    }

    // Review finding 8
    @Test func aKeyChangeOrCopyThatFailedIsOwedUntilItGoesThrough() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let defaults = try #require(UserDefaults(suiteName: "GroupRolesTests")), account = UUID()
        defer { defaults.removePersistentDomain(forName: "GroupRolesTests") }
        func ownersPhone() -> GroupsModel {
            let model = GroupsModel(rooms: crew.rooms, defaults: defaults, accountID: account)
            model.renameRecheck = .milliseconds(1)
            crew.phones["mckay"] = model
            return crew.phone("mckay")
        }
        var owner = ownersPhone()
        await crew.open("mckay")
        let editor = try crew.editor(), budget = try crew.channel("budget")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        crew.rooms.failRotate = [budget]
        // Out of the room, but the key they had still opens what's posted next.
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")) == false)
        #expect(!crew.isIn("sam", budget))
        crew.rooms.rotatedRooms = []
        // The app is closed and opened again.
        owner = ownersPhone()
        await crew.open("mckay")
        #expect(owner.roleWork[crew.room] != nil)
        crew.rooms.failRotate = []
        await crew.open("mckay")
        #expect(crew.rooms.rotatedRooms.contains(budget))
        #expect(owner.roleWork[crew.room] == nil && owner.owedRoleSteps.isEmpty)

        // The same for telling someone new what the room is.
        crew.rooms.failPostTo = [budget]
        #expect(await owner.give(.base(.member), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")) == false)
        #expect(crew.isIn("sam", budget))
        crew.rooms.failPostTo = []
        let count = crew.rooms.rooms[budget]?.timeline.count ?? 0
        owner = ownersPhone()
        await crew.open("mckay")
        #expect((crew.rooms.rooms[budget]?.timeline.count ?? 0) > count)
        #expect(owner.owedRoleSteps.isEmpty)
    }

    // Review finding 9
    @Test func anEditMadeFromAnOlderRoleCountsForNothing() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor(), budget = try crew.channel("budget"), gear = try crew.channel("gear")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        // Dana opens the role, the owner closes #gear, and Dana saves a new name.
        await crew.open("dana")
        crew.phone("mckay")
        var closed = editor
        closed.channelExceptions[gear] = .noAccess
        #expect(await owner.saveRole(closed, replacing: editor, in: try crew.group("mckay")))
        let admin = crew.phone("dana")
        var renamed = editor
        renamed.name = "Editors"
        #expect(await admin.saveRole(renamed, replacing: editor, in: try crew.group("dana")) == false)
        // Nor when the two cross on the way.
        try crew.say(.role(renamed, version: 1), as: "dana")
        // One channel's setting leaves the rest as the last edit had it.
        try crew.say(.roleException(editor.id, room: budget, access: .read), as: "dana")
        await crew.open("mckay")
        let now = try #require(try crew.group("mckay").roles.role(editor.id))
        #expect(now.name == "Editor" && now.access(toChannel: gear) == .noAccess && now.access(toChannel: budget) == .read)

        #expect(await owner.deleteRole(now, movingTo: .base(.member), in: try crew.group("mckay")))
        try crew.say(.role(renamed, version: 0), as: "dana")
        try crew.say(.role(now, version: 3), as: "dana")
        await crew.open("mckay")
        #expect(try crew.group("mckay").roles.list.isEmpty)
    }

    // Review finding 11
    @Test func aChannelIsntCalledReadOnlyUntilTheRoomIs() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor(), gear = try crew.channel("gear"), budget = try crew.channel("budget")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        crew.rooms.failLevel = [gear]
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")) == false)
        func settled(_ room: String) async throws -> Bool {
            let sam = await crew.open("sam"), group = try crew.group("sam")
            return sam.isSettled(try #require(group.channels.first { $0.room == room }), in: group)
        }
        // The server would still take a post from Sam there.
        #expect(await crew.post("Two tarps left", as: "sam", in: gear))
        #expect(try await settled(gear) == false)
        #expect(try await settled(budget))
        crew.rooms.failLevel = []
        await crew.open("mckay")
        #expect(try await settled(gear))
        #expect(await crew.post("Two tarps left", as: "sam", in: gear) == false)
    }

    @Test func aRoleThatRemovesReachesChannelsAndAnAdminClearsTheDocs() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let docRoom = try await crew.makeDoc()
        _ = try await lead(crew, people: .inviteAndRemove)
        let sam = await crew.open("sam")
        for name in ["mckay", "dana"] { #expect(!sam.canRemove(try crew.member(name, on: "sam"), from: try crew.group("sam"))) }
        #expect(await sam.removeWithRole(try crew.member("leo", on: "sam"), from: try crew.group("sam")))
        let gear = try crew.channel("gear")
        #expect(!crew.isIn("leo", crew.room) && !crew.isIn("leo", gear))
        #expect(crew.isIn("leo", docRoom))
        #expect(try crew.group("sam").roles.removed["leo"] == "sam")
        // The doc is still good for everyone else until an admin's phone is on.
        let doc = try #require(try crew.group("sam").docs.first { $0.room == docRoom })
        #expect(try await sam.readDoc(doc, in: try crew.group("sam")).isVoided == false)

        await crew.open("dana")
        #expect(!crew.isIn("leo", docRoom))
        #expect(try crew.group("dana").roles.removed.isEmpty)
    }

    @Test func aRoleThatInvitesCantHandOnItself() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        var made = try await lead(crew, people: .invite)
        made.joinAs = .role(made.id)
        let owner = crew.phone("mckay")
        #expect(await owner.saveRole(made, in: try crew.group("mckay")))
        #expect(try crew.group("mckay").roles.role(made.id)?.joinAs == .member)
    }

    // MARK: Channels

    @Test func aRequestedChannelIsMadeOnTheOwnersPhoneWithItsRoles() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        let admin = await crew.open("dana")
        #expect(await admin.requestChannel("winter-camp", access: [editor.id: .noAccess], in: try crew.group("dana")))
        #expect(try crew.group("dana").roles.requests.map(\.name) == ["winter-camp"])
        #expect(try crew.group("dana").channels.contains { $0.name == "winter-camp" } == false)

        await crew.open("mckay")
        let made = try crew.channel("winter-camp")
        #expect(crew.rooms.rooms[made]?.creator == "mckay")
        #expect(crew.isIn("leo", made) && crew.isIn("dana", made) && !crew.isIn("sam", made))
        #expect(try crew.group("mckay").roles.requests.isEmpty)
        #expect(crew.rooms.rooms[made]?.rules.eventsDefault == 10)
    }

    @Test func aRoleRenamesOnlyChannelsThatExist() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        _ = try await lead(crew, people: .neither)
        let sam = await crew.open("sam")
        let gear = try #require(try crew.group("sam").channels.first { $0.name == "gear" })
        #expect(await sam.renameChannel(gear, to: "kit", in: try crew.group("sam")))
        crew.rooms.post(try GroupPost.channel("!elsewhere:totality", name: "party", order: 9).encoded(), to: crew.room, as: "sam")
        crew.rooms.post(try GroupPost.channelRemoved(gear.room).encoded(), to: crew.room, as: "sam")
        crew.rooms.post(try GroupPost.group(name: "Mine now", template: .empty, showStatus: false).encoded(), to: crew.room, as: "sam")
        await crew.open("mckay")
        let group = try crew.group("mckay")
        #expect(group.name == "Trail Crew")
        #expect(group.channels.contains { $0.name == "kit" } && !group.channels.contains { $0.name == "party" })
    }

    // MARK: Deleting, and joining later

    @Test func deletingARoleMovesEveryoneFirst() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        // On its own, the post does nothing while someone has the role.
        crew.rooms.post(try GroupPost.roleRemoved(editor.id).encoded(), to: crew.room, as: "dana")
        await owner.load()
        #expect(try crew.group("mckay").roles.list.count == 1)
        #expect(await owner.deleteRole(editor, movingTo: .base(.member), in: try crew.group("mckay")))
        #expect(try crew.group("mckay").roles.list.isEmpty)
        #expect(try crew.member("sam", on: "mckay").roleName == "Member")
        #expect(crew.isIn("sam", try crew.channel("budget")))
        #expect(crew.rooms.rooms[try crew.channel("gear")]?.rules.eventsDefault == 0)
    }

    @Test func someoneWhoJoinsLaterSeesTheRoles() async throws {
        let crew = try await Crew()
        crew.rooms.hidesEarlierPosts = true
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.invite("priya", as: .member, to: try crew.group("mckay")))
        let priya = crew.phone("priya")
        await priya.load()
        await priya.accept(try #require(priya.invites.first))
        let roles = try crew.group("priya").roles
        #expect(roles.list == [editor] && !roles.isIncomplete)
    }

    @Test func aGapWithoutTheRolesIsNeverActedOn() {
        var roles = GroupRoles()
        _ = roles.take(.role(GroupCustomRole(name: "Editor")), from: "mckay", levels: ["mckay": 100])
        roles.sawGap()
        roles.take(snapshot: nil)
        #expect(roles.isIncomplete)
    }

    // MARK: The second review

    @Test func aRoleFromAnInvitationThatNeverWentIsntKept() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        let lead = GroupCustomRole(name: "Trail lead", people: .invite, joinAs: .role(editor.id))
        #expect(await owner.saveRole(lead, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(lead.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(await crew.open("sam").inviteWithRole("jo", to: try crew.group("sam")))
        crew.rooms.failInvite = [crew.room]
        await crew.open("dana")
        // The next phone still knows which role to send, and nobody has it yet.
        #expect(try crew.group("dana").roles.isGiven(editor.id, to: "jo"))
        #expect(try crew.group("dana").roles.role(of: "jo", level: 50) == nil)
        #expect(try crew.group("dana").roles.assigned["jo"] == nil)
        crew.rooms.failInvite = []
        // An admin says no instead, and later asks Jo in as a plain Member.
        let admin = crew.phone("dana")
        let request = try #require(try crew.group("dana").roles.invited.first)
        await admin.dismissInvite(request, in: try crew.group("dana"))
        #expect(try !crew.group("dana").roles.isGiven(editor.id, to: "jo"))
        #expect(await admin.invite("jo", as: .member, to: try crew.group("dana")))
        #expect(try crew.member("jo", on: "dana").customRole == nil)
        #expect(crew.isIn("jo", try crew.channel("budget")))
    }

    // MARK: The third review

    /// Sam asks Jo in as an Editor, and Dana's phone stops before the server has the invitation.
    private func askedInAsEditor() async throws -> (crew: Crew, editor: GroupCustomRole) {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        let lead = GroupCustomRole(name: "Trail lead", people: .invite, joinAs: .role(editor.id))
        #expect(await owner.saveRole(lead, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(lead.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        #expect(await crew.open("sam").inviteWithRole("jo", to: try crew.group("sam")))
        crew.rooms.failInvite = [crew.room]
        await crew.open("dana")
        crew.rooms.failInvite = []
        return (crew, editor)
    }

    @Test func beingInTheGroupDoesntProveTheInvitation() async throws {
        let (crew, _) = try await askedInAsEditor()
        // Someone else's phone lets Jo in as a Guest.
        crew.phone("mckay")
        try await crew.rooms.invite("jo", level: 10, to: crew.room)
        for name in ["dana", "mckay", "dana"] { await crew.open(name) }
        #expect(try crew.group("dana").roles.assigned["jo"] == nil)
        #expect(try crew.group("dana").roles.adding.isEmpty && crew.group("dana").roles.invited.isEmpty)
        #expect(try crew.member("jo", on: "dana").role == .guest)
        #expect(!crew.isIn("jo", try crew.channel("gear")))
    }

    @Test func anInvitationWithARoleGivesTheRoleAndNothingBefore() async throws {
        let (crew, editor) = try await askedInAsEditor()
        await crew.open("mckay")
        #expect(crew.rooms.sentInvites.contains { $0.who == "jo" && $0.room == crew.room })
        #expect(try crew.member("jo", on: "mckay").customRole?.id == editor.id)
        #expect(crew.rooms.rooms[crew.room]?.levels["jo"] == editor.groupLevel)
        let gear = try crew.channel("gear"), budget = try crew.channel("budget")
        #expect(crew.isIn("jo", gear) && !crew.isIn("jo", budget))
    }

    @Test func aRoleChangedToInvitePeopleIsNotGivenByAnOlderInvitation() async throws {
        let (crew, editor) = try await askedInAsEditor()
        var changed = editor
        changed.people = .inviteAndRemove
        // Saving it also sends what's waiting.
        #expect(await crew.phone("mckay").saveRole(changed, replacing: editor, in: try crew.group("mckay")))
        for name in ["dana", "mckay"] { await crew.open(name) }
        #expect(crew.rooms.rooms[crew.room]?.invited.contains("jo") == true)
        #expect(crew.rooms.rooms[crew.room]?.levels["jo"] == 10)
        #expect(try crew.group("mckay").roles.assigned["jo"] == nil && crew.group("mckay").roles.adding.isEmpty)
        // An admin can still give it on purpose.
        #expect(await crew.phone("mckay").give(.custom(editor.id), to: try crew.member("jo", on: "mckay"), in: try crew.group("mckay")))
        #expect(try crew.member("jo", on: "mckay").customRole == changed)
    }

    @Test func aRoleGivenAsItWasBeingChangedCountsForNothing() async throws {
        let (crew, editor) = try await askedInAsEditor()
        var changed = editor
        changed.people = .invite
        try crew.say(.role(changed, version: 1), as: "mckay")
        // Dana's phone hadn't seen the change.
        try crew.say(.roleAssigned(editor.id, to: "jo"), as: "dana")
        await crew.phone("dana").load()
        #expect(try crew.group("dana").roles.role(editor.id)?.people == .invite)
        #expect(try crew.group("dana").roles.assigned["jo"] == nil)
        #expect(try crew.group("dana").roles.adding["jo"]?.joinAs == .guest)
    }

    @Test func anAdminsPhoneTakesNobodyOutOfADocForARole() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let doc = try await crew.makeDoc()
        let packer = GroupCustomRole(name: "Packer", docs: .noAccess)
        #expect(await crew.phone("mckay").saveRole(packer, in: try crew.group("mckay")))
        let dana = await crew.open("dana")
        _ = await dana.give(.custom(packer.id), to: try crew.member("sam", on: "dana"), in: try crew.group("dana"))
        _ = await dana.saveRole(GroupCustomRole(name: "Scout"), in: try crew.group("dana"))
        #expect(crew.isIn("sam", doc))
        guard case .waiting(let detail)? = dana.roleWork[crew.room]?.phase else { Issue.record("Not waiting"); return }
        #expect(detail.contains("@sam") && detail.contains("1 doc") && detail.contains("@mckay"))
        // Someone taken out of the whole group is out of its docs at once, from the same phone.
        #expect(await dana.remove(try crew.member("leo", on: "dana"), from: try crew.group("dana")))
        #expect(!crew.isIn("leo", doc) && crew.isIn("sam", doc))
        await crew.open("mckay")
        #expect(!crew.isIn("sam", doc))
        await crew.open("dana")
        #expect(dana.roleWork[crew.room] == nil)
    }

    @Test func anAdminsRoleChangeWaitsForTheOwnerInDocs() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let doc = try await crew.makeDoc()
        let reader = GroupCustomRole(name: "Doc reader", docs: .view)
        #expect(await crew.phone("mckay").saveRole(reader, in: try crew.group("mckay")))
        let dana = await crew.open("dana"), before = crew.rooms.rooms[doc]?.levels["sam"]
        _ = await dana.give(.custom(reader.id), to: try crew.member("sam", on: "dana"), in: try crew.group("dana"))
        #expect(crew.rooms.rooms[doc]?.levels["sam"] == before)
        guard case .waiting? = dana.roleWork[crew.room]?.phase else { Issue.record("Not waiting"); return }
        await crew.open("mckay")
        #expect(crew.rooms.rooms[doc]?.levels["sam"] == GroupDocAccess.view.powerLevel)
    }

    @Test func theOwnersPhoneRaisesPeopleToTheirCustomRoleAndNoFurther() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let room = try await crew.makeDoc()
        let commenter = GroupCustomRole(name: "Commenter", docs: .comment), owner = crew.phone("mckay")
        #expect(await owner.saveRole(commenter, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(commenter.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        // As an admin's phone leaves someone it lets in.
        for name in ["sam", "leo"] { try await crew.rooms.setLevel(0, for: name, in: room) }
        let doc = try #require(try crew.group("mckay").docs.first { $0.room == room })
        #expect(await owner.raiseDocLevels(doc, in: try crew.group("mckay")))
        #expect(crew.rooms.rooms[room]?.levels["sam"] == 25)
        #expect(crew.rooms.rooms[room]?.levels["leo"] == 50)
    }

    /// An admin may say what a custom role gets in docs, but can't get the owner's phone to give everyone else more.
    @Test func anAdminsNewDefaultReachesCustomRolesOnly() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay")
        #expect(await owner.setDocDefault(.view, in: try crew.group("mckay")))
        let doc = try await crew.makeDoc()
        #expect(crew.rooms.rooms[doc]?.levels["leo"] ?? 0 == 0)

        let editor = GroupCustomRole(name: "Doc editor", docs: .edit), dana = await crew.open("dana")
        #expect(await dana.saveRole(editor, in: try crew.group("dana")))
        _ = await dana.give(.custom(editor.id), to: try crew.member("sam", on: "dana"), in: try crew.group("dana"))
        try crew.say(.group(name: "Trail Crew", template: .empty, showStatus: false, docDefault: .edit), as: "dana")
        await crew.open("mckay")
        #expect(try crew.group("mckay").docDefault == .edit)
        #expect(crew.rooms.rooms[doc]?.levels["sam"] == GroupDocAccess.edit.powerLevel)
        #expect(crew.rooms.rooms[doc]?.levels["leo"] ?? 0 == 0)
    }

    @Test func rolesFromACutOffHistoryWaitForASnapshot() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor()
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        let whole = try await crew.rooms.history(of: crew.room)
        func read(_ events: [SharedRoomEvent]) -> Group? {
            var cut = SharedRoomHistory(events: events, members: whole.members, isEncrypted: true)
            cut.reachedStart = false
            return Group.reading(cut, room: crew.room)
        }
        let levels = SharedRoomEvent.roles(["mckay": 100, "dana": 75, "sam": 50, "leo": 50])
        func post(_ post: GroupPost) throws -> SharedRoomEvent { .post(id: UUID().uuidString, sender: "mckay", date: .now, body: try post.encoded()) }
        let header = try post(.group(name: "Trail Crew", template: .empty, showStatus: false))
        // Nothing here says Sam has a role, and nothing says they don't.
        let bare = try #require(read([levels, header]))
        #expect(bare.roles.isIncomplete)
        #expect(!owner.canReadRoles(of: bare))
        // A phone that didn't know passes that on, and one that did settles it.
        #expect(try #require(read([levels, try post(.snapshot(of: bare))])).roles.isIncomplete)
        let known = try #require(read([levels, try post(.snapshot(of: try crew.group("mckay")))]))
        #expect(!known.roles.isIncomplete && known.roles.assigned["sam"] == editor.id)
    }

    @Test func aGroupWithoutRolesIsReadInFullByItsNewcomers() {
        var roles = GroupRoles()
        roles.sawGap()
        roles.take(snapshot: nil, isUnknown: true)
        #expect(roles.isIncomplete)
        roles.take(snapshot: nil)
        #expect(!roles.isIncomplete)
    }

    @Test func whatSomeoneWritesWhileBeingTakenOutNeverComesBack() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let docRoom = try await crew.makeDoc()
        _ = try await lead(crew, people: .inviteAndRemove)
        func comment(_ text: String, as name: String) async throws {
            crew.phone(name)
            try await crew.rooms.post(GroupDocCommentPost(text: text).encoded(), msgtype: SharedRoomMarker.groupDocComment, to: docRoom)
        }
        func comments(on name: String) async throws -> [String] {
            let model = await crew.open(name)
            let doc = try #require(try crew.group(name).docs.first { $0.room == docRoom })
            return try await model.readDoc(doc, in: try crew.group(name)).comments.map(\.text)
        }
        try await comment("Tarps are $40", as: "leo")
        #expect(await crew.open("sam").removeWithRole(try crew.member("leo", on: "sam"), from: try crew.group("sam")))
        // Out of the group, and still in the doc's room until an admin's phone is on.
        try await comment("Make that $400", as: "leo")
        #expect(try await comments(on: "sam") == ["Tarps are $40"])
        await crew.open("dana")
        #expect(!crew.isIn("leo", docRoom))
        #expect(try crew.group("dana").roles.removed.isEmpty)
        #expect(try await comments(on: "sam") == ["Tarps are $40"])
        #expect(try await comments(on: "mckay") == ["Tarps are $40"])
        // Nor in what someone who joins later is told.
        #expect(try crew.group("mckay").roles.forSnapshot().earlier["leo"]?.contains { $0.isOut && $0.from != nil } == true)
    }

    @Test func aLevelOnlyTheOwnerCanLowerIsntCalledRight() {
        let roster = [GroupMember(username: "mckay", role: .owner), GroupMember(username: "sam", role: .member)]
        let rules = RoomPowerSettings(eventsDefault: 0, users: ["sam": 75])
        func plan(_ mine: Int) -> GroupRolePlan {
            .channel("!c:totality", roster: roster, occupants: ["mckay": 100, "sam": 75], rules: rules, roles: GroupRoles(), mine: mine)
        }
        let admin = plan(75)
        #expect(admin.change.users.isEmpty && admin.stuck == ["sam"] && !admin.isSettled && admin.people == ["sam"])
        #expect(plan(100).change.users == ["sam": 50] && plan(100).stuck.isEmpty)
    }

    @Test func anAdminsPhoneWaitsForTheOwnerWhereSomeoneIsLevelWithIt() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let gear = try crew.channel("gear"), editor = try crew.editor()
        #expect(await crew.phone("mckay").saveRole(editor, in: try crew.group("mckay")))
        // Left an admin in #gear by a change that stopped half way.
        try await crew.rooms.setLevel(75, for: "sam", in: gear)
        let admin = await crew.open("dana")
        #expect(await admin.give(.custom(editor.id), to: try crew.member("sam", on: "dana"), in: try crew.group("dana")))
        guard case .waiting(let detail)? = admin.roleWork[crew.room]?.phase else { Issue.record("Not waiting"); return }
        #expect(detail.contains("@sam") && detail.contains("1 channel") && detail.contains("@mckay"))
        #expect(try !crew.group("dana").roles.isConfirmed(gear, for: "sam"))
        await crew.open("mckay")
        #expect(crew.rooms.rooms[gear]?.levels["sam"] == 0)
        await crew.open("dana")
        #expect(admin.roleWork[crew.room] == nil)
    }

    @Test func aDocsListChangedDuringACheckIsReadAgain() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let docRoom = try await crew.makeDoc()
        let owner = crew.phone("mckay")
        #expect(await owner.saveRole(try crew.editor(), in: try crew.group("mckay")))
        let doc = try #require(try crew.group("mckay").docs.first { $0.room == docRoom })
        let before = try await owner.docAccessSnapshot(doc, in: try crew.group("mckay"))
        var grants = before.setting(.comment, for: .member)
        grants.userGrants["leo"] = .edit
        #expect(await owner.saveDocAccess(grants, for: before, in: try crew.group("mckay")))
        #expect(crew.isIn("leo", docRoom))
        grants.userGrants["leo"] = .noAccess
        let taken = try GroupDocGrantsPost(grants: grants).encoded(), sent = crew.rooms.sentInvites.count
        // Just after the list was read, the owner's other phone takes Leo off it.
        crew.rooms.beforeFreshMembers = { [weak rooms = crew.rooms] room in
            guard room == docRoom, let rooms else { return }
            rooms.beforeFreshMembers = nil
            try? await rooms.remove("leo", from: docRoom)
            try? await rooms.post(taken, msgtype: SharedRoomMarker.groupDoc.messageType, to: docRoom)
        }
        await owner.retryRoles(in: try crew.group("mckay"))
        #expect(!crew.isIn("leo", docRoom))
        #expect(!crew.rooms.sentInvites.dropFirst(sent).contains { $0.who == "leo" })
        #expect(owner.roleWork[crew.room] == nil)
    }

    @Test func aKeyChangeIsOwedWhileThisPhoneCantTellIfItsStillInTheRoom() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), old = "!old:totality"
        #expect(await owner.saveRole(try crew.editor(), in: try crew.group("mckay")))
        owner.owedRoleSteps[crew.room] = ["rotate " + old]
        crew.rooms.failRotate = [old]
        // Not in this phone's list yet, which says nothing about having left.
        crew.rooms.unknownMembership = [old]
        await crew.open("mckay")
        #expect(owner.owedRoleSteps[crew.room] == ["rotate " + old])
        guard case .failed? = owner.roleWork[crew.room]?.phase else { Issue.record("Not failed"); return }
        crew.rooms.failRotate = []
        await crew.open("mckay")
        #expect(owner.owedRoleSteps.isEmpty && owner.roleWork[crew.room] == nil)
        #expect(crew.rooms.rotatedRooms.contains(old))
    }

    @Test func someoneInvitedAsAnAdminDoesntHoldUpRolesOrGetPastThem() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay")
        #expect(await owner.invite("priya", as: .admin, to: try crew.group("mckay")))
        #expect(try owner.rolesWait(for: crew.group("mckay")).isEmpty)
        // Only the owner can change an admin's invitation.
        let admin = await crew.open("dana")
        #expect(await admin.saveRole(try crew.editor(), in: try crew.group("dana")) == false)
        #expect(admin.notice?.contains("@priya") == true)
        crew.phone("mckay")
        #expect(await owner.saveRole(try crew.editor(), in: try crew.group("mckay")))
        #expect(crew.rooms.rooms[crew.room]?.levels["priya"] == 50)
        #expect(try crew.member("priya", on: "mckay").role == .member)
    }

    // MARK: Levels on the wire

    @Test func aLevelChangeKeepsWhatItDoesntKnowAndNeverNamesACreator() throws {
        let now = Data(#"{"users":{"@sam:x":50},"events":{"m.room.name":100},"notifications":{"room":50},"kick":75,"events_default":0}"#.utf8)
        let change = RoomLevelChange(users: ["sam": 0, "leo": 100], eventsDefault: 10, kick: 60)
        let next = try #require(JSONSerialization.jsonObject(with: change.applied(to: now, creators: ["@mckay:x"]) { "@\($0):x" }) as? [String: Any])
        #expect(next["users"] as? [String: Int] == ["@sam:x": 0, "@leo:x": 75])
        #expect(next["events"] as? [String: Int] == ["m.room.name": 100])
        #expect(next["notifications"] as? [String: Int] == ["room": 50])
        #expect(next["kick"] as? Int == 60 && next["events_default"] as? Int == 10 && next["invite"] == nil)
        #expect(throws: SharedRoomError.notAllowed) {
            try RoomLevelChange(users: ["mckay": 50]).applied(to: now, creators: ["@mckay:x"]) { "@\($0):x" }
        }
    }

    @Test func rolePostsRoundTripAndBadOnesAreDropped() throws {
        let role = GroupCustomRole(name: "Editor", channels: .read, channelExceptions: ["!a:totality": .post], people: .invite, joinAs: .role(UUID()))
        #expect(try GroupPost.decode(GroupPost.role(role).encoded()) == GroupPost.role(role))
        #expect(GroupNames.role("  Trail lead ") == "Trail lead")
        for name in ["", "admin", "Owner", String(repeating: "a", count: 31)] { #expect(GroupNames.role(name) == nil) }
        #expect(try GroupPost.decode(GroupPost.role(GroupCustomRole(name: "Owner")).encoded()) == nil)
    }

    @Test func whatChangesIsSaidInWords() {
        let difference = GroupRoleDifference(
            channels: [("#budget", .post, .noAccess), ("#gear", .post, .read), ("#leads", .post, .read)],
            docs: [("Budget 2027", .edit, .noAccess), ("Gear list", .edit, .edit)]
        )
        #expect(difference.loses)
        let words = difference.sentence(for: "@leo")
        #expect(words.contains("@leo loses #budget and Budget 2027"))
        #expect(words.contains("can no longer post in #gear and #leads"))
        #expect(words.hasSuffix("What’s already on their phone may stay there."))
    }
}
