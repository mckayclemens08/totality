import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// One group on several phones: mckay owns it, dana is an admin, sam and leo are members.
@MainActor
private final class Crew {
    let rooms = FakeRooms()
    var phones: [String: GroupsModel] = [:]
    var room = ""

    init() async throws {
        rooms.pinsDocLevels = true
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
        await model.settleRoles()
        await model.load()
        return model
    }

    func everyoneUpdates() async { for name in ["dana", "sam", "leo", "mckay"] { await open(name) } }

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
        let owner = await crew.open("mckay")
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

    @Test func aGroupWithoutRolesIsLeftAlone() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        for room in crew.rooms.rooms.values where room.kind != .doc {
            #expect(room.rules.eventsDefault == 0 && room.rules.invite == 75 && room.rules.kick == 75)
        }
        // Said once each, not at every load.
        let count = crew.rooms.rooms[crew.room]?.timeline.count
        await crew.everyoneUpdates()
        #expect(crew.rooms.rooms[crew.room]?.timeline.count == count)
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

    @Test func aRoleThatInvitesBringsPeopleInOnlyAsFarAsAnAdminLets() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        _ = try await lead(crew, people: .invite)
        #expect(crew.rooms.rooms[crew.room]?.rules.invite == 55)
        #expect(crew.rooms.rooms[crew.room]?.levels["sam"] == 55)
        // An app from before custom roles takes it for a Member.
        #expect(GroupRole(level: 55) == .member && GroupRole(level: 60) == .member)

        let sam = await crew.open("sam")
        #expect(await sam.inviteWithRole("jo", to: try crew.group("sam")))
        #expect(crew.rooms.rooms[crew.room]?.invited.contains("jo") == true)
        #expect((crew.rooms.rooms[crew.room]?.levels["jo"] ?? 0) == 0)
        #expect(!crew.isIn("jo", try crew.channel("gear")))
        #expect(await sam.removeWithRole(try crew.member("leo", on: "sam"), from: try crew.group("sam")) == false)

        await crew.open("dana")
        #expect(crew.rooms.rooms[crew.room]?.levels["jo"] == 50)
        #expect(crew.isIn("jo", try crew.channel("gear")))
        #expect(try crew.group("dana").roles.invited.isEmpty)
    }

    @Test func aFormerAdminComesBackWithNothing() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        _ = try await lead(crew, people: .invite)
        // Dana leaves; the room still has their level.
        #expect(await crew.phone("dana").leave(try crew.group("dana")))
        #expect(crew.rooms.rooms[crew.room]?.levels["dana"] == 75)
        await crew.open("mckay")
        #expect(crew.rooms.rooms[crew.room]?.levels["dana"] == 0)
    }

    @Test func invitingWaitsWhileAFormerAdminsLevelIsLeft() async throws {
        let roster = [GroupMember(username: "mckay", role: .owner), GroupMember(username: "leo", role: .admin)]
        var roles = GroupRoles()
        _ = roles.take(.role(GroupCustomRole(name: "Trail lead", people: .invite)), from: "mckay", levels: ["mckay": 100])
        #expect(roles.list.count == 1)
        let rules = RoomPowerSettings(eventsDefault: 0, users: ["leo": 75, "dana": 75])
        let admin = GroupRolePlan.groupRoom(roster, levels: ["mckay": 100, "leo": 75], rules: rules, roles: roles, mine: 75)
        #expect(admin.needsOwner && admin.change.invite == nil)
        let owner = GroupRolePlan.groupRoom(roster, levels: ["mckay": 100, "leo": 75], rules: rules, roles: roles, mine: 100)
        #expect(owner.change.users == ["dana": 0] && owner.change.invite == 55 && !owner.needsOwner)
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
