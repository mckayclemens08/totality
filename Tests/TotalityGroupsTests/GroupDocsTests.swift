import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite("Group docs foundation")
struct GroupDocsTests {
    private let docID = UUID(uuidString: "A4E8F1B2-3C5D-4E6F-8A9B-0C1D2E3F4A5B")!

    private func makeDocPayload(kind: String = "doc", id: UUID, title: String? = "Studio Lease Terms", text: String? = "Key pickup is Friday at 9 AM.") throws -> String {
        var object: [String: Any] = ["v": 1, "kind": kind, "docID": id.uuidString]
        if let title { object["title"] = title }
        if let text {
            object["blocks"] = [["id": UUID().uuidString, "order": 1.0, "text": text, "rev": 1, "deleted": false]]
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: .sortedKeys), as: UTF8.self)
    }

    private func makeListPayload(kind: String = "list", id: UUID, name: String = "Move-in Checklist") throws -> String {
        let nowMs = Int64(Date(timeIntervalSince1970: 1_800_000_000).timeIntervalSince1970 * 1000)
        let list: [String: Any] = [
            "id": id.uuidString,
            "name": name,
            "kind": "project",
            "headings": [],
            "status": "active",
            "isPinned": false,
            "order": 0,
            "createdAt": nowMs,
            "updatedAt": nowMs,
        ]
        let object: [String: Any] = ["v": 1, "kind": kind, "list": list]
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: .sortedKeys), as: UTF8.self)
    }

    @Test func ownerPoolTopUpCreatesTwoAdminOnlyRoomsAndNonOwnerCannot() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))

        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        let group = try #require(owner.group(room))
        #expect(group.docPool.count == 2)
        #expect(group.docs.isEmpty)

        for pool in group.docPool {
            let r = try #require(rooms.rooms[pool.room])
            #expect(r.kind == .doc)
            #expect(r.levels == ["ana": 75])
            #expect(!r.invited.contains("sam") && !r.joined.contains("sam"))
            #expect(r.powerSettingsHistory.first?.eventsDefault == 25)
            #expect(r.powerSettingsHistory.first?.events["m.room.join_rules"] == 100)
            #expect(r.powerSettingsHistory.first?.events["m.room.history_visibility"] == 100)
            #expect(r.powerSettingsHistory.first?.events["m.room.name"] == 100)
            #expect(r.powerSettingsHistory.first?.events["m.room.topic"] == 100)
            #expect(Group.binding(try await rooms.historyForAccessCheck(of: pool.room), to: room, owner: "mckay", target: .doc) == .bound)
        }

        // Non-owner cannot top up pool.
        rooms.me = "ana"
        try await rooms.accept(room)
        let admin = GroupsModel(rooms: rooms)
        await admin.load()
        #expect(await admin.topUpDocPool(in: try current(admin, room)) == false)
        #expect(admin.group(room)?.docPool.count == 2)
    }

    @Test func poolClaimRaceWinnerInTimelineOrderAndLoserTakesNextRoom() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("eli", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))

        rooms.me = "ana"
        try await rooms.accept(room)
        let anaModel = GroupsModel(rooms: rooms)
        await anaModel.load()

        rooms.me = "eli"
        try await rooms.accept(room)
        let eliModel = GroupsModel(rooms: rooms)
        await eliModel.load()

        let poolRooms = try #require(owner.group(room)).docPool.map(\.room)
        #expect(poolRooms.count == 2)

        // When Ana tries to claim the first pool room, Eli's claim lands right before hers in timeline order.
        let eliDocID = UUID()
        var raced = false
        rooms.beforeDocClaimPost = { targetRoom, post in
            guard targetRoom == room, !raced, post.room == poolRooms[0] else { return }
            raced = true
            let eliClaim = GroupPost.doc(poolRooms[0], docKind: .list, restricted: false, order: 0, docID: eliDocID)
            rooms.post(try! eliClaim.encoded(), to: room, as: "eli")
        }

        rooms.me = "ana"
        let anaGroup = try #require(anaModel.group(room))
        let anaWonRoomResult = await anaModel.createDoc(
            kind: .reader,
            restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: anaGroup
        )
        let anaWonRoom = try #require(anaWonRoomResult)

        // Ana lost poolRooms[0] to Eli and automatically claimed poolRooms[1].
        #expect(anaWonRoom == poolRooms[1])
        #expect(rooms.rooms[anaWonRoom]?.sessionRotations == 1)
        let updated = try #require(anaModel.group(room))
        #expect(updated.docPool.isEmpty)
        #expect(updated.docs.first(where: { $0.room == poolRooms[0] })?.docID == eliDocID)
        #expect(updated.docs.first(where: { $0.room == poolRooms[0] })?.docKind == .list)
        #expect(updated.docs.first(where: { $0.room == poolRooms[1] })?.docKind == .reader)

        // The server lets an admin invite Sam but not raise him, so he can edit once the owner's phone is there.
        #expect(rooms.rooms[anaWonRoom]?.invited.contains("sam") == true)
        #expect(rooms.rooms[anaWonRoom]?.levels["sam"] ?? 0 == 0)
        rooms.me = "mckay"
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[anaWonRoom]?.levels["sam"] == GroupRole.member.rawValue)
        rooms.me = "ana"

        // Empty pool reports the owner-online message.
        rooms.beforeDocClaimPost = nil
        #expect(await anaModel.createDoc(kind: .reader, in: updated) == nil)
        #expect(anaModel.notice == "New docs are ready again once the owner's phone is online.")
    }

    /// The owner's phone raises people only for access the owner set, or that the doc started with. Otherwise an admin could
    /// post any access and have the owner's phone hand it out.
    @Test func theOwnersPhoneNeverRaisesAnyoneForAnAdminsLaterChange() async throws {
        for change in ["none", "grants", "restricted", "default"] {
            let rooms = FakeRooms()
            let owner = GroupsModel(rooms: rooms)
            let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
            #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
            #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
            #expect(await owner.topUpDocPool(in: try current(owner, room)))
            let isDefault = change == "default"
            if isDefault { #expect(await owner.setDocDefault(.view, in: try current(owner, room))) }

            rooms.me = "ana"
            try await rooms.accept(room)
            let ana = GroupsModel(rooms: rooms)
            await ana.load()
            let first = GroupDocGrants(roleGrants: [.member: change == "none" ? .edit : .view])
            let made = await ana.createDoc(
                kind: .reader, restricted: !isDefault, grants: isDefault ? nil : first,
                initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room)
            )
            let doc = try #require(made)
            let listed = try #require(ana.group(room)?.docs.first { $0.room == doc })
            switch change {
            case "grants":
                rooms.post(try GroupDocGrantsPost(grants: GroupDocGrants(roleGrants: [.member: .edit])).encoded(), to: doc, as: "ana")
            case "restricted":
                let open = GroupPost.doc(doc, docKind: .reader, restricted: false, order: listed.order, docID: listed.docID)
                rooms.post(try open.encoded(), to: room, as: "ana")
            case "default":
                let header = GroupPost.group(name: "Studio North", template: .empty, showStatus: false, docDefault: .edit)
                rooms.post(try header.encoded(), to: room, as: "ana")
            default: break
            }

            rooms.me = "mckay"
            await owner.load()
            await owner.docLevelsTask?.value
            #expect(rooms.rooms[doc]?.levels["sam"] ?? 0 == (change == "none" ? GroupRole.member.rawValue : 0), "\(change)")
        }
    }

    /// A restriction made on the owner's other phone while this one is raising people wins.
    @Test func aRestrictionMadeMeanwhileWinsOverRaising() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        let listed = try #require(ana.group(room)?.docs.first { $0.room == doc })

        rooms.me = "mckay"
        var restricted = false
        rooms.beforeFreshMembers = { asked in
            guard asked == doc, !restricted else { return }
            restricted = true
            let view = GroupDocGrantsPost(grants: GroupDocGrants(roleGrants: [.member: .view]))
            rooms.post(try! view.encoded(), to: doc, as: "mckay")
            let post = GroupPost.doc(doc, docKind: .reader, restricted: true, order: listed.order, docID: listed.docID)
            rooms.post(try! post.encoded(), to: room, as: "mckay")
        }
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(restricted)
        #expect(rooms.rooms[doc]?.levels["sam"] ?? 0 == 0)
    }

    /// The same, when the phone goes offline before it can look again.
    @Test func aRaiseThatCouldntBeReadBackIsCheckedNextTime() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        let listed = try #require(ana.group(room)?.docs.first { $0.room == doc })

        rooms.me = "mckay"
        rooms.afterSetLevel = { changed in
            guard changed == doc, !rooms.offline else { return }
            let view = GroupDocGrantsPost(grants: GroupDocGrants(roleGrants: [.member: .view]))
            rooms.post(try! view.encoded(), to: doc, as: "mckay")
            let post = GroupPost.doc(doc, docKind: .reader, restricted: true, order: listed.order, docID: listed.docID)
            rooms.post(try! post.encoded(), to: room, as: "mckay")
            rooms.offline = true
        }
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.offline)
        #expect(rooms.rooms[doc]?.levels["sam"] == GroupRole.member.rawValue)

        rooms.afterSetLevel = nil
        rooms.offline = false
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels["sam"] ?? 0 == 0)
        #expect(owner.uncheckedRaises.isEmpty)
    }

    /// The same, when the app is closed before it can look again.
    @Test func aRaiseIsCheckedAfterTheAppIsReopened() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = UUID()
        defer { GroupsModel.discardNames(for: account) }
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms, defaults: defaults, accountID: account)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        rooms.me = "mckay"
        let listed = try #require(ana.group(room)?.docs.first { $0.room == doc })
        rooms.afterSetLevel = { changed in
            guard changed == doc, !rooms.offline else { return }
            let view = GroupDocGrantsPost(grants: GroupDocGrants(roleGrants: [.member: .view]))
            rooms.post(try! view.encoded(), to: doc, as: "mckay")
            let post = GroupPost.doc(doc, docKind: .reader, restricted: true, order: listed.order, docID: listed.docID)
            rooms.post(try! post.encoded(), to: room, as: "mckay")
            rooms.offline = true
        }
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels["sam"] == GroupRole.member.rawValue)

        rooms.afterSetLevel = nil
        rooms.offline = false
        let reopened = GroupsModel(rooms: rooms, defaults: defaults, accountID: account)
        #expect(!reopened.uncheckedRaises.isEmpty)
        await reopened.load()
        await reopened.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels["sam"] ?? 0 == 0)
        #expect(reopened.uncheckedRaises.isEmpty)
        #expect(GroupsModel(rooms: rooms, defaults: defaults, accountID: account).uncheckedRaises.isEmpty)
    }

    /// Not being able to read a doc's access is no reason to take away what someone holds.
    @Test func nothingIsTakenBackWhileTheAccessCantBeRead() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        rooms.me = "mckay"
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels["sam"] == GroupRole.member.rawValue)

        // As if a change made here had failed, and another phone then gave the same.
        owner.uncheckedRaises = [doc: ["sam": GroupRole.member.rawValue]]
        rooms.rooms[room]?.timeline.append(.unreadable(id: "gap", sender: "mckay", date: .now))
        let listed = try #require(owner.group(room)?.docs.first { $0.room == doc } ?? ana.group(room)?.docs.first { $0.room == doc })
        #expect(await owner.raiseDocLevels(listed, in: try #require(ana.group(room))) == false)
        #expect(rooms.rooms[doc]?.levels["sam"] == GroupRole.member.rawValue)
        #expect(!owner.uncheckedRaises.isEmpty)
    }

    /// A change the server refused isn't remembered as given, so the same access from another phone stays.
    @Test func aRaiseThatFailedIsNotTakenBackLater() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        rooms.me = "mckay"
        rooms.failLevel.insert(doc)
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels["sam"] ?? 0 == 0)
        #expect(owner.uncheckedRaises.isEmpty)

        rooms.failLevel.remove(doc)
        try await rooms.setLevel(GroupRole.member.rawValue, for: "sam", in: doc)
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels["sam"] == GroupRole.member.rawValue)
    }

    /// A clear no from the server is enough on its own, without reading anything back.
    @Test func aRefusedRaiseIsForgottenEvenOffline() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        rooms.me = "mckay"
        rooms.refuseLevelThenGoOffline = true
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.offline)
        #expect(owner.uncheckedRaises.isEmpty)
    }

    /// Two people hold too much, and one of them can't be changed. The other still is, whoever comes first.
    @Test(arguments: ["sam", "priya"]) func oneThatCantBeTakenBackDoesntStopTheOther(stuck: String) async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.invite("priya", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        rooms.me = "mckay"
        let listed = try #require(ana.group(room)?.docs.first { $0.room == doc })
        await owner.load()
        await owner.docLevelsTask?.value
        let other = stuck == "sam" ? "priya" : "sam"
        #expect(rooms.rooms[doc]?.levels[other] == GroupRole.member.rawValue)

        let view = GroupDocGrantsPost(grants: GroupDocGrants(roleGrants: [.member: .view]))
        rooms.post(try view.encoded(), to: doc, as: "mckay")
        let post = GroupPost.doc(doc, docKind: .reader, restricted: true, order: listed.order, docID: listed.docID)
        rooms.post(try post.encoded(), to: room, as: "mckay")
        rooms.failLevelFor = [stuck]
        owner.uncheckedRaises = [doc: ["sam": GroupRole.member.rawValue, "priya": GroupRole.member.rawValue]]
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels[other] ?? 0 == 0)
        #expect(owner.uncheckedRaises == [doc: [stuck: GroupRole.member.rawValue]])
    }

    /// Access someone else gives a person while another's is being taken back stays theirs.
    @Test func takingBackNeverOverwritesANewerChange() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.invite("priya", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        rooms.me = "mckay"
        let listed = try #require(ana.group(room)?.docs.first { $0.room == doc })
        await owner.load()
        await owner.docLevelsTask?.value

        let view = GroupDocGrantsPost(grants: GroupDocGrants(roleGrants: [.member: .view]))
        rooms.post(try view.encoded(), to: doc, as: "mckay")
        let post = GroupPost.doc(doc, docKind: .reader, restricted: true, order: listed.order, docID: listed.docID)
        rooms.post(try post.encoded(), to: room, as: "mckay")
        owner.uncheckedRaises = [doc: ["sam": GroupRole.member.rawValue, "priya": GroupRole.member.rawValue]]
        var changed: String?
        rooms.beforeLevel = { _, who in
            rooms.beforeLevel = nil
            let other = who == "sam" ? "priya" : "sam"
            rooms.rooms[doc]?.levels[other] = GroupRole.admin.rawValue
            changed = other
        }
        await owner.load()
        await owner.docLevelsTask?.value
        let other = try #require(changed)
        #expect(rooms.rooms[doc]?.levels[other] == GroupRole.admin.rawValue)
        #expect(rooms.rooms[doc]?.levels[other == "sam" ? "priya" : "sam"] ?? 0 == 0)
    }

    /// Someone who can't be given access doesn't stop access being taken back from someone else.
    @Test func aRaiseThatKeepsFailingDoesntHoldUpTakingBack() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        rooms.me = "mckay"
        let listed = try #require(ana.group(room)?.docs.first { $0.room == doc })
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels["sam"] == GroupRole.member.rawValue)

        // Restricted to the admin alone, who has been given nothing yet and can't be.
        let view = GroupDocGrantsPost(grants: GroupDocGrants(roleGrants: [.admin: .edit, .member: .view]))
        rooms.post(try view.encoded(), to: doc, as: "mckay")
        let post = GroupPost.doc(doc, docKind: .reader, restricted: true, order: listed.order, docID: listed.docID)
        rooms.post(try post.encoded(), to: room, as: "mckay")
        rooms.rooms[doc]?.levels["ana"] = 0
        rooms.failLevelFor = ["ana"]
        owner.uncheckedRaises = [doc: ["sam": GroupRole.member.rawValue]]
        for _ in 0..<2 {
            await owner.load()
            await owner.docLevelsTask?.value
        }
        #expect(rooms.rooms[doc]?.levels["sam"] ?? 0 == 0)
        #expect(owner.uncheckedRaises.isEmpty)
    }

    /// One still to be checked is looked at on the next load, even when nobody joined or left since.
    @Test func aRaiseIsCheckedThoughTheGroupIsUnchanged() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        rooms.me = "ana"
        try await rooms.accept(room)
        let ana = GroupsModel(rooms: rooms)
        await ana.load()
        let made = await ana.createDoc(kind: .reader, initialPayloads: { [self] id in [try makeDocPayload(id: id)] }, in: try current(ana, room))
        let doc = try #require(made)
        rooms.me = "mckay"
        let listed = try #require(ana.group(room)?.docs.first { $0.room == doc })
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels["sam"] == GroupRole.member.rawValue)
        #expect(owner.uncheckedRaises.isEmpty)

        let view = GroupDocGrantsPost(grants: GroupDocGrants(roleGrants: [.member: .view]))
        rooms.post(try view.encoded(), to: doc, as: "mckay")
        let post = GroupPost.doc(doc, docKind: .reader, restricted: true, order: listed.order, docID: listed.docID)
        rooms.post(try post.encoded(), to: room, as: "mckay")
        owner.uncheckedRaises = [doc: ["sam": GroupRole.member.rawValue]]
        await owner.load()
        await owner.docLevelsTask?.value
        #expect(rooms.rooms[doc]?.levels["sam"] ?? 0 == 0)
        #expect(owner.uncheckedRaises.isEmpty)
    }

    /// After a post nobody could read, an admin's listing can't open a doc the owner restricted. The owner still can.
    @Test func aGapNeverLetsAnAdminOpenARestrictedDoc() throws {
        let id = "!doc:totality"
        let header = try GroupPost.group(name: "Studio North", template: .empty, showStatus: false).encoded()
        func listing(_ restricted: Bool) throws -> String {
            try GroupPost.doc(id, docKind: .reader, restricted: restricted, order: 0, docID: docID).encoded()
        }
        func snapshot(_ restricted: Bool, pool: Bool = false) throws -> String {
            var post = GroupPost(kind: .snapshot, name: "Studio North", template: .empty, entries: [])
            post.docs = [.init(room: id, docKind: pool ? nil : .reader, restricted: restricted, pool: pool, order: 0, docID: pool ? nil : docID)]
            return try post.encoded()
        }
        func read(_ later: [(String, String)]) throws -> Group {
            let events: [SharedRoomEvent] = [
                .roles(["mckay": 100, "ana": 75]),
                .post(id: "g", sender: "mckay", date: .now, body: header),
                .post(id: "d", sender: "mckay", date: .now, body: try listing(true)),
                .unreadable(id: "gap", sender: "ana", date: .now),
            ] + later.enumerated().map { .post(id: "l\($0.offset)", sender: $0.element.0, date: .now, body: $0.element.1) }
            return try #require(Group.reading(SharedRoomHistory(events: events, members: [], isEncrypted: true), room: "!g:totality"))
        }
        #expect(try read([("ana", snapshot(false))]).docs.map(\.restricted) == [true])
        #expect(try read([("ana", listing(false))]).docs.map(\.restricted) == [true])
        #expect(try read([("ana", snapshot(false)), ("ana", listing(false))]).docs.map(\.restricted) == [true])
        #expect(try read([("ana", snapshot(false, pool: true))]).docs.isEmpty)
        #expect(try read([("mckay", snapshot(false))]).docs.map(\.restricted) == [false])
        #expect(try read([("ana", snapshot(false)), ("mckay", listing(false))]).docs.map(\.restricted) == [false])
    }

    /// X80: one person who can't be changed doesn't stop the others, and trying again finishes the job.
    @Test func aPartlySavedAccessChangeNamesWhoFailedAndRetriesOnlyThem() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        for name in ["priya", "sam"] { #expect(await owner.invite(name, as: .member, to: try current(owner, room))) }
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        let group = try current(owner, room)
        let made = await owner.createDoc(
            kind: .reader, restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id, title: "Winter gear")] }, in: group
        )
        let docRoom = try #require(made)
        let doc = try #require(try current(owner, room).docs.first { $0.room == docRoom })
        let before = try await owner.docAccessSnapshot(doc, in: try current(owner, room))
        let grants = GroupDocGrants(roleGrants: before.grants.roleGrants, userGrants: ["priya": .comment, "sam": .noAccess])

        rooms.ignoreKick = ["sam"]
        #expect(await owner.saveDocAccess(grants, for: before, in: try current(owner, room)) == false)
        let report = try #require(owner.accessReport)
        #expect(report.changes.map(\.username) == ["priya", "sam"])
        #expect(report.failed.map(\.username) == ["sam"])
        #expect(report.summary == "1 of 2 changes saved")
        #expect(rooms.rooms[docRoom]?.levels["priya"] == 25)
        #expect(try current(owner, room).docs.first { $0.room == docRoom }?.restricted == false,
                "a doc someone excluded can still open isn't listed as restricted")

        rooms.ignoreKick = []
        #expect(await owner.retryAccess(report, for: before, in: try current(owner, room)))
        let after = try #require(owner.accessReport)
        #expect(after.failed.isEmpty && after.changes.map(\.username) == ["priya", "sam"])
        #expect(after.summary == "All 2 changes saved")
        #expect(rooms.rooms[docRoom]?.invited.contains("sam") == false)
        #expect(try current(owner, room).docs.first { $0.room == docRoom }?.restricted == true)
    }

    @Test func restrictedDocIsolatedFromInviteSetRoleAndDocDefault() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))

        let inheritedRoomResult = await owner.createDoc(
            kind: .reader, restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id, title: "Shared Calendar Notes")] },
            in: try current(owner, room)
        )
        let inheritedRoom = try #require(inheritedRoomResult)
        let restrictedRoomResult = await owner.createDoc(
            kind: .list, restricted: true,
            grants: GroupDocGrants(userGrants: [:]),
            initialPayloads: { [self] id in [try makeListPayload(id: id, name: "Founder Budget")] },
            in: try current(owner, room)
        )
        let restrictedRoom = try #require(restrictedRoomResult)

        // Inviting a new member and a new admin touches only the inherited doc, never the restricted doc.
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.invite("dana", as: .admin, to: try current(owner, room)))
        #expect(rooms.rooms[inheritedRoom]?.invited.contains("sam") == true)
        #expect(rooms.rooms[inheritedRoom]?.invited.contains("dana") == true)
        #expect(rooms.rooms[restrictedRoom]?.invited.contains("sam") == false)
        #expect(rooms.rooms[restrictedRoom]?.invited.contains("dana") == false)
        #expect(rooms.rooms[restrictedRoom]?.joined.contains("sam") == false)
        #expect(rooms.rooms[restrictedRoom]?.joined.contains("dana") == false)

        // Promoting priya to admin leaves the restricted doc untouched.
        let priya = try #require(owner.group(room)?.members.first { $0.username == "priya" })
        #expect(await owner.setRole(.admin, for: priya, in: try current(owner, room)))
        #expect(rooms.rooms[inheritedRoom]?.levels["priya"] == 75)
        #expect(rooms.rooms[restrictedRoom]?.invited.contains("priya") == false)
        #expect(rooms.rooms[restrictedRoom]?.levels["priya"] == nil)

        // Changing docDefault updates inherited doc for members, leaves restricted doc untouched.
        #expect(await owner.setDocDefault(.comment, in: try current(owner, room)))
        #expect(rooms.rooms[inheritedRoom]?.levels["sam"] == 25)
        #expect(rooms.rooms[restrictedRoom]?.levels["sam"] == nil)

        // Re-reading fresh group history skips a doc that was concurrently restricted right before invite.
        let extra = try #require(await owner.topUpDocPool(in: try current(owner, room)) ? owner.group(room)?.docPool.first : nil)
        let concurrentID = UUID()
        let listing = GroupPost.doc(extra.room, docKind: .reader, restricted: false, order: 4, docID: concurrentID)
        try await rooms.post(listing.encoded(), to: room)
        await owner.load()
        // Flip the listing to restricted right before invite reads fresh history for that doc.
        let restrictedFlip = GroupPost.doc(extra.room, docKind: .reader, restricted: true, order: 4, docID: concurrentID)
        rooms.post(try restrictedFlip.encoded(), to: room, as: "mckay")
        #expect(await owner.invite("jordan", as: .member, to: try current(owner, room)))
        #expect(rooms.rooms[extra.room]?.invited.contains("jordan") == false)
    }

    @Test func adminVsAdminRestrictAndSetDocAccessFailClosed() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .admin, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))

        let docRoomResult = await owner.createDoc(
            kind: .reader, restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: try current(owner, room)
        )
        let docRoom = try #require(docRoomResult)

        rooms.me = "ana"
        try await rooms.accept(room)
        try await rooms.accept(docRoom)
        rooms.me = "sam"
        try await rooms.accept(room)
        try await rooms.accept(docRoom)

        rooms.me = "ana"
        let admin = GroupsModel(rooms: rooms)
        await admin.load()
        let group = try #require(admin.group(room))
        let doc = try #require(group.docs.first { $0.room == docRoom })
        let beforeTimeline = rooms.rooms[room]?.timeline

        // Admin ana cannot restrict the doc in a way that removes or lowers admin sam.
        let excludeSam = GroupDocGrants(userGrants: ["ana": .edit, "sam": .noAccess])
        #expect(await admin.restrict(doc, grants: excludeSam, in: group) == false)
        #expect(rooms.rooms[room]?.timeline == beforeTimeline)
        #expect(rooms.rooms[docRoom]?.joined.contains("sam") == true)

        let lowerSam = GroupDocGrants(userGrants: ["ana": .edit, "sam": .view])
        #expect(await admin.restrict(doc, grants: lowerSam, in: group) == false)
        #expect(rooms.rooms[docRoom]?.levels["sam"] == 75)

        // Owner CAN restrict and exclude sam, and fails closed if kick doesn't stick.
        rooms.me = "mckay"
        await owner.load()
        rooms.ignoreKick = ["sam"]
        #expect(await owner.restrict(doc, grants: excludeSam, in: try current(owner, room)) == false)
        #expect(owner.group(room)?.docs.first?.restricted == false)

        rooms.ignoreKick = []
        #expect(await owner.restrict(doc, grants: excludeSam, in: try current(owner, room)))
        #expect(owner.group(room)?.docs.first?.restricted == true)
        #expect(rooms.rooms[docRoom]?.joined.contains("sam") == false)
        #expect((rooms.rooms[docRoom]?.sessionRotations ?? 0) >= 2)
    }

    @Test func guestsAreKickedBeforeRestoringInheritance() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        // Invite Lee directly as a guest in the group room.
        try await rooms.invite("lee", level: GroupRole.guest.rawValue, to: room)
        rooms.me = "lee"
        try await rooms.accept(room)
        rooms.me = "mckay"
        #expect(await owner.topUpDocPool(in: try current(owner, room)))

        let grants = GroupDocGrants(userGrants: ["lee": .comment])
        let docRoomResult = await owner.createDoc(
            kind: .reader, restricted: true, grants: grants,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: try current(owner, room)
        )
        let docRoom = try #require(docRoomResult)
        rooms.me = "lee"
        try await rooms.accept(docRoom)
        rooms.me = "mckay"
        await owner.load()
        let doc = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        #expect(rooms.rooms[docRoom]?.levels["lee"] == 25)

        // If kicking the guest fails, restoreInheritance fails closed before posting restricted: false or any snapshot.
        rooms.failKick = [docRoom]
        let groupTimelineBefore = rooms.rooms[room]?.timeline
        let docTimelineBefore = rooms.rooms[docRoom]?.timeline
        #expect(await owner.restoreInheritance(doc, snapshotPayloads: { _ in ["snap"] }, in: try current(owner, room)) == false)
        #expect(rooms.rooms[room]?.timeline == groupTimelineBefore)
        #expect(rooms.rooms[docRoom]?.timeline == docTimelineBefore)

        rooms.failKick = []
        let restoredGroup = try current(owner, room)
        let restored = await owner.restoreInheritance(doc, snapshotPayloads: { _ in
            [try makeDocPayload(kind: "snapshot", id: doc.docID ?? docID)]
        }, in: restoredGroup)
        #expect(restored)
        #expect(rooms.rooms[docRoom]?.joined.contains("lee") == false)
        #expect(owner.group(room)?.docs.first?.restricted == false)
    }

    @Test func forgedPowerLevelOrPinnedStateVoidsDoc() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))

        let docRoomResult = await owner.createDoc(
            kind: .reader, restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: try current(owner, room)
        )
        let docRoom = try #require(docRoomResult)
        let group = try #require(owner.group(room))
        let doc = try #require(group.docs.first { $0.room == docRoom })

        // Valid before tampering.
        let valid = try await owner.readDoc(doc, in: group)
        #expect(!valid.isVoided)

        // Case 1: changing events_default away from 25 voids the doc.
        var badSettings = rooms.rooms[docRoom]!.powerSettingsHistory.last!
        badSettings.eventsDefault = 0
        rooms.rooms[docRoom]!.powerSettingsHistory.append(badSettings)
        await #expect(throws: SharedRoomError.failed(GroupDocReplay.voidMessage)) {
            _ = try await owner.readDoc(doc, in: group)
        }

        // Case 2: unpinning join_rules from 100 voids the doc.
        rooms.rooms[docRoom]!.powerSettingsHistory.removeLast()
        var unpinned = rooms.rooms[docRoom]!.powerSettingsHistory.last!
        unpinned.events["m.room.join_rules"] = 50
        rooms.rooms[docRoom]!.powerSettingsHistory.append(unpinned)
        await #expect(throws: SharedRoomError.failed(GroupDocReplay.voidMessage)) {
            _ = try await owner.readDoc(doc, in: group)
        }

        // Case 3: giving a Member 75 (exceeding roster) voids the doc.
        rooms.rooms[docRoom]!.powerSettingsHistory.removeLast()
        var raisedMember = rooms.rooms[docRoom]!.powerSettingsHistory.last!
        raisedMember.users["sam"] = 75
        rooms.rooms[docRoom]!.powerSettingsHistory.append(raisedMember)
        await #expect(throws: SharedRoomError.failed(GroupDocReplay.voidMessage)) {
            _ = try await owner.readDoc(doc, in: group)
        }

        // Case 4: touching join_rules / history_visibility / name / topic voids the doc.
        rooms.rooms[docRoom]!.powerSettingsHistory.removeLast()
        rooms.rooms[docRoom]!.touchedPinnedState = true
        await #expect(throws: SharedRoomError.failed(GroupDocReplay.voidMessage)) {
            _ = try await owner.readDoc(doc, in: group)
        }
    }

    @Test func cutShortHistoryAuthorityAndPostGapSnapshotRule() throws {
        // Without reachedStart, non-creator levels before the first real .roles event have no authority,
        // and any non-snapshot post before a >= 75 snapshot is refused.
        let create = try makeDocPayload(id: docID, title: "Quarterly Plan")
        let snapshot = try makeDocPayload(kind: "snapshot", id: docID, title: "Quarterly Plan", text: "Baseline")
        let edit = try makeDocPayload(kind: "blocks", id: docID, title: nil, text: "Edit after snapshot")
        var cutShort = SharedRoomHistory.reading(
            timeline: [
                .post(id: "e1", sender: "ana", date: .now, body: snapshot),
            ],
            creators: ["mckay"],
            members: [SharedRoomMember(username: "mckay", level: 100), SharedRoomMember(username: "ana", level: 75)],
            reachedStart: false
        )
        cutShort.reachedStart = false
        let beforeRealRoles = GroupDocReplay.replay(cutShort, owner: "mckay")
        #expect(!beforeRealRoles.isComplete)
        #expect(beforeRealRoles.refused == 1)

        // Even the creator's non-snapshot post is refused when reachedStart is false.
        let ownerNonSnapshot = SharedRoomHistory.reading(
            timeline: [
                .post(id: "e1", sender: "mckay", date: .now, body: create),
            ],
            creators: ["mckay"],
            members: [SharedRoomMember(username: "mckay", level: 100), SharedRoomMember(username: "ana", level: 75)],
            reachedStart: false
        )
        let ownerNonSnapshotResult = GroupDocReplay.replay(ownerNonSnapshot, owner: "mckay")
        #expect(!ownerNonSnapshotResult.isComplete)
        #expect(ownerNonSnapshotResult.refused == 1)

        // Creator's >= 75 snapshot before the first real .roles event counts and clears the cut-short gap.
        let ownerCutShort = SharedRoomHistory.reading(
            timeline: [
                .post(id: "e1", sender: "mckay", date: .now, body: snapshot),
                .post(id: "e2", sender: "mckay", date: .now, body: edit),
            ],
            creators: ["mckay"],
            members: [SharedRoomMember(username: "mckay", level: 100), SharedRoomMember(username: "ana", level: 75)],
            reachedStart: false
        )
        let ownerAccepted = GroupDocReplay.replay(ownerCutShort, owner: "mckay")
        #expect(ownerAccepted.isComplete)
        #expect(ownerAccepted.docID == docID)
        #expect(ownerAccepted.acceptedEventIDs == ["e1", "e2"])

        // After a real .roles event when reachedStart is false, edits and level-50 snapshots are refused until >= 75 snapshot.
        let editorSnapEarly = try makeDocPayload(kind: "snapshot", id: docID, title: "Editor", text: "Unverified")
        let adminSnap = try makeDocPayload(kind: "snapshot", id: docID, title: "Admin copy", text: "From admin")
        let cutShortWithRoles = SharedRoomHistory(
            events: [
                // In cut-short history the first roles event is the synthetic opening (creators only).
                .roles(["mckay": 100]),
                .roles(["mckay": 100, "ana": 75, "sam": 50]),
                .post(id: "p0", sender: "sam", date: .now, body: editorSnapEarly),
                .post(id: "p1", sender: "sam", date: .now, body: edit),
                .post(id: "p2", sender: "ana", date: .now, body: adminSnap),
                .post(id: "p3", sender: "sam", date: .now, body: edit),
            ],
            members: [],
            isEncrypted: true
        )
        var cutShortHistory = cutShortWithRoles
        cutShortHistory.reachedStart = false
        let cutShortReplayed = GroupDocReplay.replay(cutShortHistory, expectedDocID: docID, owner: "mckay")
        #expect(cutShortReplayed.acceptedEventIDs == ["p2", "p3"])
        #expect(cutShortReplayed.refused == 2)

        // After a gap (.unreadable), an editor's (50) snapshot and edits are dropped until a >= 75 snapshot lands.
        let editorSnap = try makeDocPayload(kind: "snapshot", id: docID, title: "Editor copy", text: "From editor")
        let gapHistory = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "ana": 75, "sam": 50]),
                .unreadable(id: "u1", sender: "mckay", date: .now),
                .post(id: "p1", sender: "sam", date: .now, body: edit),
                .post(id: "p2", sender: "sam", date: .now, body: editorSnap),
                .post(id: "p3", sender: "ana", date: .now, body: adminSnap),
                .post(id: "p4", sender: "sam", date: .now, body: edit),
            ],
            members: [],
            isEncrypted: true
        )
        let replayed = GroupDocReplay.replay(gapHistory, expectedDocID: docID, owner: "mckay")
        #expect(replayed.acceptedEventIDs == ["p3", "p4"])
        #expect(replayed.refused == 2)
    }

    /// The room is set up while only its owner is in it, so nobody else can open what was posted then.
    @Test func aDocIsWholeFromItsOwnFirstPost() throws {
        let create = try makeDocPayload(id: docID, title: "Trail notes")
        let edit = try makeDocPayload(kind: "blocks", id: docID, title: nil, text: "Boots.")
        func reading(_ events: [SharedRoomEvent], reachedStart: Bool = true) -> GroupDocReplay {
            var history = SharedRoomHistory(events: [.roles(["mckay": 100, "ana": 75, "sam": 50])] + events, members: [], isEncrypted: true)
            history.reachedStart = reachedStart
            return GroupDocReplay.replay(history, expectedDocID: docID, owner: "mckay")
        }
        let setUp = SharedRoomEvent.unreadable(id: "u1", sender: "mckay", date: .now)

        let whole = reading([setUp, .post(id: "p1", sender: "ana", date: .now, body: create), .post(id: "p2", sender: "sam", date: .now, body: edit)])
        #expect(whole.isComplete)
        #expect(!whole.hasUncoveredGap)
        #expect(!whole.hasUnreadable)
        #expect(whole.acceptedEventIDs == ["p1", "p2"])
        #expect(!whole.sanitizedHistory.events.contains(setUp))

        // An editor can't start one, and one started already isn't started again past something missing.
        #expect(!reading([setUp, .post(id: "p1", sender: "sam", date: .now, body: create)]).isComplete)
        let missing = reading([
            .post(id: "p1", sender: "mckay", date: .now, body: create), setUp, .post(id: "p2", sender: "mckay", date: .now, body: create),
        ])
        #expect(missing.hasUncoveredGap)
        #expect(missing.acceptedEventIDs == ["p1"])
        // With the start of the room not reached, there may be more of the doc before it.
        #expect(!reading([setUp, .post(id: "p1", sender: "mckay", date: .now, body: create)], reachedStart: false).isComplete)
    }

    @Test func exactNumericLevelsAndDocIDBinding() throws {
        let otherID = UUID()
        let createWrong = try makeDocPayload(id: otherID, title: "Wrong doc")
        let createRight = try makeDocPayload(id: docID, title: "Engineering RFC")
        let edit = try makeDocPayload(kind: "blocks", id: docID, title: nil, text: "Updated architecture section.")
        let comment = try GroupDocCommentPost(targetID: docID, text: "Looks ready for review.").encoded()
        let ask = #"{"v":1,"kind":"askForCopy"}"#
        let close = #"{"v":1,"kind":"close","docID":"\#(docID.uuidString)"}"#

        var history = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "ana": 75, "sam": 50, "nia": 25, "eli": 0]),
                .post(id: "c_sam", sender: "sam", date: .now, body: createRight), // 50 cannot create
                .post(id: "c_wrong", sender: "ana", date: .now, body: createWrong), // mismatches bound docID
                .post(id: "c_ana", sender: "ana", date: .now, body: createRight), // 75 creates
                .post(id: "e_eli", sender: "eli", date: .now, body: edit), // 0 does nothing
                .post(id: "m_eli", sender: "eli", date: .now, body: comment), // 0 cannot comment
                .post(id: "a_eli", sender: "eli", date: .now, body: ask), // 0 cannot askForCopy
                .post(id: "e_nia", sender: "nia", date: .now, body: edit), // 25 cannot edit
                .post(id: "m_nia", sender: "nia", date: .now, body: comment), // 25 comments
                .post(id: "e_sam", sender: "sam", date: .now, body: edit), // 50 edits
                .post(id: "x_sam", sender: "sam", date: .now, body: close), // 50 cannot close
                .post(id: "x_ana", sender: "ana", date: .now, body: close), // 75 closes
            ],
            members: [],
            isEncrypted: true
        )
        history.messageTypes = [
            "m_eli": SharedRoomMarker.groupDocComment,
            "m_nia": SharedRoomMarker.groupDocComment,
        ]
        let replayed = GroupDocReplay.replay(history, expectedDocID: docID, owner: "mckay")
        #expect(replayed.isComplete)
        #expect(replayed.isClosed)
        #expect(replayed.comments.count == 1)
        #expect(replayed.comments.first?.author == "nia")
        #expect(replayed.acceptedEventIDs == ["c_ana", "m_nia", "e_sam", "x_ana"])
        #expect(replayed.refused == 7)
    }

    @Test func noTitlesInGroupRoomPostsAndCacheKeyIncludesRestricted() throws {
        // GroupPost.doc rejects any title/name field.
        let withName = #"{"v":1,"kind":"doc","room":"!doc:totality","name":"Secret Roadmap","order":0,"docKind":"reader","restricted":true}"#
        #expect(GroupPost.decode(withName) == nil)

        let doc = GroupDoc(room: "!doc:totality", docKind: .reader, restricted: false, pool: false, order: 0, docID: docID)
        let restrictedDoc = GroupDoc(room: "!doc:totality", docKind: .reader, restricted: true, pool: false, order: 0, docID: docID)
        let poolDoc = GroupDoc(room: "!doc:totality", docKind: nil, restricted: false, pool: true, order: 0)
        #expect(GroupsModel.docPair("!g:totality", doc) != GroupsModel.docPair("!g:totality", restrictedDoc))
        #expect(GroupsModel.docPair("!g:totality", doc) != GroupsModel.docPair("!g:totality", poolDoc))

        let group = Group(
            room: "!g:totality", name: "Studio North", template: .empty, showStatus: false,
            channels: [], members: [], docs: [restrictedDoc], docPool: [poolDoc]
        )
        let encodedSnapshot = try GroupPost.snapshot(of: group).encoded()
        #expect(!encodedSnapshot.contains("Secret"))
        let decoded = try #require(GroupPost.decode(encodedSnapshot))
        #expect(decoded.docs?.count == 2)
    }

    @Test func removalLeaveAndSetRoleCoverDocAndPoolRooms() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("ana", as: .admin, to: try current(owner, room)))
        #expect(await owner.invite("sam", as: .member, to: try current(owner, room)))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))

        let poolRooms = try #require(owner.group(room)).docPool.map(\.room)
        let docRoomResult = await owner.createDoc(
            kind: .reader, restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: try current(owner, room)
        )
        let docRoom = try #require(docRoomResult)
        let remainingPool = poolRooms[1]

        // Demoting ana from admin to member kicks ana from the remaining pool room.
        let ana = try #require(owner.group(room)?.members.first { $0.username == "ana" })
        #expect(await owner.setRole(.member, for: ana, in: try current(owner, room)))
        #expect(rooms.rooms[remainingPool]?.invited.contains("ana") == false)

        // Promoting sam from member to admin invites sam to the remaining pool room.
        let sam = try #require(owner.group(room)?.members.first { $0.username == "sam" })
        #expect(await owner.setRole(.admin, for: sam, in: try current(owner, room)))
        #expect(rooms.rooms[remainingPool]?.invited.contains("sam") == true)

        // Failing kick in docRoom blocks removing sam from the group room.
        rooms.failKick = [docRoom]
        #expect(await owner.remove(sam, from: try current(owner, room)) == false)
        #expect(rooms.rooms[room]?.invited.contains("sam") == true)
        rooms.failKick = []
        #expect(await owner.remove(sam, from: try current(owner, room)))
        #expect(rooms.rooms[docRoom]?.invited.contains("sam") == false)
        #expect(rooms.rooms[remainingPool]?.invited.contains("sam") == false)

        // Leaving covers doc rooms too.
        rooms.me = "ana"
        try await rooms.accept(room)
        try await rooms.accept(docRoom)
        let anaModel = GroupsModel(rooms: rooms)
        await anaModel.load()
        rooms.failLeave = [docRoom]
        #expect(await anaModel.leave(try current(anaModel, room)) == false)
        #expect(rooms.membership(in: room) == .joined)
        rooms.failLeave = []
        #expect(await anaModel.leave(try current(anaModel, room)))
        #expect(rooms.membership(in: docRoom) == .left)
        #expect(rooms.membership(in: room) == .left)
    }

    @Test func historyForAccessCheckFailsClosedOffline() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        let docRoomResult = await owner.createDoc(
            kind: .reader, restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: try current(owner, room)
        )
        let docRoom = try #require(docRoomResult)
        let group = try #require(owner.group(room))
        let doc = try #require(group.docs.first { $0.room == docRoom })

        rooms.offline = true
        await #expect(throws: SharedRoomError.unavailable("Offline")) {
            _ = try await owner.readDoc(doc, in: group)
        }
        rooms.offline = false
        let live = try await owner.readDoc(doc, in: group)
        #expect(live.docID == doc.docID)
        #expect(rooms.accessCheckReads.contains(docRoom))
    }

    @Test func rotateSessionFailsClosedAndCoversKicksInSetRoleRemoveAndDocDefault() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let createdRoom = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(createdRoom)
        let group1 = try current(owner, room)
        let invitedAna = await owner.invite("ana", as: .admin, to: group1)
        #expect(invitedAna)
        let group2 = try current(owner, room)
        let invitedSam = await owner.invite("sam", as: .member, to: group2)
        #expect(invitedSam)
        let group3 = try current(owner, room)
        let toppedUp = await owner.topUpDocPool(in: group3)
        #expect(toppedUp)

        // 1. Fail-closed createDoc when rotation throws.
        let group4 = try current(owner, room)
        let firstPool = try #require(group4.docPool.first)
        rooms.failRotate = [firstPool.room]
        let blockedCreate = await owner.createDoc(
            kind: .reader, restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: group4
        )
        #expect(blockedCreate == nil)
        let poolTimelineAfterFailedCreate = rooms.rooms[firstPool.room]?.timeline ?? []
        let wrotePayloadAfterFailedRotate = poolTimelineAfterFailedCreate.contains { event in
            if case .post(_, _, _, let body) = event { return body.contains("Studio Lease Terms") }
            return false
        }
        #expect(!wrotePayloadAfterFailedRotate)

        // 2. Happy path rotations for setDocDefault(.noAccess), setRole demotion, and remove.
        rooms.failRotate = []
        let group5 = try current(owner, room)
        let createdDoc = await owner.createDoc(
            kind: .reader, restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: group5
        )
        let docRoom = try #require(createdDoc)

        let rotationsBeforeDefault = rooms.rotatedRooms.filter { $0 == docRoom }.count
        let group6 = try current(owner, room)
        let defaultOk = await owner.setDocDefault(.noAccess, in: group6)
        #expect(defaultOk)
        let rotationsAfterDefault = rooms.rotatedRooms.filter { $0 == docRoom }.count
        #expect(rotationsAfterDefault == rotationsBeforeDefault + 1)

        let rotationsBeforeRole = rooms.rotatedRooms.filter { $0 == docRoom }.count
        let group7 = try current(owner, room)
        let anaFound = group7.members.first { $0.username == "ana" }
        let anaMember = try #require(anaFound)
        let roleOk = await owner.setRole(.member, for: anaMember, in: group7)
        #expect(roleOk)
        let rotationsAfterRole = rooms.rotatedRooms.filter { $0 == docRoom }.count
        #expect(rotationsAfterRole == rotationsBeforeRole + 1)

        let group8 = try current(owner, room)
        let restoredDefault = await owner.setDocDefault(.edit, in: group8)
        #expect(restoredDefault)

        let rotationsBeforeRemove = rooms.rotatedRooms.filter { $0 == docRoom }.count
        let group9 = try current(owner, room)
        let samFound = group9.members.first { $0.username == "sam" }
        let samMember = try #require(samFound)
        let removeOk = await owner.remove(samMember, from: group9)
        #expect(removeOk)
        let rotationsAfterRemove = rooms.rotatedRooms.filter { $0 == docRoom }.count
        #expect(rotationsAfterRemove == rotationsBeforeRemove + 1)

        // 3. Fail-closed rotation errors for setDocDefault(.noAccess), setRole, remove, and restrict.
        let group10 = try current(owner, room)
        let invitedEli = await owner.invite("eli", as: .admin, to: group10)
        #expect(invitedEli)

        rooms.failRotate = [docRoom]
        let group11 = try current(owner, room)
        let defaultBlocked = await owner.setDocDefault(.noAccess, in: group11)
        #expect(!defaultBlocked)

        let group12 = try current(owner, room)
        let eliFound = group12.members.first { $0.username == "eli" }
        let eliMember = try #require(eliFound)
        let roleBlocked = await owner.setRole(.member, for: eliMember, in: group12)
        #expect(!roleBlocked)
        #expect(rooms.rooms[room]?.levels["eli"] == GroupRole.admin.rawValue)

        let group13 = try current(owner, room)
        let restoreForRemoveTest = await owner.setDocDefault(.edit, in: group13)
        #expect(restoreForRemoveTest)

        let group14 = try current(owner, room)
        let anaAgainFound = group14.members.first { $0.username == "ana" }
        let anaAgain = try #require(anaAgainFound)
        let removeBlocked = await owner.remove(anaAgain, from: group14)
        #expect(!removeBlocked)
        #expect(rooms.rooms[room]?.invited.contains("ana") == true || rooms.rooms[room]?.joined.contains("ana") == true)

        let group15 = try current(owner, room)
        let docFound = group15.docs.first { $0.room == docRoom }
        let docListing = try #require(docFound)
        let timelineBeforeRestrict = rooms.rooms[docRoom]?.timeline.count ?? 0
        let restrictBlocked = await owner.restrict(docListing, grants: GroupDocGrants(), in: group15)
        #expect(!restrictBlocked)
        let updatedGroup15 = try current(owner, room)
        let updatedFound = updatedGroup15.docs.first { $0.room == docRoom }
        let updatedListing = try #require(updatedFound)
        #expect(!updatedListing.restricted)
        // Kicks may land before rotation; no grants post may follow a failed rotation.
        let afterRestrict = (rooms.rooms[docRoom]?.timeline ?? []).dropFirst(timelineBeforeRestrict)
        let postedGrants = afterRestrict.contains { event in
            if case .post(_, _, _, let body) = event { return body.contains("docGrants") }
            return false
        }
        #expect(!postedGrants)
    }

    @Test func restrictedDocWithoutVerifiedGapFreeGrantsFailsClosed() throws {
        let groupHeader = try GroupPost.group(name: "Studio North", template: .empty, showStatus: false).encoded()
        let groupHistory = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "ana": 75, "sam": 50, "lee": 10]),
                .post(id: "g1", sender: "mckay", date: .now, body: groupHeader),
            ],
            members: [
                SharedRoomMember(username: "mckay", level: 100),
                SharedRoomMember(username: "ana", level: 75),
                SharedRoomMember(username: "sam", level: 50),
                SharedRoomMember(username: "lee", level: 10),
            ],
            isEncrypted: true
        )
        let group = try #require(Group.reading(groupHistory, room: "!g:totality"))
        let doc = GroupDoc(room: "!doc:totality", docKind: .reader, restricted: true, order: 0, docID: docID)
        let bindingBody = try GroupPost.docBinding(to: "!g:totality").encoded()
        let createBody = try makeDocPayload(id: docID)
        let grantsBody = try GroupDocGrantsPost(grants: GroupDocGrants(userGrants: ["sam": .view])).encoded()
        let pinnedEvents: [String: Int] = [
            "m.room.join_rules": 100,
            "m.room.history_visibility": 100,
            "m.room.name": 100,
            "m.room.topic": 100,
            "m.room.encryption": 100,
            "m.room.tombstone": 100,
            "m.room.guest_access": 100,
            "m.room.server_acl": 100,
            "m.room.power_levels": 100,
            "m.room.encrypted": 25,
        ]

        // Case 1: Missing grants with a non-admin occupant (Member at 0) voids instead of defaulting to 50.
        let missingWithMember = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "ana": 75, "sam": 0]),
                .post(id: "b1", sender: "mckay", date: .now, body: bindingBody),
                .post(id: "d1", sender: "mckay", date: .now, body: createBody),
            ],
            members: [
                SharedRoomMember(username: "mckay", level: 100),
                SharedRoomMember(username: "ana", level: 75),
                SharedRoomMember(username: "sam", level: 0),
            ],
            isEncrypted: true
        )
        var missingWithMemberHistory = missingWithMember
        missingWithMemberHistory.powerSettingsHistory = [
            RoomPowerSettings(users: ["ana": 75, "sam": 0], events: pinnedEvents, sender: "mckay")
        ]
        let missingMemberState = GroupDocRoomState.reading(room: "!doc:totality", history: missingWithMemberHistory, in: group, doc: doc)
        #expect(missingMemberState.isVoided)

        // Case 2: Missing grants with a Guest at 50 voids instead of defaulting to 50.
        let missingWithGuest = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "lee": 50]),
                .post(id: "b1", sender: "mckay", date: .now, body: bindingBody),
                .post(id: "d1", sender: "mckay", date: .now, body: createBody),
            ],
            members: [
                SharedRoomMember(username: "mckay", level: 100),
                SharedRoomMember(username: "lee", level: 50),
            ],
            isEncrypted: true
        )
        var missingWithGuestHistory = missingWithGuest
        missingWithGuestHistory.powerSettingsHistory = [
            RoomPowerSettings(users: ["lee": 50], events: pinnedEvents, sender: "mckay")
        ]
        let missingGuestState = GroupDocRoomState.reading(room: "!doc:totality", history: missingWithGuestHistory, in: group, doc: doc)
        #expect(missingGuestState.isVoided)

        // Case 3: Trailing .unreadable gap after grants wipes verified grants and voids when Member is present.
        var trailingGapHistory = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "sam": 0]),
                .post(id: "b1", sender: "mckay", date: .now, body: bindingBody),
                .post(id: "g1", sender: "mckay", date: .now, body: grantsBody),
                .post(id: "d1", sender: "mckay", date: .now, body: createBody),
                .unreadable(id: "u1", sender: "mckay", date: .now),
            ],
            members: [
                SharedRoomMember(username: "mckay", level: 100),
                SharedRoomMember(username: "sam", level: 0),
            ],
            isEncrypted: true
        )
        trailingGapHistory.powerSettingsHistory = [
            RoomPowerSettings(users: ["sam": 0], events: pinnedEvents, sender: "mckay")
        ]
        let trailingGapState = GroupDocRoomState.reading(room: "!doc:totality", history: trailingGapHistory, in: group, doc: doc)
        #expect(trailingGapState.grants == nil)
        #expect(trailingGapState.isVoided)

        // Case 4: Grants posted AFTER an earlier .unreadable event are verified and accepted.
        var postGapGrantsHistory = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "sam": 0]),
                .unreadable(id: "u1", sender: "mckay", date: .now),
                .post(id: "b1", sender: "mckay", date: .now, body: bindingBody),
                .post(id: "g1", sender: "mckay", date: .now, body: grantsBody),
                .post(id: "d1", sender: "mckay", date: .now, body: createBody),
            ],
            members: [
                SharedRoomMember(username: "mckay", level: 100),
                SharedRoomMember(username: "sam", level: 0),
            ],
            isEncrypted: true
        )
        postGapGrantsHistory.powerSettingsHistory = [
            RoomPowerSettings(users: ["sam": 0], events: pinnedEvents, sender: "mckay")
        ]
        let postGapState = GroupDocRoomState.reading(room: "!doc:totality", history: postGapGrantsHistory, in: group, doc: doc)
        #expect(!postGapState.isVoided)
        #expect(postGapState.grants != nil)

        // Case 5: Missing grants with only owner and admins (<= 75) stays valid.
        var adminOnlyHistory = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "ana": 75]),
                .post(id: "b1", sender: "mckay", date: .now, body: bindingBody),
                .post(id: "d1", sender: "mckay", date: .now, body: createBody),
            ],
            members: [
                SharedRoomMember(username: "mckay", level: 100),
                SharedRoomMember(username: "ana", level: 75),
            ],
            isEncrypted: true
        )
        adminOnlyHistory.powerSettingsHistory = [
            RoomPowerSettings(users: ["ana": 75], events: pinnedEvents, sender: "mckay")
        ]
        let adminOnlyState = GroupDocRoomState.reading(room: "!doc:totality", history: adminOnlyHistory, in: group, doc: doc)
        #expect(!adminOnlyState.isVoided)
    }

    @Test func demotingAdminCapsRestrictedDocsToGrantAndChecksUnjoined() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let createdRoom = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(createdRoom)
        let group1 = try current(owner, room)
        let invitedAna = await owner.invite("ana", as: .admin, to: group1)
        #expect(invitedAna)
        let group2 = try current(owner, room)
        let invitedEli = await owner.invite("eli", as: .admin, to: group2)
        #expect(invitedEli)
        let group3 = try current(owner, room)
        let toppedUp = await owner.topUpDocPool(in: group3)
        #expect(toppedUp)

        // Doc 1 grants members View only (0); Doc 2 grants no member access.
        let group4 = try current(owner, room)
        let viewRoomOpt = await owner.createDoc(
            kind: .reader, restricted: true,
            grants: GroupDocGrants(roleGrants: [.member: .view]),
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: group4
        )
        let viewRoom = try #require(viewRoomOpt)

        let group5 = try current(owner, room)
        let privateRoomOpt = await owner.createDoc(
            kind: .reader, restricted: true,
            grants: GroupDocGrants(),
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: group5
        )
        let privateRoom = try #require(privateRoomOpt)

        let rotationsBefore = rooms.rotatedRooms.filter { $0 == privateRoom }.count
        let group6 = try current(owner, room)
        let anaFound = group6.members.first { $0.username == "ana" }
        let anaMember = try #require(anaFound)
        let demotedAna = await owner.setRole(.member, for: anaMember, in: group6)
        #expect(demotedAna)
        #expect(rooms.rooms[viewRoom]?.levels["ana"] == 0)
        #expect(rooms.rooms[privateRoom]?.invited.contains("ana") == false)
        #expect(rooms.rooms[privateRoom]?.joined.contains("ana") == false)
        let rotationsAfter = rooms.rotatedRooms.filter { $0 == privateRoom }.count
        #expect(rotationsAfter == rotationsBefore + 1)

        // Unjoined/unreadable restricted doc fails closed when demoting an admin.
        rooms.rooms[privateRoom]?.joined.remove("mckay")
        await owner.load()
        let group7 = try current(owner, room)
        let eliFound = group7.members.first { $0.username == "eli" }
        let eliMember = try #require(eliFound)
        let blockedDemotion = await owner.setRole(.member, for: eliMember, in: group7)
        #expect(!blockedDemotion)
        #expect(rooms.rooms[room]?.levels["eli"] == GroupRole.admin.rawValue)
    }

    @Test func snapshotWithoutDocIDRefusedAndDoesNotClearGap() throws {
        let missingIDSnapshot = #"{"v":1,"kind":"snapshot"}"#
        let edit = try makeDocPayload(kind: "blocks", id: docID, title: nil, text: "After fake snapshot")
        let validAdminSnap = try makeDocPayload(kind: "snapshot", id: docID, title: "Valid", text: "Recovered")
        let history = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "ana": 75, "sam": 50]),
                .unreadable(id: "u1", sender: "mckay", date: .now),
                .post(id: "p_nil", sender: "sam", date: .now, body: missingIDSnapshot),
                .post(id: "p_edit_before", sender: "sam", date: .now, body: edit),
                .post(id: "p_admin", sender: "ana", date: .now, body: validAdminSnap),
                .post(id: "p_edit_after", sender: "sam", date: .now, body: edit),
            ],
            members: [],
            isEncrypted: true
        )
        let replayed = GroupDocReplay.replay(history, expectedDocID: docID, owner: "mckay")
        #expect(replayed.acceptedEventIDs == ["p_admin", "p_edit_after"])
        #expect(replayed.refused == 2)
    }

    @Test func inviteConcurrentDemotionCleansUpInheritedDocs() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let createdRoom = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(createdRoom)
        let group1 = try current(owner, room)
        let defaultSet = await owner.setDocDefault(.comment, in: group1)
        #expect(defaultSet)
        let group2 = try current(owner, room)
        let toppedUp = await owner.topUpDocPool(in: group2)
        #expect(toppedUp)
        let group3 = try current(owner, room)
        let createdDoc = await owner.createDoc(
            kind: .reader, restricted: false,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: group3
        )
        let docRoom = try #require(createdDoc)

        // Admin invite concurrently demoted to Member is downgraded in inherited doc to docDefault (25).
        var demotedAna = false
        rooms.beforeFreshMembers = { target in
            guard target == room, !demotedAna, rooms.rooms[room]?.levels["ana"] != nil else { return }
            demotedAna = true
            rooms.rooms[room]?.levels["ana"] = GroupRole.member.rawValue
        }
        let group4 = try current(owner, room)
        let anaInviteResult = await owner.invite("ana", as: .admin, to: group4)
        #expect(!anaInviteResult)
        #expect(rooms.rooms[docRoom]?.levels["ana"] == 25)

        // Member invite concurrently demoted to Guest is removed from inherited doc and rotates Megolm.
        var demotedSam = false
        rooms.beforeFreshMembers = { target in
            guard target == room, !demotedSam, rooms.rooms[room]?.levels["sam"] != nil else { return }
            demotedSam = true
            rooms.rooms[room]?.levels["sam"] = GroupRole.guest.rawValue
        }
        let rotationsBefore = rooms.rotatedRooms.filter { $0 == docRoom }.count
        let group5 = try current(owner, room)
        let samInviteResult = await owner.invite("sam", as: .member, to: group5)
        #expect(!samInviteResult)
        #expect(rooms.rooms[docRoom]?.invited.contains("sam") == false)
        #expect(rooms.rooms[docRoom]?.joined.contains("sam") == false)
        let rotationsAfter = rooms.rotatedRooms.filter { $0 == docRoom }.count
        #expect(rotationsAfter == rotationsBefore + 1)
    }

    @Test func docListingCannotClearRestrictedWithNilDocIDAndCreateDocRevalidates() async throws {
        // Part 1: Group.reading rejects a doc post with nil docID overwriting an existing docID's restricted flag.
        let groupHeader = try GroupPost.group(name: "Studio North", template: .empty, showStatus: false).encoded()
        let claimRestricted = try GroupPost.doc("!doc:totality", docKind: .reader, restricted: true, order: 0, docID: docID).encoded()
        let clearWithNilID = try GroupPost.doc("!doc:totality", docKind: .reader, restricted: false, order: 0, docID: nil).encoded()
        let groupHistory = SharedRoomHistory(
            events: [
                .roles(["mckay": 100, "ana": 75]),
                .post(id: "g1", sender: "mckay", date: .now, body: groupHeader),
                .post(id: "d1", sender: "mckay", date: .now, body: claimRestricted),
                .post(id: "d2", sender: "ana", date: .now, body: clearWithNilID),
            ],
            members: [
                SharedRoomMember(username: "mckay", level: 100),
                SharedRoomMember(username: "ana", level: 75),
            ],
            isEncrypted: true
        )
        let parsedGroup = try #require(Group.reading(groupHistory, room: "!g:totality"))
        let parsedDoc = try #require(parsedGroup.docs.first)
        #expect(parsedDoc.restricted)
        #expect(parsedDoc.docID == docID)

        // Part 2: createDoc(restricted: true, grants: nil) validates and posts GroupDocGrantsPost,
        // and concurrent promotion to Admin fails closed on freshRoster re-validation.
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let createdRoom = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(createdRoom)
        let group1 = try current(owner, room)
        let invitedAna = await owner.invite("ana", as: .admin, to: group1)
        #expect(invitedAna)
        let group2 = try current(owner, room)
        let invitedSam = await owner.invite("sam", as: .member, to: group2)
        #expect(invitedSam)
        let group3 = try current(owner, room)
        let toppedUp = await owner.topUpDocPool(in: group3)
        #expect(toppedUp)

        let poolRooms = try #require(owner.group(room)).docPool.map(\.room)
        rooms.me = "ana"
        try await rooms.accept(room)
        for pool in poolRooms {
            try await rooms.accept(pool)
        }
        let adminModel = GroupsModel(rooms: rooms)
        await adminModel.load()
        let adminGroup = try current(adminModel, room)
        let createdWithNilGrants = await adminModel.createDoc(
            kind: .reader, restricted: true, grants: nil,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: adminGroup
        )
        let restrictedDocRoom = try #require(createdWithNilGrants)
        let timeline = rooms.rooms[restrictedDocRoom]?.timeline ?? []
        let hasGrantsPost = timeline.contains { event in
            if case .post(_, _, _, let body) = event {
                return GroupDocGrantsPost.decode(body) != nil
            }
            return false
        }
        #expect(hasGrantsPost)

        // Concurrent promotion of sam (excluded by grants) to admin during createDoc fails closed.
        let remainingPool = poolRooms[1]
        rooms.beforeDocClaimPost = { targetRoom, post in
            guard targetRoom == room, post.room == remainingPool else { return }
            rooms.rooms[room]?.levels["sam"] = GroupRole.admin.rawValue
            rooms.rooms[remainingPool]?.levels["sam"] = GroupRole.admin.rawValue
            rooms.rooms[remainingPool]?.joined.insert("sam")
        }
        let adminGroup2 = try current(adminModel, room)
        let excludeSamGrants = GroupDocGrants(userGrants: ["sam": .noAccess])
        let failedConcurrentCreate = await adminModel.createDoc(
            kind: .reader, restricted: true, grants: excludeSamGrants,
            initialPayloads: { [self] id in [try makeDocPayload(id: id)] },
            in: adminGroup2
        )
        #expect(failedConcurrentCreate == nil)
        rooms.beforeDocClaimPost = nil

        // Part 3: topUpDocPool aborts without posting docBinding/docPool if demoted admin removal fails.
        rooms.me = "mckay"
        await owner.load()
        let ownerGroupBeforeTopUp = try current(owner, room)
        let existingPoolCount = ownerGroupBeforeTopUp.docPool.count
        var freshChecks = 0
        rooms.beforeFreshMembers = { target in
            guard target == room else { return }
            freshChecks += 1
            if freshChecks == 2 {
                rooms.rooms[room]?.levels["ana"] = GroupRole.member.rawValue
            }
        }
        rooms.ignoreKick = ["ana"]
        let topUpFailed = await owner.topUpDocPool(in: ownerGroupBeforeTopUp)
        #expect(!topUpFailed)
        let ownerGroupAfterTopUp = try current(owner, room)
        #expect(ownerGroupAfterTopUp.docPool.count == existingPoolCount)
    }
}

@MainActor
@Suite("Group docs: two users", ScratchFolder())
struct GroupDocsTwoUserTests {
    @Test("Owner creates inherited and restricted docs; member access enforces view, comment, edit, and removal")
    func twoUserAccessProgression() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Field Research", template: .empty, showStatus: false))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))

        let inheritedID = UUID()
        let restrictedID = UUID()
        let inheritedInit = #"{"v":1,"kind":"doc","docID":"\#(inheritedID.uuidString)","title":"Trail Conditions","blocks":[{"id":"\#(UUID().uuidString)","order":1.0,"text":"North ridge is clear.","rev":1,"deleted":false}]}"#
        let restrictedInit = #"{"v":1,"kind":"list","list":{"id":"\#(restrictedID.uuidString)","name":"Permit Fees","kind":"project","headings":[],"status":"active","isPinned":false,"order":0,"createdAt":1800000000000,"updatedAt":1800000000000}}"#

        let inheritedRoomResult = await owner.createDoc(kind: .reader, restricted: false, initialPayloads: { _ in [inheritedInit] }, in: try current(owner, room))
        let inheritedRoom = try #require(inheritedRoomResult)
        let restrictedRoomResult = await owner.createDoc(kind: .list, restricted: true, grants: GroupDocGrants(), initialPayloads: { _ in [restrictedInit] }, in: try current(owner, room))
        let restrictedRoom = try #require(restrictedRoomResult)

        // User 2 joins as Member: opens inherited doc, cannot open restricted doc.
        #expect(await owner.invite("priya", as: .member, to: try current(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        let member = GroupsModel(rooms: rooms)
        await member.load()
        let memberGroup = try #require(member.group(room))
        #expect(member.docs(of: memberGroup).map(\.room) == [inheritedRoom])
        let restrictedListing = try #require(memberGroup.docs.first { $0.room == restrictedRoom })
        await #expect(throws: SharedRoomError.notAllowed) {
            _ = try await member.readDoc(restrictedListing, in: memberGroup)
        }

        // Owner grants User 2 View only (0) on restricted doc: reads doc, comment & edit fail on wire.
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.setDocAccess(restrictedListing, grants: GroupDocGrants(userGrants: ["priya": .view]), in: try current(owner, room)))
        rooms.me = "priya"
        await member.load()
        let viewState = try await member.readDoc(restrictedListing, in: try current(member, room))
        #expect(!viewState.isVoided)
        // What publishing asks first: the level as the room has it now.
        #expect(await member.freshDocLevel(restrictedListing, group: try current(member, room)) == 0)
        await #expect(throws: SharedRoomError.notAllowed) {
            try await member.postDocComment("Can I reimburse parking?", in: restrictedListing, group: try current(member, room))
        }

        // Owner promotes User 2 to Can comment (25): comment succeeds, edits still rejected by replay.
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.setDocAccess(restrictedListing, grants: GroupDocGrants(userGrants: ["priya": .comment]), in: try current(owner, room)))
        rooms.me = "priya"
        await member.load()
        #expect(await member.freshDocLevel(restrictedListing, group: try current(member, room)) == 25)
        try await member.postDocComment("Receipt uploaded for trail permit.", in: restrictedListing, group: try current(member, room))
        let afterComment = try await member.readDoc(restrictedListing, in: try current(member, room))
        #expect(afterComment.comments.map(\.text) == ["Receipt uploaded for trail permit."])

        let event = try #require(afterComment.comments.first?.id)
        let fix = try GroupCommentChange(.edit, event: event, text: "Permit paid.").encoded()
        try await member.postDocCommentPayload(fix, in: restrictedListing, group: try current(member, room))
        let edited = try await member.readDoc(restrictedListing, in: try current(member, room))
        #expect(edited.comments.first?.text == "Permit paid.")
        rooms.me = "mckay"
        await owner.load()
        for action in [GroupCommentChange.Action.edit, .delete] {
            let forged = try GroupCommentChange(action, event: event, text: action == .edit ? "Changed" : nil).encoded()
            await #expect(throws: SharedRoomError.notAllowed) {
                try await owner.postDocCommentPayload(forged, in: restrictedListing, group: try current(owner, room))
            }
        }
        try await owner.postDocCommentPayload(GroupCommentChange(.resolve, event: event).encoded(),
                                             in: restrictedListing, group: try current(owner, room))
        rooms.me = "priya"
        let resolved = try await member.readDoc(restrictedListing, in: try current(member, room))
        #expect(resolved.comments.first?.resolved == true)
        try await member.postDocCommentPayload(GroupCommentChange(.reopen, event: event).encoded(),
                                              in: restrictedListing, group: try current(member, room))
        let reopened = try await member.readDoc(restrictedListing, in: try current(member, room))
        #expect(reopened.comments.first?.resolved == false)
        try await member.postDocCommentPayload(GroupCommentChange(.delete, event: event).encoded(),
                                              in: restrictedListing, group: try current(member, room))
        let deleted = try await member.readDoc(restrictedListing, in: try current(member, room))
        #expect(deleted.comments.isEmpty)

        // Owner promotes to Can edit (50), then removes User 2 -> loses access.
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.setDocAccess(restrictedListing, grants: GroupDocGrants(userGrants: ["priya": .edit]), in: try current(owner, room)))
        #expect(rooms.rooms[restrictedRoom]?.levels["priya"] == 50)
        #expect(await owner.setDocAccess(restrictedListing, grants: GroupDocGrants(userGrants: ["priya": .noAccess]), in: try current(owner, room)))
        rooms.me = "priya"
        await member.load()
        await #expect(throws: SharedRoomError.notAllowed) {
            try await member.postDocMutation(restrictedInit, in: restrictedListing, group: try current(member, room))
        }
        await #expect(throws: SharedRoomError.notAllowed) {
            _ = try await member.readDoc(restrictedListing, in: try current(member, room))
        }
    }

    @Test func revokedOfflineEditorKeepsAPrivateReaderCopyWithoutPosting() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(await owner.topUpDocPool(in: try current(owner, room)))
        let id = UUID()
        let initial = #"{"v":1,"kind":"doc","docID":"\#(id.uuidString)","title":"Route notes","blocks":[]}"#
        let made = await owner.createDocImpl(kind: .reader, docID: id, restricted: true, grants: GroupDocGrants(), initialPayloads: { _ in [initial] }, in: try current(owner, room))
        let docRoom = try #require(made)
        #expect(await owner.invite("priya", as: .member, to: try current(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        let member = GroupsModel(rooms: rooms)
        await member.load()
        let group = try current(member, room)
        let doc = try #require(group.docs.first { $0.room == docRoom })
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.setDocAccess(doc, grants: GroupDocGrants(userGrants: ["priya": .edit]), in: try current(owner, room)))
        rooms.me = "priya"
        await member.load()
        let access = try await member.openDocState(doc, in: try current(member, room))
        #expect(access.accessLevel >= 50)
        let directory = ScratchFolder.root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedSnapshotStore.encrypted(rootKey: try ContentRootKey.generate(), account: "priya", baseDirectory: directory)
        member.snapshotStore = store
        let copy = PrivateDocCopies()
        member.docHosts = [.reader: StubGroupDocHost(docKind: .reader, rescue: { _, text in
            copy.texts.append(text)
            return true
        })]
        let payload = #"{"v":1,"kind":"blocks","docID":"\#(id.uuidString)","blocks":[]}"#
        let draft = GroupDocDraft(group: room, room: docRoom, docID: id, title: "Route notes", text: "Pack two maps.", payloads: [payload])
        try await store.keepDraft(draft)
        rooms.offline = true
        await member.replayDocDrafts()
        #expect(await store.docDrafts()[docRoom]?.id == draft.id)
        #expect(copy.texts.isEmpty)
        rooms.offline = false
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.setDocAccess(doc, grants: GroupDocGrants(userGrants: ["priya": .view]), in: try current(owner, room)))
        rooms.me = "priya"
        let before = rooms.rooms[docRoom]?.timeline.count
        await member.replayDocDrafts()
        await member.replayDocDrafts()
        #expect(copy.texts == ["Pack two maps."])
        #expect(await store.docDrafts().isEmpty)
        #expect(rooms.rooms[docRoom]?.timeline.count == before)
    }

    @Test("Two-user live: group docs access progression and isolation",
          .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

@MainActor private final class PrivateDocCopies { var texts: [String] = [] }

private struct MissingGroup: Error {}

@MainActor private func current(_ model: GroupsModel, _ room: String) throws -> Group {
    guard let group = model.group(room) else { throw MissingGroup() }
    return group
}
