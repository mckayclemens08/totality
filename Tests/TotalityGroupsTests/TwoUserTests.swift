import Foundation
import Testing
import TotalityCore
@testable import TotalityReader
@testable import TotalityGroups

@MainActor
@Suite struct ForumTwoUserTests {
    @Test("Member posts a topic, admin marks the answer, member sees it")
    func markedAnswer() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio", template: .empty, showStatus: false))
        #expect(try await owner.invite("ana", as: .admin, to: #require(owner.group(room))))
        rooms.me = "ana"
        let admin = GroupsModel(rooms: rooms)
        await admin.load()
        await admin.accept(try #require(admin.invites.first))
        let group = try #require(admin.group(room))
        let earlier = UUID()
        try await admin.send(ForumPost(kind: .topic, id: earlier, title: "Office hours", tags: [], body: "Open until six."), in: group)
        #expect(await admin.invite("sam", as: .member, to: group))
        let channel = try #require(group.channels.first { $0.kind == .forum })
        let history = try await rooms.history(of: channel.room)
        let snapshot = history.events.compactMap { event -> ForumPost? in
            guard case .post(_, _, _, let body) = event else { return nil }
            return ForumPost.decode(body)
        }.last
        let data = try #require(snapshot?.chunk)
        #expect(snapshot?.parts == 1)
        #expect(try JSONDecoder().decode([Forum.Item].self, from: data).first?.id == earlier)
        rooms.me = "sam"
        let member = GroupsModel(rooms: rooms)
        await member.load()
        await member.accept(try #require(member.invites.first))
        let joined = try #require(member.group(room))
        let topic = UUID(), reply = UUID()
        try await member.send(ForumPost(kind: .topic, id: topic, title: "When do we meet?", tags: [], body: ""), in: joined)
        rooms.me = "ana"
        try await admin.send(ForumPost(kind: .reply, id: reply, topic: topic, body: "Friday at noon."), in: group)
        try await admin.send(ForumPost(kind: .answer, topic: topic, reply: reply), in: group)
        rooms.me = "sam"
        let forum = try await member.forum(in: joined)
        #expect(forum.items[topic]?.answer == reply)
        #expect(forum.items[topic]?.markedBy == "ana")
        #expect(forum.items[reply]?.body == "Friday at noon.")
    }

    @Test("Two-user live: member posts a topic, admin marks the answer, member sees it",
          .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

@MainActor
@Suite(ScratchFolder()) struct RemovalTwoUserTests {
    @Test func homeDismissesOnlyTheDisplayedRemoval() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        var ids: [String] = []
        for name in ["Studio North", "Trail Crew"] {
            let id = try #require(await owner.create(name: name, template: .empty, showStatus: false))
            #expect(try await owner.invite("ana", as: .member, to: #require(owner.group(id))))
            ids.append(id)
        }
        rooms.me = "ana"
        for id in ids { try await rooms.accept(id) }
        let root = ScratchFolder.root.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let member = GroupsModel(rooms: rooms, defaults: defaults, accountID: UUID(), cacheRoot: root)
        await member.load()
        #expect(GroupRemovalNotice(model: member) == nil)
        rooms.me = "mckay"
        for id in ids { try await rooms.remove("ana", from: id) }
        rooms.me = "ana"
        await member.load()
        let first = try #require(GroupRemovalNotice(model: member))
        await member.load()
        #expect(GroupRemovalNotice(model: member)?.removal.id == first.removal.id)
        first.dismiss()
        let second = try #require(GroupRemovalNotice(model: member))
        #expect(Set([first.removal.room, second.removal.room]) == Set(ids))
        first.dismiss()
        #expect(member.removals.count == 1)
        second.dismiss()
        #expect(GroupRemovalNotice(model: member) == nil)
    }

    @Test func kickUsesCachedNameAndDismissalBelongsToOneAccount() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(try await owner.invite("ana", as: .member, to: #require(owner.group(room))))
        rooms.me = "ana"
        try await rooms.accept(room)
        let account = UUID(), other = UUID()
        let root = ScratchFolder.root.appending(path: UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        func open(_ id: UUID) async -> GroupsModel {
            let model = GroupsModel(rooms: rooms, defaults: defaults, accountID: id, cacheRoot: root)
            await model.load()
            return model
        }
        let member = await open(account)
        let second = await open(other)
        rooms.me = "mckay"
        try await rooms.remove("ana", from: room)
        rooms.me = "ana"
        rooms.rooms[room]?.timeline = []
        rooms.historyReads = []
        await member.load()
        await member.load()
        #expect(member.removals.map(\.name) == ["Studio North"])
        let reopened = await open(account)
        let card = try #require(reopened.removals.first)
        #expect(card.name == "Studio North")
        #expect(!rooms.historyReads.contains(room))
        reopened.dismiss(card)
        #expect(reopened.removals.isEmpty)
        // Replay the same event from a model that still holds the earlier cache.
        await member.load()
        #expect(member.removals.isEmpty)
        await second.load()
        #expect(second.removals.map(\.name) == ["Studio North"])
        #expect(await open(account).removals.isEmpty)
    }

    @Test func missingStateForgetsNameAndOwnLeaveIsSilent() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let room = try #require(await model.create(name: "Book club", template: .empty, showStatus: false))
        try await rooms.leave(room)
        rooms.changes[rooms.me] = nil
        await model.load()
        #expect(model.removals.isEmpty)
        rooms.changes[rooms.me] = [room: .banned(by: "sam", eventID: "ban")]
        await model.load()
        #expect(model.removals.isEmpty)
        #expect(model.cachedNames.isEmpty)
        rooms.rooms[room]?.joined.insert(rooms.me)
        await model.load()
        #expect(model.removals.isEmpty)
        try await rooms.leave(room)
        await model.load()
        #expect(model.removals.isEmpty)
    }

    @Test func closeClearsNamesAndCardsBeforeSwitchingAccounts() async throws {
        let rooms = FakeRooms()
        let root = ScratchFolder.root.appending(path: UUID().uuidString)
        let account = UUID()
        let file = root.appending(path: "Totality/Accounts/\(account.uuidString.lowercased())/group-names.json")
        let legacy = root.appending(path: "group-names-\(account.uuidString).json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("{}".utf8).write(to: legacy)
        let model = GroupsModel(rooms: rooms, accountID: account, cacheRoot: root)
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        let room = try #require(await model.create(name: "Book club", template: .empty, showStatus: false))
        try await rooms.leave(room)
        rooms.changes[rooms.me] = [room: .banned(by: "sam", eventID: "ban")]
        await model.load()
        let card = try #require(model.removals.first)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(GroupsModel(rooms: rooms, accountID: UUID(), cacheRoot: root).cachedNames.isEmpty)
        await model.closeCalendar()
        model.dismiss(card)
        await model.load()
        #expect(model.cachedNames.isEmpty)
        #expect(model.removals.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(GroupsModel(rooms: rooms, accountID: account, cacheRoot: root).cachedNames.isEmpty)
    }

    @Test func accountSwitchWithoutAnOpenModelOnlyClearsPreviousAccount() throws {
        let root = ScratchFolder.root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let previous = UUID(), next = UUID()
        for account in [previous, next] {
            let file = GroupsModel.namesURL(for: account, in: root)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: file)
        }
        GroupsModel.discardNames(for: previous, in: root)
        #expect(!FileManager.default.fileExists(atPath: GroupsModel.namesURL(for: previous, in: root).path))
        #expect(FileManager.default.fileExists(atPath: GroupsModel.namesURL(for: next, in: root).path))
    }

    @Test func failedDismissalRetriesTheSameSave() async throws {
        let rooms = FakeRooms()
        let root = ScratchFolder.root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let account = UUID()
        let file = GroupsModel.namesURL(for: account, in: root)
        let model = GroupsModel(rooms: rooms, accountID: account, cacheRoot: root)
        let room = try #require(await model.create(name: "Book club", template: .empty, showStatus: false))
        try await rooms.leave(room)
        rooms.changes[rooms.me] = [room: .kicked(by: "sam", eventID: "kick")]
        await model.load()
        let card = try #require(model.removals.first)
        let directory = file.deletingLastPathComponent()
        let backup = root.appending(path: "backup")
        try FileManager.default.moveItem(at: directory, to: backup)
        try Data().write(to: directory)
        model.dismiss(card)
        #expect(model.cachedNames[room] == "Book club")
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: backup, to: directory)
        await model.load()
        #expect(model.removals.isEmpty)
        #expect(model.cachedNames.isEmpty)
        #expect(try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file)).isEmpty)
    }

    @Test func onlyJoinedAccountCanBeRemoved() {
        func change(_ previous: String, _ membership: String = "leave",
                    room: String = "!club", user: String = "@ana") -> GroupMembershipChange? {
            let json = """
            {"type":"m.room.member","room_id":"!club","state_key":"@ana","sender":"@sam","event_id":"$1",
             "content":{"membership":"\(membership)"},"unsigned":{"prev_content":{"membership":"\(previous)"}}}
            """
            return .departure(from: Data(json.utf8), room: room, user: user, eventID: "$1",
                              sender: "@sam", membership: membership)
        }
        #expect(change("invite") == nil)
        #expect(change("ban") == nil)
        #expect(change("leave", "ban") == nil)
        #expect(change("join", room: "!other") == nil)
        #expect(change("join", user: "@other") == nil)
        guard case .kicked? = change("join"), case .banned? = change("join", "ban") else {
            Issue.record("Expected a kick and a ban after joining")
            return
        }
    }
}

@Suite struct InviteLinkTwoUserTests {
    /// Run by hand with two signed-in iPhones: an admin phone offline when the request arrives,
    /// recovery on its next open, manual acceptance only, an unrelated invite left alone,
    /// encrypted channel delivery after joining, then revocation stopping a second request.
    @Test("Two-user live: link request, offline admin recovery, manual accept, revoke",
          .disabled("Waits for the second account on another iPhone."))
    func liveInviteLinkFlow() async throws {}
}

/// Batch 13: the owner restricts a doc from the Access screen and a second account loses, then regains, it.
@MainActor
@Suite struct OwnWritingTwoUserTests {
    /// A member opens your writing and sees its photo; someone outside can't open it at all.
    @Test func aMemberSeesThePhotoAndAnOutsiderSeesNothing() async throws {
        let rooms = FakeRooms(me: "mckay")
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: ReaderGroupDocHost()]
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try g(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.topUpDocPool(in: try g(owner, room)))
        let photo = GroupDocPhoto(id: UUID(), data: Data("a picture of the camp".utf8), isPNG: true)
        let writing = GroupDocText(title: "Trip plan", text: "![Photo](totality-photo:\(photo.id.uuidString.lowercased()))", photos: [photo])
        let docRoom = try #require(await owner.createDoc(writing, in: try g(owner, room)))

        rooms.me = "priya"
        try await rooms.accept(docRoom)
        let member = GroupsModel(rooms: rooms)
        member.docHosts = owner.docHosts
        await member.load()
        let doc = try #require(member.group(room)?.docs.first { $0.room == docRoom })
        let state = try await member.openDocState(doc, in: try g(member, room)).state
        let shared = SharedDocState.build(room: doc.room, history: state.replay.sanitizedHistory)
        let record = try #require(shared.photos[photo.id])
        let opened = try await record.opened { try #require(rooms.uploadedBlobs[$0]) }
        #expect(opened.data == photo.data)

        rooms.me = "zed"
        let outsider = GroupsModel(rooms: rooms)
        await #expect(throws: (any Error).self) { try await outsider.openDocState(doc, in: try g(member, room)) }
    }
}

@MainActor @Suite(ScratchFolder()) struct DocAccessTwoUserTests {
    @Test func offlinePermissionsAreForTheManagerOnlyAndDisappearOnRemoval() async throws {
        let rooms = FakeRooms()
        let account = UUID(), directory = ScratchFolder.root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = try ContentRootKey.generate()
        let store = SavedSnapshotStore.encrypted(rootKey: key, account: account.uuidString, baseDirectory: directory)
        let owner = GroupsModel(rooms: rooms, accountID: account)
        owner.snapshotStore = store
        owner.savedIsRead = true
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try g(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.topUpDocPool(in: try g(owner, room)))
        let id = try #require(await owner.createHostedDoc(kind: .reader, title: "Route notes", in: try g(owner, room)))
        await owner.load()
        let group = try g(owner, room)
        let doc = try #require(group.docs.first { $0.room == id })
        await owner.loadDocs(in: group)
        let snapshot = try await owner.docAccessSnapshot(doc, in: group)
        owner.rememberAccess(snapshot, in: group)
        await owner.savingSaved?.value
        rooms.unavailableReason = "Offline"
        let reopened = GroupsModel(rooms: rooms, accountID: account)
        reopened.snapshotStore = store
        await reopened.restoreSaved()
        let saved = try #require(reopened.savedGroup(room))
        let rows = try #require(reopened.lastAccess(doc, in: saved))
        #expect(rows.first { $0.role == .member }?.level == snapshot.access(for: .member))
        #expect(!reopened.canManageAccess(of: doc, in: saved, accessLevel: 100))

        let other = GroupsModel(rooms: rooms, accountID: UUID())
        other.snapshotStore = store
        await other.restoreSaved()
        #expect(other.lastAccess(doc, in: saved) == nil)
        rooms.rooms[id]?.joined.remove("mckay")
        let removed = GroupsModel(rooms: rooms, accountID: account)
        removed.snapshotStore = store
        await removed.restoreSaved()
        #expect(removed.savedGroups[room]?.accessRows?[id] == nil)
        await removed.savingSaved?.value
    }

    @Test("Owner removes a member from one doc, then restores group access")
    func ownerRestrictsAndRestores() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try g(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.topUpDocPool(in: try g(owner, room)))
        let docRoom = try #require(await owner.createHostedDoc(kind: .reader, title: "Print guide", in: try g(owner, room)))

        rooms.me = "priya"
        try await rooms.accept(docRoom)
        let member = GroupsModel(rooms: rooms)
        member.docHosts = owner.docHosts
        await member.load()
        let doc = try #require(member.group(room)?.docs.first { $0.room == docRoom })
        _ = try await member.readDoc(doc, in: try g(member, room))

        rooms.me = "mckay"
        await owner.load()
        let ownerDoc = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        let snap = try await owner.docAccessSnapshot(ownerDoc, in: try g(owner, room))
        let priya = try #require(snap.roster.first { $0.username == "priya" })
        #expect(await owner.saveDocAccess(snap.setting(.noAccess, for: priya), for: snap, in: try g(owner, room)))

        rooms.me = "priya"
        await member.load()
        let hidden = try #require(member.group(room)?.docs.first { $0.room == docRoom })
        await #expect(throws: SharedRoomError.notAllowed) {
            _ = try await member.readDoc(hidden, in: try g(member, room))
        }

        rooms.me = "mckay"
        await owner.load()
        let restricted = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        #expect(await owner.restoreGroupAccess(restricted, in: try g(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(docRoom)
        await member.load()
        let back = try #require(member.group(room)?.docs.first { $0.room == docRoom })
        #expect(!back.restricted)
        _ = try await member.readDoc(back, in: try g(member, room))
    }

    @Test("Two-user live: Access screen restrict and restore", .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

private struct DocAccessNoGroup: Error {}
@MainActor private func g(_ model: GroupsModel, _ room: String) throws -> Group {
    guard let group = model.group(room) else { throw DocAccessNoGroup() }
    return group
}

/// Batch 14: a member opens a private link, asks for access, and the owner lets them in.
@MainActor
@Suite struct DocLinkTwoUserTests {
    @Test("Member requests access from a private link; owner approves")
    func requestAndApprove() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try g(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.topUpDocPool(in: try g(owner, room)))
        let docRoom = try #require(await owner.createHostedDoc(kind: .reader, title: "Budget", restricted: true, grants: GroupDocGrants(), in: try g(owner, room)))
        await owner.load()
        let listed = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        let link = try #require(owner.link(to: listed, in: try g(owner, room)).flatMap(GroupDocLink.init))

        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        member.docHosts = owner.docHosts
        await member.load()
        #expect(await member.docLinkState(link) == .noAccess)
        #expect(await member.requestDocAccess(link))
        #expect(await member.docLinkState(link) == .pending)
        // Decision A1 (X3): the request goes privately to the owner, never to the whole group room.
        #expect(rooms.privateMessages.count == 1)
        #expect(rooms.privateMessages[0].recipients == ["mckay"])
        #expect(rooms.privateMessages[0].text.contains(link.url.absoluteString))

        rooms.me = "mckay"
        let doc = try #require(owner.group(room)?.docs.first { $0.room == docRoom })
        let snap = try await owner.docAccessSnapshot(doc, in: try g(owner, room))
        let priyaMember = try #require(snap.roster.first { $0.username == "priya" })
        #expect(await owner.saveDocAccess(snap.setting(.view, for: priyaMember), for: snap, in: try g(owner, room)))

        rooms.me = "priya"
        await member.load()
        guard case .canOpen = await member.docLinkState(link) else {
            Issue.record("Approved link didn't open")
            return
        }
    }

    @Test("Two-user live: private link request and approval", .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

/// Batch 15: an admin's export holds only what that admin can read.
@MainActor
@Suite struct GroupExportTwoUserTests {
    @Test("Admin export leaves out a doc the owner closed to them")
    func adminExportSkipsUnreadableDoc() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        owner.docHosts = [.reader: StubGroupDocHost(docKind: .reader)]
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        guard let g0 = owner.group(room) else { throw ExportTwoUserMissing() }
        #expect(await owner.invite("ana", as: .admin, to: g0))
        rooms.me = "ana"
        try await rooms.accept(room)
        rooms.me = "mckay"
        await owner.load()
        guard let g1 = owner.group(room) else { throw ExportTwoUserMissing() }
        #expect(await owner.topUpDocPool(in: g1))
        guard let g2 = owner.group(room) else { throw ExportTwoUserMissing() }
        let open = try #require(await owner.createHostedDoc(kind: .reader, title: "Print guide", in: g2))
        guard let g3 = owner.group(room) else { throw ExportTwoUserMissing() }
        #expect(await owner.topUpDocPool(in: g3))
        guard let g4 = owner.group(room) else { throw ExportTwoUserMissing() }
        _ = try #require(await owner.createHostedDoc(
            kind: .reader, title: "Salaries", restricted: true, grants: GroupDocGrants(userGrants: ["ana": .noAccess]), in: g4
        ))

        rooms.me = "ana"
        try await rooms.accept(open)
        let admin = GroupsModel(rooms: rooms)
        admin.docHosts = owner.docHosts
        await admin.load()
        guard let adminGroup = admin.group(room) else { throw ExportTwoUserMissing() }
        let file = try await admin.exportGroup(adminGroup, includeDocs: true, includeChat: false) { _, _ in }
        defer { GroupsModel.removeUnsavedExports() }
        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        list.arguments = ["-Z1", file.url.path]
        let pipe = Pipe()
        list.standardOutput = pipe
        try list.run()
        list.waitUntilExit()
        let names = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(names.contains("Print guide.md"))
        #expect(!names.contains("Salaries"))
    }

    @Test("Two-user live: admin export on a phone", .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

private struct ExportTwoUserMissing: Error {}

/// Guest access: an admin chooses a Guest's channels, and the Guest sees exactly those.
@MainActor
@Suite struct GuestAccessTwoUserTests {
    @Test("A Guest sees only the channels an admin allows, and loses one when it's turned off")
    func guestSeesOnlyAllowedChannels() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .club, showStatus: false))
        #expect(await owner.invite("mia", as: .guest, to: try g(owner, room)))

        rooms.me = "mia"
        try await rooms.accept(room)
        let guest = GroupsModel(rooms: rooms)
        await guest.load()
        #expect(guest.channels(of: try g(guest, room)).isEmpty)

        rooms.me = "mckay"
        await owner.load()
        let group = try g(owner, room)
        let mia = try #require(group.members.first { $0.username == "mia" })
        let choices = owner.guestChannelChoices(in: group)
        let proofs = try #require(choices.first), launch = try #require(choices.dropFirst().first)
        #expect(await owner.setGuestChannels([proofs.room, launch.room], for: mia, in: group)?.isDone == true)

        rooms.me = "mia"
        await guest.load()
        #expect(Set(guest.channels(of: try g(guest, room)).map(\.room)) == [proofs.room, launch.room])
        #expect(guest.ownRole(in: try g(guest, room)) == .guest)

        rooms.me = "mckay"
        #expect(await owner.setGuestChannels([proofs.room], for: mia, in: group)?.isDone == true)
        rooms.me = "mia"
        await guest.load()
        #expect(guest.channels(of: try g(guest, room)).map(\.room) == [proofs.room])
    }

    @Test("Two-user live: guest channel access", .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

/// Delete group: the owner deletes, and the second account is out of every room and no longer sees it.
@MainActor
@Suite struct DeleteGroupTwoUserTests {
    @Test("Owner deletes the group; the member's phone no longer has it")
    func ownerDeletes() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .club, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try g(owner, room)))
        rooms.me = "priya"
        try await rooms.accept(room)
        let member = GroupsModel(rooms: rooms)
        await member.load()
        #expect(member.group(room) != nil)

        rooms.me = "mckay"
        await owner.load()
        #expect(await owner.deleteGroup(try g(owner, room)))

        rooms.me = "priya"
        await member.load()
        #expect(member.group(room) == nil)
        for id in rooms.rooms.keys { #expect(rooms.rooms[id]?.joined.contains("priya") != true) }
    }

    @Test("Two-user live: delete group", .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

/// Two people's phones: one asks, the other answers once, then always, then takes it back.
@MainActor
@Suite struct GroupAgentsTwoUserTests {
    @Test("Written updates: the owner asks, the member replies once, the owner reads it")
    func writtenUpdateRoundTrip() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try #require(owner.group(room))))
        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        await member.load()
        await member.accept(try #require(member.invites.first))

        rooms.me = "mckay"
        await owner.load()
        let group = try #require(owner.group(room))
        await owner.setAskOn(true, in: group)
        try await owner.askForUpdate("What changed this week?", people: ["priya"], in: group)
        #expect(owner.updateJobs(in: group).first?.question == "What changed this week?")

        rooms.me = "priya"
        await member.load()
        let theirs = try #require(member.group(room))
        let asked = try #require(member.updateRequests(in: theirs).first)
        try await member.reply(to: asked, with: "The mobile proofs are ready.", in: theirs)
        #expect(member.updateRequests(in: theirs).isEmpty)
        await #expect(throws: (any Error).self) { try await member.reply(to: asked, with: "Again", in: theirs) }

        // Decision A1 (X1): reply goes only to the requester in an encrypted 1-to-1 Messages chat,
        // never to the group's agent board.
        #expect(rooms.privateMessages.count == 1)
        #expect(rooms.privateMessages[0].sender == "priya")
        #expect(rooms.privateMessages[0].recipients == ["mckay"])
        #expect(rooms.privateMessages[0].text.contains("The mobile proofs are ready."))
        rooms.me = "mckay"
        await owner.load()
        #expect(owner.updateJobs(in: group).first?.answers == ["priya": "The mobile proofs are ready."])
    }

    @Test("Free/busy search: approve once, find a time, invite; standing grant answers; revoke stops it")
    func searchAnswerInviteAndGrant() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try #require(owner.group(room))))
        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        await member.load()
        await member.accept(try #require(member.invites.first))

        let start = Date().addingTimeInterval(86_400)
        let window = DateInterval(start: FreeBusy.quarterHour(atOrAfter: start), duration: 4 * 3600)
        owner.busyTimes = { _, _ in [DateInterval(start: window.start, duration: 3600)] }
        member.busyTimes = { _, _ in [DateInterval(start: window.start, duration: 5400)] }

        rooms.me = "mckay"
        await owner.load()
        let group = try #require(owner.group(room))
        #expect(owner.agentsAvailable(in: group))
        await owner.setAskOn(true, in: group)
        try await owner.startAgentJob(title: "Launch review", window: window, minutes: 30, people: ["priya", "stranger"],
                                      includeMe: true, in: group)
        let job = try #require(owner.agentJobs(in: group).first)
        #expect(job.to == ["priya"])
        #expect(job.replies["mckay"] != nil)
        #expect(owner.waitingOn(job) == ["priya"])

        rooms.me = "priya"
        await member.load()
        let theirs = try #require(member.group(room))
        #expect(member.showsAgents(in: theirs))
        let asked = try #require(member.agentRequests(in: theirs).first)
        #expect(asked.author == "mckay")
        try await member.answer(asked, with: .once, in: theirs)
        #expect(member.agentRequests(in: theirs).isEmpty)
        #expect(member.agentGrants.isEmpty)
        #expect(member.agentActivity.first?.kind == .shared)

        rooms.me = "mckay"
        await owner.load()
        let answered = try #require(owner.agentJobs(in: group).first)
        #expect(owner.waitingOn(answered).isEmpty)
        let slot = try #require(owner.opening(for: answered))
        #expect(slot.start == window.start.addingTimeInterval(5400))
        try await owner.sendAgentInvite(answered, slot: slot, in: group)
        // Decision A1 (X2): invitation goes privately to the invited people, never to the whole group calendar.
        #expect(owner.agentJobs(in: group).first?.invited == slot.start)
        #expect(owner.calendars[room]?.items[answered.id] == nil)
        #expect(rooms.privateMessages.count == 1)
        #expect(rooms.privateMessages[0].recipients == ["priya"])
        #expect(rooms.privateMessages[0].text.contains("Launch review"))
        await #expect(throws: (any Error).self) {
            try await owner.startAgentJob(title: "Too late", window: DateInterval(start: Date().addingTimeInterval(-60), duration: 3600),
                                          minutes: 30, people: ["priya"], includeMe: false, in: group)
        }

        // A second request: Priya allows always, and the third is answered without asking.
        try await owner.startAgentJob(title: "Copy pass", window: window, minutes: 15, people: ["priya"], includeMe: false, in: group)
        rooms.me = "priya"
        await member.load()
        let second = try #require(member.agentRequests(in: theirs).first)
        try await member.answer(second, with: .always, in: theirs)
        #expect(member.agentGrants.map(\.group) == [room])

        rooms.me = "mckay"
        try await owner.startAgentJob(title: "Retro", window: window, minutes: 15, people: ["priya"], includeMe: false, in: group)
        rooms.me = "priya"
        await member.load()
        #expect(member.agentRequests(in: theirs).isEmpty)
        rooms.me = "mckay"
        await owner.load()
        #expect(owner.agentJobs(in: group).first { $0.title == "Retro" }?.replies["priya"] != nil)

        // Revoked: the next request waits for Priya again.
        rooms.me = "priya"
        member.revokeGrant(room)
        rooms.me = "mckay"
        try await owner.startAgentJob(title: "Wrap-up", window: window, minutes: 15, people: ["priya"], includeMe: false, in: group)
        rooms.me = "priya"
        await member.load()
        #expect(member.agentRequests(in: theirs).map(\.title) == ["Wrap-up"])
        try await member.answer(try #require(member.agentRequests(in: theirs).first), with: .deny, in: theirs)
        rooms.me = "mckay"
        await owner.load()
        let declined = try #require(owner.agentJobs(in: group).first { $0.title == "Wrap-up" })
        #expect(owner.declinedIn(declined) == ["priya"])
        #expect(owner.opening(for: declined) == nil)
        #expect(owner.answeredCount(declined) == 1)

        // Editing a stalled search stops the old one only once the new one is sent.
        try await owner.startAgentJob(title: "Wrap-up", window: window, minutes: 15, people: ["priya"], includeMe: false,
                                      replacing: declined.id, in: group)
        #expect(owner.agentBoards[room]?.jobs[declined.id]?.cancelled == true)
        #expect(owner.agentJobs(in: group).filter { $0.title == "Wrap-up" }.count == 1)
    }

    @Test("Without a readable calendar nothing is shared")
    func noCalendarSharesNothing() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try #require(owner.group(room))))
        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        await member.load()
        await member.accept(try #require(member.invites.first))
        rooms.me = "mckay"
        await owner.load()
        let window = DateInterval(start: Date().addingTimeInterval(86_400), duration: 3600)
        try await owner.startAgentJob(title: "Check", window: window, minutes: 30, people: ["priya"], includeMe: false,
                                      in: try #require(owner.group(room)))
        rooms.me = "priya"
        await member.load()
        let theirs = try #require(member.group(room))
        let asked = try #require(member.agentRequests(in: theirs).first)
        await #expect(throws: (any Error).self) { try await member.answer(asked, with: .always, in: theirs) }
        #expect(member.agentGrants.isEmpty)
        #expect(member.agentRequests(in: theirs).count == 1)
    }

    @Test("A standing grant answers only near windows, and three a day from one member")
    func standingGrantIsLimited() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try #require(owner.group(room))))
        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        await member.load()
        await member.accept(try #require(member.invites.first))
        member.busyTimes = { _, _ in [] }
        await member.setStandingShare(true, in: try #require(member.group(room)))
        rooms.me = "mckay"
        await owner.load()
        let group = try #require(owner.group(room))

        func ask(_ title: String, days: Double) async throws {
            rooms.me = "mckay"
            let window = DateInterval(start: FreeBusy.quarterHour(atOrAfter: Date().addingTimeInterval(days * 86_400)), duration: 3600)
            try await owner.startAgentJob(title: title, window: window, minutes: 30, people: ["priya"], includeMe: false, in: group)
            rooms.me = "priya"
            await member.load()
        }
        func waiting() -> [String] {
            member.group(room).map { member.agentRequests(in: $0).map(\.title) } ?? []
        }

        try await ask("Next year", days: 70)
        #expect(waiting() == ["Next year"])
        for title in ["One", "Two", "Three", "Four"] { try await ask(title, days: 2) }
        #expect(waiting() == ["Next year", "Four"])
        await member.load()
        #expect(waiting() == ["Next year", "Four"])
        // A tap still answers either.
        let theirs = try #require(member.group(room))
        try await member.answer(try #require(member.agentRequests(in: theirs).last), with: .once, in: theirs)
        #expect(waiting() == ["Next year"])
    }

    @Test("Two-user live: free/busy search between two iPhones", .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

@MainActor
@Suite struct HandoverTwoUserTests {
    @Test("The owner asks, a member accepts, and both end up in the member's group")
    func handover() async throws {
        let rooms = FakeRooms()
        rooms.hidesRedacted = true
        rooms.hidesEarlierPosts = true
        let owner = GroupsModel(rooms: rooms), member = GroupsModel(rooms: rooms)
        member.copyDelay = .zero
        func turn(_ model: GroupsModel, _ name: String) async {
            rooms.me = name
            for _ in 0..<2 {
                await model.load()
                await model.moveGroups()
                await model.poolTopUpTask?.value
            }
        }
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(try await owner.invite("ana", as: .member, to: #require(owner.group(room))))
        await owner.poolTopUpTask?.value
        rooms.me = "ana"
        await member.load()
        await member.accept(try #require(member.invites.first))
        // A member can't take the group: only its owner can offer it.
        #expect(await member.handOver(try #require(member.group(room)), to: GroupMember(username: "ana", role: .member)) == false)

        await turn(owner, "mckay")
        let group = try #require(owner.group(room))
        #expect(await owner.handOver(group, to: try #require(group.members.first { $0.username == "ana" })))
        await turn(member, "ana")
        #expect(await member.answerHandover(true, in: try #require(member.group(room))))
        // The new owner's phone sees that the old one has joined the next time it looks.
        for (model, name) in [(owner, "mckay"), (member, "ana"), (owner, "mckay"), (member, "ana")] { await turn(model, name) }

        let new = try #require(member.group(room))
        #expect(new.room != room && new.owner == "ana" && new.role(of: "mckay") == .admin)
        #expect(owner.groups.map(\.room) == [new.room])
        // The new owner can now do what only an owner can, and the old one can't.
        rooms.me = "mckay"
        let ana = try #require(owner.group(room)?.members.first { $0.username == "ana" })
        #expect(await owner.setRole(.member, for: ana, in: new) == false)
        rooms.me = "ana"
        let mckay = try #require(member.group(room)?.members.first { $0.username == "mckay" })
        #expect(await member.setRole(.member, for: mckay, in: new))
    }

    @Test("Two-user live: hand a group over, close the new owner's app halfway, and finish",
          .disabled("Waits for the second account on another iPhone."))
    func live() {}
}

@MainActor
@Suite(ScratchFolder()) struct OfflineDocsTwoUserTests {
    @Test func replayRejectsForgedCommentChangesEvenFromOwnerAndRevokedAuthor() throws {
        let add = try GroupDocCommentPost(text: "Bring the permit").encoded()
        let replace = try GroupCommentChange(.edit, event: "comment", text: "Forged").encoded()
        let delete = try GroupCommentChange(.delete, event: "comment").encoded()
        var history = SharedRoomHistory(events: [
            .roles(["ana": 100, "sam": 50]),
            .post(id: "comment", sender: "sam", date: .now, body: add),
            .post(id: "forge", sender: "ana", date: .now, body: replace),
            .post(id: "remove", sender: "ana", date: .now, body: delete),
            .roles(["ana": 100, "sam": 0]),
            .post(id: "late", sender: "sam", date: .now, body: replace)
        ], members: [], isEncrypted: true)
        for id in ["comment", "forge", "remove", "late"] { history.messageTypes[id] = SharedRoomMarker.groupDocComment }
        let replay = GroupDocReplay.replay(history, owner: "ana")
        #expect(replay.comments.map(\.text) == ["Bring the permit"])
        #expect(replay.refused == 3)
    }

    #if DEBUG
    @Test func directDocumentLaunchHasItsOwnReplayAndActionableReply() throws {
        for page in ["gfile", "comments", "m-comment"] {
            let model = DebugGroupsPreview.documentModel(page: page, state: "sample", host: StubGroupDocHost(docKind: .reader))
            #expect(model.snapshotStore == nil)
            #expect(model.docHosts[.reader] != nil)
            let history = try #require(model.debugDocHistory)
            let replay = GroupDocReplay.replay(history, owner: "mckay")
            #expect(replay.isComplete)
            #expect(replay.comments.first { $0.author == model.ownUsername && $0.resolved != true }?.id == "agree")
            #expect(history.events.contains { event in
                if case .post(_, _, _, let body) = event {
                    return body.contains("[Lake Blanche]") && body.contains("Dana is typing here")
                }
                return false
            })
        }
    }

    @Test func trailNotesAreInMemoryAndNeverOpenARoom() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let directory = ScratchFolder.root.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        model.snapshotStore = .encrypted(rootKey: try ContentRootKey.generate(), account: "test", baseDirectory: directory)
        model.savedIsRead = true
        for page in ["comments", "gfile", "m-comment"] {
            for state in ["sample", "empty", "failed", "loading", "offline"] {
                model.applyDebugDocs(state: state, page: page)
                await model.load()
                let group = try #require(model.groups.first)
                model.ensureDocPoolTopUp(in: group)
                await model.loadDocs(in: group)
                let history = try #require(model.debugDocHistory)
                let notes = try #require(group.docs.first { $0.room == "!sample-doc-notes:totality.app" })
                #expect(model.canManageAccess(of: notes, in: group, accessLevel: 100))
                let snapshot = try await model.docAccessSnapshot(notes, in: group)
                #expect(snapshot == GroupsModel.sampleDocAccess(notes, in: group))
                #expect(GroupDocAccessLine.words(members: snapshot.access(for: .member), guests: snapshot.access(for: .guest)) == "Members can edit, guests can view")
                let replay = GroupDocReplay.replay(history, owner: "mckay")
                #expect(replay.isComplete)
                #expect(replay.comments.count == (state == "empty" ? 0 : 3))
                #expect(replay.comments.filter { $0.resolved == true }.count == (state == "empty" ? 0 : 1))
            }
        }
        #expect(rooms.rooms.isEmpty)
        #expect(rooms.historyReads.isEmpty)
        #expect(rooms.accessCheckReads.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
    #endif
}

extension OfflineDocsTwoUserTests {
    @Test func sampleFixturesAndLaunchArgumentsAreDebugOnly() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for (path, marker) in [
            ("Sources/TotalityGroups/Model/GroupsDebugSample.swift", "static func trailNotes"),
            ("Sources/TotalityGroups/Views/DebugGroupsPreview.swift", "func documentModel"),
            ("App/Totality/RootView.swift", "debugDocumentSheet"),
            ("Sources/TotalityReader/Sharing/ReaderGroupDocHost.swift", "sampleCaret"),
            ("Sources/TotalityGroups/Views/GroupDocsView.swift", "private func samplePost"),
            ("Sources/TotalityGroups/Model/GroupsModel+Access.swift", "static func sampleDocAccess"),
            ("Sources/TotalityReader/Sharing/ReaderGroupDocHost.swift", "DebugSampleAssets.page"),
            ("Sources/TotalityUI/GroupDocComments.swift", "DebugSampleAssets.page"),
            ("App/Totality/InstantOpenSupport.swift", "let docPages ="),
            ("App/Totality/RootView.swift", "groups?.applyDebugDocs"),
            ("Sources/TotalityCalendar/Views/CalendarDebugSample.swift", "sampleTravel = 24"),
            ("Sources/TotalityTasks/Views/TasksDebugSample.swift", "struct TasksSample"),
            ("Sources/TotalityTasks/Model/SharedListsModel.swift", "static func sampleLists"),
            ("Sources/TotalityTasks/Database/DatabaseSample.swift", "static func gardenHistory")
        ] {
            let source = try String(contentsOf: repo.appending(path: path), encoding: .utf8)
            var conditions: [String] = []
            var found = false
            for line in source.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#if ") { conditions.append(trimmed) }
                if trimmed.hasPrefix("#else"), !conditions.isEmpty { conditions[conditions.count - 1] = trimmed }
                if trimmed.hasPrefix("#endif"), !conditions.isEmpty { conditions.removeLast() }
                if line.contains(marker) {
                    found = true
                    #expect(conditions.contains("#if DEBUG"))
                }
            }
            #expect(found)
        }
    }
}

@MainActor
@Suite struct MemberRightsTwoUserTests {
    @Test func guestCannotInviteChangeRolesOrRemove() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(try await owner.invite("ana", as: .guest, to: #require(owner.group(room))))
        rooms.me = "ana"
        try await rooms.accept(room)
        let guest = GroupsModel(rooms: rooms)
        await guest.load()
        let group = try #require(guest.group(room))
        let dana = try #require(group.members.first { $0.role == .owner })
        #expect(guest.ownRole(in: group) == .guest)
        #expect(!guest.canInvite(to: group))
        #expect(await guest.invite("leo", as: .member, to: group) == false)
        #expect(await guest.inviteWithRole("leo", to: group) == false)
        #expect(await guest.give(.base(.member), to: dana, in: group) == false)
        #expect(await guest.remove(dana, from: group) == false)
        #expect(rooms.rooms[room]?.invited.contains("leo") == false)
        #expect(rooms.rooms[room]?.joined.contains(dana.username) == true)
    }

    @Test func demotionBlocksCopyEvenBeforeTheSheetReloads() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(try await owner.invite("ana", as: .admin, to: #require(owner.group(room))))
        rooms.me = "ana"
        try await rooms.accept(room)
        let account = UUID()
        let admin = GroupsModel(rooms: rooms, accountID: account, inviteKeyStore: LinkKeys())
        await admin.load()
        let group = try #require(admin.group(room))
        let url = InviteLink.generate().urlString
        let link = StoredCreatedInviteLink(id: UUID().uuidString, groupRoomId: room, role: "member",
                                           maxUses: 5, usesCount: 1, authorityGeneration: 1,
                                           expiresAt: .distantFuture, createdAt: .now, originalURL: url)
        admin.inviteKeychain?.saveCreatedLink(link, account: account)
        admin.loadInviteLinks(for: group)
        #expect(await admin.copyableURL(for: link) == url)
        rooms.me = "mckay"
        try await rooms.setLevel(GroupRole.member.rawValue, for: "ana", in: room)
        rooms.me = "ana"
        #expect(await admin.copyableURL(for: link) == nil)
        await admin.load()
        #expect(admin.originalInviteURL(for: link.id) == nil)
    }

    @Test func linkDoesNotRestoreEarlierAdminPower() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        try await rooms.invite("ana", level: GroupRole.admin.rawValue, to: room)
        rooms.me = "ana"
        try await rooms.accept(room)
        rooms.me = "mckay"
        #expect(await owner.makeLinkMember("ana", mxid: "@ana:usetotality.com", in: room) == true)
        rooms.me = "ana"
        let member = GroupsModel(rooms: rooms)
        await member.load()
        let group = try #require(member.group(room))
        #expect(member.ownRole(in: group) == .member)
        #expect(!member.canInvite(to: group))
    }
}

/// Stage 5: the group's Ask page. Two people, one group, a fake server.
@MainActor
@Suite("Group Ask sharing: two users")
struct GroupAskSharingTwoUserTests {
    private func pair() async throws -> (FakeRooms, owner: GroupsModel, member: GroupsModel, room: String, DateInterval) {
        let rooms = FakeRooms()
        rooms.me = "mckay"
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Trail Crew", template: .empty, showStatus: false))
        #expect(await owner.invite("priya", as: .member, to: try #require(owner.group(room))))
        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms, defaults: UserDefaults(suiteName: "ask.\(UUID().uuidString)")!)
        await member.load()
        await member.accept(try #require(member.invites.first))
        rooms.me = "mckay"
        await owner.load()
        let window = DateInterval(start: FreeBusy.quarterHour(atOrAfter: Date().addingTimeInterval(86_400)), duration: 4 * 3600)
        return (rooms, owner, member, room, window)
    }

    private func ask(_ title: String, _ rooms: FakeRooms, _ owner: GroupsModel, _ member: GroupsModel, _ room: String,
                     _ window: DateInterval) async throws -> AgentJob {
        rooms.me = "mckay"
        try await owner.startAgentJob(title: title, window: window, minutes: 30, people: ["priya"], includeMe: false,
                                      in: try #require(owner.group(room)))
        rooms.me = "priya"
        await member.load()
        let theirs = try #require(member.group(room))
        let known = member.agentJobs(in: theirs) + member.agentRequests(in: theirs) + Array(member.agentBoards[room]?.jobs.values ?? [:].values)
        return try #require(known.first { $0.title == title })
    }

    @Test("A request answered twice sends once, and the other person gets busy blocks with no names")
    func answeredTwice() async throws {
        let (rooms, owner, member, room, window) = try await pair()
        member.busyTimes = { _, _ in
            try? await Task.sleep(for: .milliseconds(50))
            return [DateInterval(start: window.start, duration: 3600)]
        }
        var logged: [AgentActivity] = []
        member.onAgentActivity = { logged.append($0) }
        let job = try await ask("Gear swap", rooms, owner, member, room, window)
        let group = try #require(member.group(room))
        async let first: Void = member.answer(job, with: .once, in: group)
        async let second: Void = member.answer(job, with: .once, in: group)
        _ = try await (first, second)
        #expect(member.agentActivity.filter { $0.kind == .shared }.count == 1)
        #expect(logged.map(\.logLine) == ["Shared busy times with Trail Crew"])
        rooms.me = "mckay"
        await owner.load()
        let theirs = try #require(owner.group(room))
        let answered = try #require(owner.agentJobs(in: theirs).first)
        #expect(answered.replies["priya"] == [DateInterval(start: window.start, duration: 3600)])
        #expect(owner.openings(for: answered).first?.free == 1)
        #expect(owner.openings(for: answered).allSatisfy { $0.slot.start >= window.start.addingTimeInterval(3600) && $0.slot.end <= window.end })
    }

    @Test("The group's switch shares busy times only while it's on, and turning it off mid-read sends nothing")
    func switchGrantsAndRevokes() async throws {
        let (rooms, owner, member, room, window) = try await pair()
        member.busyTimes = { _, _ in [] }
        let first = try await ask("One", rooms, owner, member, room, window)
        let group = try #require(member.group(room))
        #expect(member.grant(for: group) == nil)
        #expect(member.agentRequests(in: group).map(\.id) == [first.id])
        await member.setStandingShare(true, in: group)
        #expect(member.grant(for: group) != nil)
        #expect(member.agentRequests(in: group).isEmpty)

        // Revoked while the calendar is still being read.
        member.busyTimes = { [weak member] _, _ in
            member?.revokeGrant(room)
            return []
        }
        let sharedBefore = member.agentActivity.filter { $0.kind == .shared }.count
        _ = try await ask("Two", rooms, owner, member, room, window)
        #expect(member.grant(for: group) == nil)
        #expect(member.agentRequests(in: group).map(\.title) == ["Two"])
        #expect(member.agentActivity.filter { $0.kind == .shared }.count == sharedBefore)

        await member.setStandingShare(false, in: group)
        #expect(member.agentActivity.filter { $0.kind == .revoked }.count == 1)
    }

    @Test("Focusing and event names never go into an automatic answer")
    func focusStaysOut() async throws {
        let (rooms, owner, member, room, window) = try await pair()
        member.busyTimes = { _, _ in [] }
        member.focusingUntil = { window.end }
        await member.setStandingShare(true, in: try #require(member.group(room)))
        _ = try await ask("Quiet", rooms, owner, member, room, window)
        rooms.me = "mckay"
        await owner.load()
        let group = try #require(owner.group(room))
        #expect(owner.agentJobs(in: group).first?.replies["priya"] == [])
    }
}
