import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Groups as they were, opened again after the app closed (GAP-69), through the same store the app uses.
@MainActor
@Suite(ScratchFolder()) struct SavedGroupsTests {
    let rooms = FakeRooms()
    let base = ScratchFolder.root.appending(path: UUID().uuidString)
    let cache = ScratchFolder.root.appending(path: UUID().uuidString)
    let key = try! ContentRootKey.generate()

    private func store(_ account: UUID, key: ContentRootKey? = nil) -> SavedSnapshotStore {
        .encrypted(rootKey: key ?? self.key, account: account.uuidString, baseDirectory: base)
    }

    private func open(_ account: UUID, key: ContentRootKey? = nil) -> GroupsModel {
        let model = GroupsModel(rooms: rooms, accountID: account, cacheRoot: cache)
        model.snapshotStore = store(account, key: key)
        return model
    }

    /// Ana's group with a forum and a wiki, read by Sam as a member, then closed. Returns the group's room.
    private func samReadsAGroup(_ account: UUID) async throws -> (room: String, topic: UUID, page: UUID) {
        rooms.me = "ana"
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .workplace, showStatus: false))
        await owner.load()
        await owner.setUpForum(in: try #require(owner.group(room)))
        await owner.setUpWiki(in: try #require(owner.group(room)))
        let group = try #require(owner.group(room))
        #expect(await owner.invite("sam", as: .member, to: group))
        let topic = UUID(), page = UUID()
        try await owner.send(ForumPost(kind: .topic, id: topic, title: "Office hours", tags: [], body: "Open until six."), in: group)
        let wiki = try #require(group.channels.first { $0.kind == .wiki })
        try await owner.send(WikiPost(kind: .page, id: page, title: "Door code", body: "Ask at the desk.", order: 1), in: group, channel: wiki)
        rooms.me = "sam"
        let member = open(account)
        await member.load()
        await member.accept(try #require(member.invites.first))
        let joined = try #require(member.group(room))
        let text = try #require(member.channels(of: joined).first { $0.kind == .text })
        rooms.counts[text.room] = 3
        await member.load()
        _ = try await member.forum(in: joined)
        await member.savingSaved?.value
        await member.closeCalendar()
        return (room, topic, page)
    }

    @Test func opensOfflineAfterARestartWithoutGivingAnyRights() async throws {
        let account = UUID()
        let (room, topic, page) = try await samReadsAGroup(account)
        rooms.unavailableReason = "Offline"
        let model = open(account)
        await model.restoreSaved()
        #expect(model.groups.isEmpty)

        let saved = try #require(model.savedGroup(room))
        #expect(saved.name == "Studio North")
        #expect(model.shownRoleName(in: saved) == "Member")
        let text = try #require(model.shownChannels(of: saved).first { $0.kind == .text })
        #expect(model.shownUnread(text, in: saved) == 3)
        #expect(model.channelState(in: saved) == .ready)
        #expect(model.savedForum(of: saved)?.items[topic]?.title == "Office hours")
        let wiki = try #require(model.shownChannels(of: saved).first { $0.kind == .wiki })
        #expect(model.shownWiki(wiki, in: saved)?.pages[page]?.title == "Door code")
        #expect(!model.shownChannels(of: saved).contains { $0.kind == .adminWiki })
        #expect(model.keptPills(saved: []) == [GroupPillCopy(room: room, name: "Studio North", unread: 3)])

        // Only something to look at.
        #expect(model.ownRole(in: saved) == nil)
        #expect(model.channels(of: saved).isEmpty)
        #expect(!model.canPost(in: text, of: saved))
        #expect(!model.canInvite(to: saved))
        await #expect(throws: (any Error).self) {
            try await model.send(ForumPost(kind: .topic, id: UUID(), title: "Hi", tags: [], body: ""), in: saved)
        }

        await model.load()
        #expect(model.savedGroup(room) != nil)
        #expect(model.keptPills(saved: []).count == 1)
        rooms.unavailableReason = nil
        for _ in 0..<2 {
            await model.load()
            #expect(model.savedGroup(room) == nil)
            #expect(model.keptPills(saved: []).isEmpty)
            #expect(model.ownRole(in: try #require(model.group(room))) == .member)
        }
    }

    /// Reading, unsealing and decoding off the main thread, then taking it up on it. Each is timed by itself, so waiting
    /// for a turn behind the other tests doesn't count, and the best of three is the work alone.
    @Test func aLargeCopyOpensInUnderAThirdOfASecond() async throws {
        let account = UUID()
        let groups = (0..<20).map { number in
            let room = "!group\(number)", forum = "!forum\(number)", wiki = "!wiki\(number)"
            var group = SavedGroup(
                room: room, name: "Group \(number)", template: .club, showStatus: false, isPublic: false, summary: "",
                ownRole: .member, ownRoleName: "Member",
                channels: [.init(GroupChannel(room: "!text\(number)", name: "general", order: 0)),
                           .init(GroupChannel(room: forum, name: "Forum", order: 1, kind: .forum)),
                           .init(GroupChannel(room: wiki, name: "Wiki", order: 2, kind: .wiki))],
                members: (0..<200).map { .init(username: "person\($0)", role: .member, isInvited: false, customRole: nil) },
                unread: [:]
            )
            group.forums[forum] = (0..<100).map {
                Forum.Item(id: UUID(), author: "ana", date: .now, title: "Topic \($0)", body: String(repeating: "Bring boots. ", count: 20))
            }
            group.wikis[wiki] = (0..<50).map {
                Wiki.Page(id: UUID(), author: "ana", created: .now, title: "Page \($0)", body: String(repeating: "Ask at the desk. ", count: 40), order: $0)
            }
            return group
        }
        let sealed = store(account)
        try await sealed.save(GroupsSnapshot(account: account.uuidString, groups: groups), key: GroupsSnapshot.key)
        var best = Duration.seconds(60)
        for _ in 0..<3 {
            let (loaded, reading) = await Task.detached {
                let started = ContinuousClock.now
                let loaded = await sealed.load(GroupsSnapshot.self, key: GroupsSnapshot.key)
                return (loaded, ContinuousClock.now - started)
            }.value
            let model = open(account)
            model.snapshotStore = sealed
            let started = ContinuousClock.now
            model.adopt(loaded, from: sealed)
            #expect(model.keptPills(saved: []).count == 20)
            best = min(best, reading + (ContinuousClock.now - started))
        }
        #expect(best < .milliseconds(333))
    }

    @Test func nothingReadableIsWrittenAndABrokenCopyIsIgnored() async throws {
        let account = UUID()
        let (room, _, _) = try await samReadsAGroup(account)
        for root in [base, cache] {
            for path in (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? [] {
                guard let data = try? Data(contentsOf: root.appending(path: path)) else { continue }
                #expect(data.range(of: Data("Studio North".utf8)) == nil)
            }
        }
        let folder = SavedSnapshotStore.accountDirectory(for: account.uuidString, in: base)
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try Data("broken".utf8).write(to: file)
        }
        let model = open(account)
        await model.restoreSaved()
        #expect(model.savedGroup(room) == nil)
        await model.load()
        #expect(model.group(room) != nil)
        await model.savingSaved?.value
        let again = open(account)
        await again.restoreSaved()
        #expect(again.savedGroup(room) != nil)
    }

    @Test func anotherAccountSeesNothingAndSigningOutTakesIt() async throws {
        let account = UUID(), other = UUID()
        let (room, _, _) = try await samReadsAGroup(account)
        let second = open(other, key: try ContentRootKey.generate())
        await second.restoreSaved()
        #expect(second.savedGroup(room) == nil)
        // Even a copy put in the wrong account's place says whose it is.
        let copy = try #require(await store(account).load(GroupsSnapshot.self, key: GroupsSnapshot.key))
        try await store(other).save(copy, key: GroupsSnapshot.key)
        let third = open(other)
        await third.restoreSaved()
        #expect(third.savedGroup(room) == nil)

        let leaving = open(account)
        await leaving.load()
        leaving.signedOut(account: account)
        await leaving.closeCalendar()
        for _ in 0..<200 {
            if await store(account).load(GroupsSnapshot.self, key: GroupsSnapshot.key) == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await store(account).load(GroupsSnapshot.self, key: GroupsSnapshot.key) == nil)
    }

    @Test func aCopyThatArrivesAfterClosingIsDropped() async throws {
        let account = UUID()
        let (room, _, _) = try await samReadsAGroup(account)
        let model = open(account)
        let late = Task { await model.restoreSaved() }
        await model.closeCalendar()
        await late.value
        #expect(model.savedGroups.isEmpty)
        #expect(model.savedGroup(room) == nil)
    }

    @Test func aGroupThatDidNotLoadKeepsItsCopyAndPill() async throws {
        let account = UUID()
        let (room, topic, _) = try await samReadsAGroup(account)
        rooms.failHistory = [room]
        let model = open(account)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.isIncomplete)
        let saved = try #require(model.savedGroup(room))
        #expect(model.ownRole(in: saved) == nil)
        await model.savingSaved?.value
        let kept = try #require(await store(account).load(GroupsSnapshot.self, key: GroupsSnapshot.key))
        #expect(kept.groups.first?.forums.values.first?.first?.id == topic)

        // Home's own saved copy, with Mail and Messages fully read at the same time.
        let pills = [GroupPillCopy(room: room, name: "Studio North", unread: 3)]
        #expect(model.mergedHomePills(saved: pills) == pills)
        var home = HomeSnapshotLines(lines: ["mail": ["Old mail"], "messages": ["Old chat"], "tasks": ["Water the ficus"]])
        home.read(ModuleGlance(lines: ["All caught up"], isQuiet: true), for: .mail, owner: "sam")
        home.read(ModuleGlance(lines: ["Maya: See you at six"]), for: .messages, owner: "sam")
        #expect(home.lines == ["messages": ["Maya: See you at six"], "tasks": ["Water the ficus"]])
    }
}

/// Two people: Ana changes what Sam may see, and Sam's saved copy follows.
@MainActor
@Suite(ScratchFolder()) struct SavedGroupsTwoUserTests {
    @Test func aGuestLosesTheForumAndWikiAndSomeoneRemovedLosesTheGroup() async throws {
        let account = UUID(), suite = SavedGroupsTests()
        let (room, _, _) = try await suite.read(account)
        let rooms = suite.rooms
        rooms.me = "ana"
        let owner = GroupsModel(rooms: rooms)
        await owner.load()
        var group = try #require(owner.group(room))
        #expect(await owner.setRole(.guest, for: try #require(group.members.first { $0.username == "sam" }), in: group))

        rooms.me = "sam"
        let guest = suite.reopen(account)
        await guest.load()
        await guest.savingSaved?.value
        let store = try #require(guest.snapshotStore)
        let kept = try #require(await store.load(GroupsSnapshot.self, key: GroupsSnapshot.key)?.groups.first)
        #expect(kept.ownRole == .guest)
        #expect(kept.forums.isEmpty)
        #expect(kept.wikis.isEmpty)
        #expect(kept.channels.allSatisfy { $0.kind == .text || $0.kind == .voice })
        await guest.closeCalendar()

        rooms.me = "ana"
        await owner.load()
        group = try #require(owner.group(room))
        _ = await owner.remove(try #require(group.members.first { $0.username == "sam" }), from: group)
        rooms.me = "sam"
        let removed = suite.reopen(account)
        await removed.restoreSaved()
        #expect(removed.savedGroup(room) == nil)
        await removed.load()
        await removed.savingSaved?.value
        #expect(await store.load(GroupsSnapshot.self, key: GroupsSnapshot.key)?.groups.isEmpty == true)
    }
}

extension SavedGroupsTests {
    func read(_ account: UUID) async throws -> (room: String, topic: UUID, page: UUID) { try await samReadsAGroup(account) }
    func reopen(_ account: UUID) -> GroupsModel { open(account) }

    @Test func theDocsListOpensOfflineAndLosesWhatIsTakenAway() async throws {
        let account = UUID()
        let (room, _, _) = try await samReadsAGroup(account)
        let model = open(account)
        await model.load()
        func row(_ doc: String, _ title: String, problem: String? = nil) -> GroupDocRowItem {
            GroupDocRowItem(doc: GroupDoc(room: doc, docKind: .reader, restricted: true, order: 1),
                            preview: GroupDocPreview(docID: UUID(), title: title, isComplete: true, isClosed: false,
                                                     hasUnreadable: false, folder: ["Plans"]),
                            accessLevel: 100, problem: problem)
        }
        // The group lists both docs, and Sam is in their rooms.
        for doc in ["!kept", "!taken"] {
            rooms.rooms[doc] = .init(kind: .doc, creator: "ana", levels: [:], joined: ["ana", "sam"], invited: [], timeline: [])
        }
        model.groups = model.groups.map {
            var copy = $0
            if copy.room == room {
                copy.docs = [GroupDoc(room: "!kept", order: 0), GroupDoc(room: "!taken", order: 1)]
            }
            return copy
        }
        model.docsLoadState[room] = .ready([row("!kept", "Rope log"), row("!taken", "Budget"), row("!kept", "Broken", problem: "No")])
        await model.savingSaved?.value
        await model.closeCalendar()

        rooms.unavailableReason = "Offline"
        for _ in 0..<2 {
            let offline = open(account)
            await offline.restoreSaved()
            let saved = try #require(offline.savedGroup(room))
            await offline.loadDocs(in: saved)
            guard case .ready(let rows) = offline.shownDocsState(of: saved) else { Issue.record("No saved list"); return }
            #expect(rows.map(\.title) == ["Rope log", "Budget"])
            #expect(rows.allSatisfy { $0.restricted && $0.preview.folder == ["Plans"] && !GroupsModel.canRemove($0) })
            #expect(offline.docNeedsInternet(in: saved))
            await offline.closeCalendar()
        }

        // Taken out of one while the app was closed: it goes from the file at once.
        rooms.rooms["!taken"]?.joined.remove("sam")
        let next = open(account)
        await next.restoreSaved()
        #expect(next.savedGroups[room]?.docs?.map(\.title) == ["Rope log"])
        await next.savingSaved?.value
        let file = await store(account).load(GroupsSnapshot.self, key: GroupsSnapshot.key)
        #expect(file?.groups.first?.docs?.map(\.title) == ["Rope log"])
        let other = open(UUID())
        await other.restoreSaved()
        #expect(other.savedGroup(room) == nil)
    }
}
