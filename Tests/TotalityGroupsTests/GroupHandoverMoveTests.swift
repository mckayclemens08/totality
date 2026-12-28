import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

private extension Crew {
    /// The app's own load, with everything a handover does after it. Nothing is left running as someone else.
    @discardableResult
    func turn(_ name: String) async -> GroupsModel {
        let model = phone(name)
        model.copyDelay = .zero
        for _ in 0..<2 {
            await model.load()
            await model.docLevelsTask?.value
            await model.settleRoles()
            await model.moveGroups()
            await model.poolTopUpTask?.value
            await model.docLevelsTask?.value
        }
        return model
    }

    /// The app was closed and opened again: what's in the rooms is left, and what the phone wrote down about its copies.
    func reopen(_ name: String) {
        let kept = phones[name]?.handoverCopies ?? [:], before = rooms.me
        phones[name] = nil
        phone(name).handoverCopies = kept
        rooms.me = before
    }

    /// The phone stops this many posts into the copies.
    func stopsCopying(after posts: Int) {
        let rooms = rooms, room = room
        rooms.beforePost = {
            guard rooms.postsLeft == nil, let timeline = rooms.rooms[room]?.timeline else { return }
            for case .post(_, _, _, let body) in timeline where HandoverStep.decode(body)?.handover == .copying { rooms.postsLeft = posts }
        }
    }

    func startHandover(to name: String) async throws {
        rooms.hidesRedacted = true
        rooms.hidesEarlierPosts = true
        #expect(await turn("mckay").handOver(try group("mckay"), to: try member(name, on: "mckay")))
        #expect(await turn(name).answerHandover(true, in: try group(name)))
    }

    func finishHandover(to name: String) async throws -> Group {
        try await startHandover(to: name)
        for person in ["mckay", name, "mckay", "dana", "sam", "leo"] { await turn(person) }
        return try #require(phones[name]?.group(room))
    }

    func forum(_ name: String) async throws -> Forum { try await phone(name).forum(in: try group(name)) }
}

@MainActor
@Suite("Handing a group over")
struct GroupHandoverMoveTests {
    // MARK: The whole of it

    @Test func accountDeletionOpensTheOwnersHandoverOnce() async throws {
        let crew = try await Crew()
        let owner = await crew.turn("mckay")
        let group = try crew.group("mckay")
        #expect(owner.accountDeletionBlockers(for: "mckay")?.map(\.id) == [group.room])
        #expect(owner.accountDeletionBlockers(for: "sam") == nil)
        owner.requestedHandover = group.room
        #expect(owner.takeHandoverRequest(for: group))
        #expect(!owner.takeHandoverRequest(for: group))
        owner.stale.insert(group.room)
        #expect(owner.accountDeletionBlockers(for: "mckay") == nil)
        let member = await crew.turn("sam")
        member.requestedHandover = group.room
        #expect(!member.takeHandoverRequest(for: group))
        #expect(member.accountDeletionBlockers(for: "sam") == [])
    }

    @Test func theNewOwnerGetsTheSameGroupInNewRooms() async throws {
        let crew = try await Crew()
        let old = crew.room, names = Set(try crew.group("mckay").channels.map(\.name))
        let topic = UUID()
        try await crew.phone("sam").send(ForumPost(kind: .topic, id: topic, title: "Who brings the big tent?", tags: [], body: "It sleeps six."),
                                         in: try crew.group("sam"))
        let new = try await crew.finishHandover(to: "dana")
        #expect(new.room != old && new.name == "Trail Crew")
        #expect(new.owner == "dana")
        #expect(new.role(of: "mckay") == .admin)
        #expect(Set(new.members.map(\.username)) == ["dana", "mckay", "sam", "leo"])
        #expect(Set(new.channels.map(\.name)) == names)
        #expect(Set(new.channels.map(\.room)).isDisjoint(with: try #require(crew.phones["dana"]?.follows[new.room]).rooms.keys))
        for name in ["mckay", "dana", "sam", "leo"] {
            #expect(crew.phones[name]?.groups.map(\.room) == [new.room], "\(name) sees one group, the new one")
            #expect(crew.phones[name]?.invites.isEmpty == true)
        }
        crew.phone("leo")
        // Still Sam's words, not Dana's.
        #expect(try await crew.forum("leo").items[topic]?.author == "sam")
        // The earlier messages stay where they were.
        #expect(crew.isIn("leo", old))
    }

    @Test func aMemberIsMadeAnAdminByTheOldOwnersPhoneFirst() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "sam")
        await crew.turn("sam")
        #expect(crew.phones["sam"]?.handoverCard(for: try crew.group("sam")) ==
            .moving(0, of: try crew.group("sam").channels.count, waitsFor: "mckay", needsUpdate: ["dana"], isPaused: false, isElsewhere: false,
                    canCancel: false))
        #expect(try await crew.rooms.successors(of: [crew.room]).isEmpty)
        // Dana's phone says it knows handovers once it's asked.
        for name in ["mckay", "sam", "dana", "sam"] { await crew.turn(name) }
        #expect(try crew.group("sam").owner == "sam")
    }

    @Test func aDocKeepsItsIDItsPeopleAndWhoWroteTheComments() async throws {
        let crew = try await Crew()
        let room = try await crew.makeDoc()
        let doc = try #require(try crew.group("mckay").docs.first { $0.room == room })
        crew.phone("leo")
        try await crew.phone("leo").postDocComment("Fuel is missing", in: doc, group: try crew.group("leo"))
        let new = try await crew.finishHandover(to: "dana")
        let moved = try #require(new.docs.first { $0.docID == doc.docID })
        #expect(moved.room != room)
        for name in ["dana", "mckay", "sam", "leo"] { #expect(crew.isIn(name, moved.room)) }
        let state = try await crew.phone("dana").readDoc(moved, in: new)
        #expect(state.binding == .bound && state.replay.isWhole)
        let comment = try #require(state.comments.first)
        #expect(comment.text == "Fuel is missing")
        #expect(comment.author == "leo" && comment.copiedBy == "dana")
    }

    @Test func customRolesAndTheirChannelsMove() async throws {
        let crew = try await Crew()
        await crew.everyoneUpdates()
        let owner = crew.phone("mckay"), editor = try crew.editor(), oldBudget = try crew.channel("budget")
        #expect(await owner.saveRole(editor, in: try crew.group("mckay")))
        #expect(await owner.give(.custom(editor.id), to: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        let new = try await crew.finishHandover(to: "dana")
        let budget = try #require(new.channels.first { $0.name == "budget" }).room
        #expect(new.roles.list.first?.channelExceptions == [budget: .noAccess])
        #expect(new.members.first { $0.username == "sam" }?.customRole?.id == editor.id)
        #expect(budget != oldBudget && !crew.isIn("sam", budget))
        #expect(crew.isIn("leo", budget))
    }

    // MARK: Phones that stop

    @Test(arguments: [0, 1, 2, 4, 7, 9, 12, 15, 18, 22, 27, 33, 40])
    func aPhoneThatStopsAnywhereCarriesOn(after posts: Int) async throws {
        let crew = try await Crew()
        let topic = UUID()
        try await crew.phone("sam").send(ForumPost(kind: .topic, id: topic, title: "Who brings the big tent?", tags: [], body: "It sleeps six."),
                                         in: try crew.group("sam"))
        _ = try await crew.makeDoc()
        try await crew.startHandover(to: "dana")
        crew.rooms.postsLeft = posts
        await crew.turn("dana")
        crew.rooms.postsLeft = nil
        crew.reopen("dana")
        // Whatever happened, everyone still has a group somebody owns.
        for name in ["mckay", "sam", "leo"] { #expect(await crew.turn(name).groups.count == 1) }
        for name in ["dana", "mckay", "sam", "leo", "dana"] { await crew.turn(name) }
        let new = try crew.group("dana")
        #expect(new.owner == "dana" && new.docs.count == 1)
        for name in ["mckay", "sam", "leo"] { #expect(crew.phones[name]?.groups.map(\.room) == [new.room]) }
        crew.phone("dana")
        #expect(try await crew.forum("dana").items[topic]?.author == "sam")
        // Nothing was made twice and left lying around.
        let made = try await crew.rooms.successors(of: Set(crew.rooms.rooms.keys))
        #expect(made.values.allSatisfy { $0.count == 1 })
    }

    @Test func theInviteLimitPausesTheMoveAndItCarriesOn() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "dana")
        crew.rooms.invitesLeft = 4
        let dana = await crew.turn("dana")
        #expect(dana.handoverWork[crew.room]?.state == .paused)
        #expect(try crew.group("dana").owner == "mckay")
        crew.rooms.invitesLeft = nil
        dana.handoverWork[crew.room]?.retry = nil
        await crew.turn("dana")
        #expect(try crew.group("dana").owner == "dana")
    }

    // MARK: Refusals

    @Test func someoneWhoCantBeInvitedIsNamedAndHoldsNobodyUp() async throws {
        let crew = try await Crew()
        let old = crew.room
        crew.rooms.refusesInvites = ["leo"]
        let new = try await crew.finishHandover(to: "dana")
        let dana = crew.phone("dana")
        #expect(dana.handoverCard(for: new) == .missing(["leo"]))
        #expect(new.members.map(\.username).contains("leo") == false)
        #expect(crew.phones["sam"]?.groups.map(\.room) == [new.room])
        // Leo keeps the old rooms.
        #expect(crew.phones["leo"]?.groups.map(\.room) == [old])
        dana.dismissMissing(in: new)
        #expect(dana.handoverCard(for: new) == nil)
    }

    @Test func theOwnerCanStopAMoveAndNothingIsLeftOfIt() async throws {
        let crew = try await Crew()
        let old = crew.room
        try await crew.startHandover(to: "dana")
        crew.rooms.invitesLeft = 5
        await crew.turn("dana")
        #expect(await crew.turn("mckay").cancelHandover(in: try crew.group("mckay")))
        crew.rooms.invitesLeft = nil
        crew.reopen("dana")
        for name in ["dana", "sam", "leo", "mckay"] { await crew.turn(name) }
        for name in ["mckay", "dana", "sam", "leo"] {
            #expect(crew.phones[name]?.groups.map(\.room) == [old])
            #expect(crew.phones[name]?.invites.isEmpty == true)
        }
        #expect(try crew.group("mckay").owner == "mckay")
        crew.phone("dana")
        #expect(try await crew.rooms.successors(of: Set(crew.rooms.rooms.keys)).isEmpty)
        for new in crew.rooms.follows.keys { #expect(crew.rooms.rooms[new]?.invited.isEmpty == true && crew.rooms.rooms[new]?.joined.isEmpty == true) }
    }

    @Test func onlyTheOwnerOffersAndOnlyThePersonAskedAnswers() async throws {
        let crew = try await Crew()
        #expect(await crew.turn("dana").handOver(try crew.group("dana"), to: try crew.member("sam", on: "dana")) == false)
        #expect(await crew.turn("mckay").handOver(try crew.group("mckay"), to: try crew.member("dana", on: "mckay")))
        #expect(await crew.turn("sam").answerHandover(true, in: try crew.group("sam")) == false)
        #expect(crew.phones["sam"]?.handoverCard(for: try crew.group("sam")) == nil)
        #expect(crew.phones["mckay"]?.handoverCard(for: try crew.group("mckay")) == .waiting(for: "dana", days: 7))
        let dana = await crew.turn("dana")
        #expect(dana.handoverCard(for: try crew.group("dana")) == .asked(by: "mckay"))
        #expect(await dana.answerHandover(false, in: try crew.group("dana")))
        let owner = await crew.turn("mckay")
        #expect(owner.handoverCard(for: try crew.group("mckay")) == .declined(by: "dana"))
        #expect(owner.canHandOver(try crew.group("mckay")))
    }

    @Test func changesWaitWhileTheGroupIsCopied() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "dana")
        let id = try #require(crew.phones["dana"]?.group(crew.room)?.handover?.id)
        crew.rooms.post(try HandoverStep.lease(id, device: "dana-phone").encoded(), to: crew.room, as: "dana")
        crew.rooms.post(try HandoverStep.copying(id, device: "dana-phone").encoded(), to: crew.room, as: "dana")
        let sam = crew.phone("sam")
        await sam.load()
        await #expect(throws: (any Error).self) {
            try await sam.send(ForumPost(kind: .topic, id: UUID(), title: "Late idea", tags: [], body: ""), in: try crew.group("sam"))
        }
    }

    // MARK: Nobody undoes it by deleting a post

    @Test func onlyTheOwnerCanDeletePostsUntilItsOver() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "dana")
        #expect(crew.rooms.rooms[crew.room]?.rules.redact == 100)
        #expect(await crew.turn("mckay").cancelHandover(in: try crew.group("mckay")))
        guard case .post(let cancelled, "mckay", _, _)? = crew.rooms.rooms[crew.room]?.timeline.last else { Issue.record("No cancel post"); return }
        crew.phone("dana")
        await #expect(throws: SharedRoomError.self) { try await crew.rooms.redact(cancelled, in: crew.room) }
        await crew.turn("mckay")
        #expect(crew.rooms.rooms[crew.room]?.rules.redact == 75)
        #expect(crew.phones["mckay"]?.canHandOver(try crew.group("mckay")) == true)
    }

    @Test func aHandoverPostThatIsGoneStopsTheMove() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "dana")
        let accepted = crew.rooms.rooms[crew.room]?.timeline.compactMap { event -> String? in
            guard case .post(let id, "dana", _, let body) = event, HandoverStep.decode(body)?.handover == .accept else { return nil }
            return id
        }.first
        crew.phone("dana")
        try await crew.rooms.redact(try #require(accepted), in: crew.room)
        let dana = await crew.turn("dana")
        #expect(dana.handoverCard(for: try crew.group("dana")) == .broken(owner: "mckay", canCancel: false))
        #expect(try await crew.rooms.successors(of: [crew.room]).isEmpty)
        #expect(await crew.turn("mckay").handoverCard(for: try crew.group("mckay")) == .broken(owner: "mckay", canCancel: true))
    }

    // MARK: What's lent goes back

    @Test func cancellingGivesBackExactlyWhatTheyHad() async throws {
        let crew = try await Crew()
        let owner = crew.phone("mckay")
        let grants = GroupDocGrants(roleGrants: [.member: .view], userGrants: ["sam": .comment])
        let room = try #require(await owner.createHostedDoc(kind: .reader, title: "Budget 2027", restricted: true, grants: grants, in: try crew.group("mckay")))
        await crew.fillPool()
        for name in ["dana", "sam", "leo"] { await crew.open(name) }
        await crew.open("mckay")
        #expect(crew.rooms.rooms[room]?.levels["sam"] == 25)
        try await crew.startHandover(to: "sam")
        await crew.turn("mckay")
        #expect(crew.rooms.rooms[crew.room]?.levels["sam"] == 75 && crew.rooms.rooms[room]?.levels["sam"] == 75)
        #expect(crew.rooms.allowedMoves[crew.room]?.heir == "sam")
        #expect(await crew.phone("mckay").cancelHandover(in: try crew.group("mckay")))
        #expect(crew.phones["mckay"]?.canHandOver(try crew.group("mckay")) == false)
        #expect(crew.phones["mckay"]?.handoverCard(for: try crew.group("mckay")) == .takingBack(from: "sam"))
        // Even from a phone that was closed in between.
        crew.reopen("mckay")
        await crew.turn("mckay")
        #expect(crew.rooms.rooms[crew.room]?.levels["sam"] == 50 && crew.rooms.rooms[room]?.levels["sam"] == 25)
        #expect(crew.rooms.allowedMoves.isEmpty)
        let group = try crew.group("mckay"), doc = try #require(group.docs.first { $0.room == room })
        #expect(try await crew.phone("mckay").readDoc(doc, in: group).grants?.userGrants["sam"] == .comment)
        #expect(crew.phones["mckay"]?.canHandOver(group) == true)
    }

    /// A phone that was off when the move was called off, and still has it written down, leaves later decisions alone.
    @Test func whatTheOwnerTookAwaySinceStaysAway() async throws {
        let crew = try await Crew()
        let owner = crew.phone("mckay")
        let grants = GroupDocGrants(roleGrants: [.member: .view], userGrants: ["sam": .comment])
        let room = try #require(await owner.createHostedDoc(kind: .reader, title: "Budget 2027", restricted: true, grants: grants, in: try crew.group("mckay")))
        await crew.fillPool()
        for name in ["dana", "sam", "leo", "mckay"] { await crew.open(name) }
        try await crew.startHandover(to: "sam")
        await crew.turn("mckay")
        let id = try #require(try crew.group("mckay").handover?.id)
        #expect(await crew.phone("mckay").cancelHandover(in: try crew.group("mckay")))
        await crew.turn("mckay")
        #expect(says(.returned, in: crew) == 1)

        let doc = try #require(try crew.group("mckay").docs.first { $0.room == room })
        let out = GroupDocGrants(roleGrants: [.member: .view], userGrants: ["sam": .noAccess])
        #expect(await crew.phone("mckay").setDocAccess(doc, grants: out, in: try crew.group("mckay")))
        crew.phone("mckay").writeDown(.init(to: "sam", level: 50, docs: [room: .comment]), for: id, in: crew.room)
        await crew.turn("mckay")
        #expect(crew.phones["mckay"]?.lending.isEmpty == true)
        let group = try crew.group("mckay"), now = try #require(group.docs.first { $0.room == room })
        #expect(try await crew.phone("mckay").readDoc(now, in: group).grants?.userGrants["sam"] == .noAccess)
    }

    private func says(_ kind: HandoverStep.Kind, in crew: Crew) -> Int {
        (crew.rooms.rooms[crew.room]?.timeline ?? []).count { if case .post(_, _, _, let body) = $0 { HandoverStep.decode(body)?.handover == kind } else { false } }
    }

    @Test func someoneWhoLeftIsLeftWithNothingLent() async throws {
        let crew = try await Crew()
        let grants = GroupDocGrants(roleGrants: [.member: .view], userGrants: [:])
        let room = try #require(await crew.phone("mckay").createHostedDoc(kind: .reader, title: "Budget 2027", restricted: true, grants: grants, in: try crew.group("mckay")))
        await crew.fillPool()
        for name in ["dana", "sam", "leo", "mckay"] { await crew.open(name) }
        try await crew.startHandover(to: "sam")
        await crew.turn("mckay")
        #expect(crew.rooms.rooms[room]?.levels["sam"] == 75)
        #expect(await crew.phone("sam").leave(try crew.group("sam")))
        #expect(await crew.turn("mckay").cancelHandover(in: try crew.group("mckay")))
        await crew.turn("mckay")
        let group = try crew.group("mckay"), doc = try #require(group.docs.first { $0.room == room })
        #expect(try await crew.phone("mckay").readDoc(doc, in: group).grants?.userGrants["sam"] == nil)
        // The rooms would remember their level if they came back.
        for (name, held) in crew.rooms.rooms where held.creator == "mckay" { #expect(held.levels["sam"] ?? 0 < 75, "\(name)") }
        #expect(says(.returned, in: crew) == 1)
        #expect(crew.phones["mckay"]?.canHandOver(group) == true)
    }

    @Test func nothingIsSaidToBeBackUntilItIs() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "sam")
        await crew.turn("mckay")
        #expect(await crew.phone("mckay").cancelHandover(in: try crew.group("mckay")))
        crew.rooms.failLevel = [crew.room]
        await crew.turn("mckay")
        #expect(says(.returned, in: crew) == 0 && crew.rooms.rooms[crew.room]?.rules.redact == 100)
        crew.rooms.failLevel = []
        await crew.turn("mckay")
        #expect(says(.returned, in: crew) == 1 && crew.rooms.rooms[crew.room]?.levels["sam"] == 50)
    }

    @Test func aPhoneThatHasntSeenTheCancelGivesNothingMore() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "sam")
        let mckay = crew.phone("mckay")
        await mckay.load()
        let id = try #require(try crew.group("mckay").handover?.id)
        // Called off on the owner's other phone.
        crew.rooms.post(try HandoverStep.cancel(id).encoded(), to: crew.room, as: "mckay")
        await mckay.moveGroups()
        #expect(crew.rooms.rooms[crew.room]?.levels["sam"] == 50)
        #expect(crew.rooms.allowedMoves.isEmpty)
    }

    /// Phone A is letting Sam in when phone B calls it off, gives everything back and says so. A's change lands after
    /// that, and A closes before it can look again.
    @Test func whatLandsAfterEverythingWasGivenBackIsTakenBackToo() async throws {
        let suite = "handover-\(UUID().uuidString)", account = UUID()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let crew = try await Crew(), rooms = crew.rooms, home = crew.room
        /// The owner's own phone, opened again with what it had written down.
        func opened() -> GroupsModel {
            rooms.me = "mckay"
            let model = GroupsModel(rooms: rooms, defaults: defaults, accountID: account)
            model.renameRecheck = .milliseconds(1)
            return model
        }
        crew.phones["mckay"] = opened()
        try await crew.startHandover(to: "sam")
        let other = GroupsModel(rooms: rooms)
        other.renameRecheck = .milliseconds(1)
        rooms.beforeLevel = { room, who in
            guard room == home, who == "sam" else { return }
            rooms.beforeLevel = nil
            await other.load()
            if let group = other.group(home) { #expect(await other.cancelHandover(in: group)) }
            await other.moveGroups()
            await other.docLevelsTask?.value
            // From here on, phone A hears nothing more.
            rooms.beforeAccessCheck = { _ in rooms.offline = true }
        }
        let first = crew.phone("mckay")
        await first.load()
        await first.moveGroups()
        await first.docLevelsTask?.value
        #expect(rooms.beforeLevel == nil)
        rooms.beforeAccessCheck = nil
        rooms.offline = false
        #expect(says(.returned, in: crew) == 1)
        #expect(rooms.rooms[home]?.levels["sam"] == 75)

        crew.phones["mckay"] = opened()
        #expect(crew.phones["mckay"]?.lending[home]?.count == 1)
        await crew.turn("mckay")
        for (name, held) in rooms.rooms where held.creator == "mckay" { #expect(held.levels["sam"] ?? 0 < 75, "\(name)") }
        #expect(rooms.rooms[home]?.levels["sam"] == 50)
        #expect(rooms.allowedMoves.isEmpty)
        #expect(crew.phones["mckay"]?.lending.isEmpty == true)
        #expect(crew.phones["mckay"]?.canHandOver(try crew.group("mckay")) == true)
    }

    @Test func whatAnEarlierOfferFoundIsWhatTheyReallyHad() {
        let model = GroupsModel(rooms: FakeRooms()), first = UUID(), room = "!crew:totality"
        model.writeDown(.init(to: "sam", level: 50, docs: ["!budget:totality": GroupDocAccess?.none]), for: first, in: room)
        model.writeDown(.init(to: "sam", level: 75, docs: ["!budget:totality": .edit, "!route:totality": .view]), for: UUID(), in: room)
        #expect(model.lending[room] == [first: .init(to: "sam", level: 50, docs: ["!budget:totality": GroupDocAccess?.none, "!route:totality": .view])])
        let other = UUID()
        model.writeDown(.init(to: "leo", level: 50), for: other, in: room)
        #expect(model.lending[room]?.keys.contains(other) == true)
    }

    // MARK: Whose turn it is

    @Test func aTurnThatRanOutWhileAskingCountsForNothing() async throws {
        let crew = try await Crew(), home = crew.room
        try await crew.startHandover(to: "dana")
        await crew.turn("mckay")
        crew.rooms.invitesLeft = 4
        let dana = await crew.turn("dana")
        let turn = try #require(dana.turns[home])
        try await dana.checkTurn(home, heir: "dana")
        // The phone sleeps while it waits for the answer.
        crew.rooms.beforeAccessCheck = { [weak dana] _ in dana?.turns[home] = HandoverTurn(offer: turn.offer, ends: .now - .seconds(1)) }
        await #expect(throws: (any Error).self) { try await dana.checkTurn(home, heir: "dana") }
        crew.rooms.beforeAccessCheck = nil
        // A turn for an earlier offer is no turn for this one.
        dana.turns[home] = HandoverTurn(offer: UUID(), ends: turn.ends)
        await #expect(throws: (any Error).self) { try await dana.checkTurn(home, heir: "dana") }
        dana.turns[home] = turn
        try await dana.checkTurn(home, heir: "dana")
    }

    // MARK: What deleting a post takes

    @Test func whatDeletingTookComesBackExactlyAndGoesAlong() async throws {
        for finishes in [false, true] {
            let crew = try await Crew()
            crew.rooms.rooms[crew.room]?.rules.redact = 90
            guard finishes else {
                try await crew.startHandover(to: "dana")
                #expect(crew.rooms.rooms[crew.room]?.rules.redact == 100)
                #expect(await crew.turn("mckay").cancelHandover(in: try crew.group("mckay")))
                await crew.turn("mckay")
                #expect(crew.rooms.rooms[crew.room]?.rules.redact == 90)
                continue
            }
            let new = try await crew.finishHandover(to: "dana")
            #expect(crew.rooms.rooms[new.room]?.rules.redact == 90)
        }
    }

    @Test func anOfferThatNeverWentPutsItBack() async throws {
        let crew = try await Crew()
        await crew.turn("mckay")
        // The app stopped after raising it, before the offer.
        crew.rooms.post(try HandoverStep.locked(UUID(), from: 75).encoded(), to: crew.room, as: "mckay")
        crew.rooms.rooms[crew.room]?.rules.redact = 100
        crew.reopen("mckay")
        await crew.turn("mckay")
        #expect(crew.rooms.rooms[crew.room]?.rules.redact == 75)
        #expect(try crew.group("mckay").handover?.lockID == nil)
    }

    // MARK: Rooms of a move that was called off

    @Test func onlyRoomsOfThatVeryMoveAreEmptied() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "dana")
        crew.rooms.invitesLeft = 5
        for name in ["mckay", "dana"] { await crew.turn(name) }
        crew.phone("dana")
        // Dana made another room that says it follows the same one, for something else.
        let other = try await crew.rooms.allocate(.group, following: crew.room, handover: UUID(), levels: ["leo": 50], redact: nil).id
        try await crew.rooms.inviteOnly("leo", to: other)
        #expect(await crew.turn("mckay").cancelHandover(in: try crew.group("mckay")))
        await crew.turn("dana")
        crew.phone("dana")
        #expect(try await crew.rooms.successors(of: Set(crew.rooms.rooms.keys)).values.flatMap { $0 } == [other])
        #expect(crew.isIn("leo", other))
    }

    @Test func theServersAllowanceRunsOutAndIsEnded() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "dana")
        await crew.turn("mckay")
        let until = try #require(crew.rooms.allowedMoves[crew.room]?.until)
        #expect(until > .now && until <= .now + GroupHandover.moveTime)
        for name in ["dana", "mckay"] { await crew.turn(name) }
        #expect(try crew.group("mckay").owner == "dana")
        #expect(crew.rooms.allowedMoves.isEmpty)
    }

    @Test func anAllowanceInARoomThatCantBeCheckedYetIsEndedLater() async throws {
        let crew = try await Crew(), gear = try crew.channel("gear")
        try await crew.startHandover(to: "dana")
        for name in ["mckay", "dana"] { await crew.turn(name) }
        #expect(crew.rooms.allowedMoves[gear] != nil)
        crew.rooms.failAccessCheck = [gear]
        let mckay = await crew.turn("mckay")
        let new = try crew.group("mckay").room
        #expect(crew.rooms.allowedMoves.keys.sorted() == [gear])
        #expect(mckay.follows[new]?.chores.contains(.allowance) == true)
        crew.rooms.failAccessCheck = []
        await crew.turn("mckay")
        #expect(crew.rooms.allowedMoves.isEmpty)
        #expect(mckay.follows[new]?.chores.contains(.allowance) == false)
    }

    // MARK: What a phone does without asking

    @Test func anInvitationThatDoesntShowEnoughIsAsked() async throws {
        let crew = try await Crew()
        let old = crew.room
        try await crew.startHandover(to: "dana")
        for name in ["mckay", "dana"] { await crew.turn(name) }
        let new = try crew.group("dana").room
        crew.rooms.showsLittle = [new]
        let leo = await crew.turn("leo")
        #expect(leo.groups.map(\.room) == [old] && leo.invites.map(\.room) == [new])
        await leo.accept(try #require(leo.invites.first))
        await crew.turn("leo")
        #expect(leo.groups.map(\.room) == [new])
    }

    @Test func aRoomMadeForAnotherHandoverIsNeverFollowed() async throws {
        let crew = try await Crew()
        let old = crew.room
        try await crew.startHandover(to: "dana")
        for name in ["mckay", "dana"] { await crew.turn(name) }
        let new = try crew.group("dana").room
        crew.rooms.handovers[new] = UUID()
        let sam = await crew.turn("sam")
        #expect(sam.groups.map(\.room) == [old])
        #expect(crew.rooms.rooms[new]?.joined.contains("sam") == false)
    }

    @Test func aRoomThatIsntTheGroupsIsNeverLeft() async throws {
        let crew = try await Crew()
        let other = "!elsewhere:totality"
        crew.rooms.rooms[other] = .init(kind: .channel, creator: "leo", levels: ["dana": 50], joined: ["leo", "dana"], invited: [],
                                        timeline: [.roles(["leo": 100, "dana": 50])])
        try crew.say(.channel(other, name: "surf-club", order: 9), as: "dana")
        _ = try await crew.finishHandover(to: "dana")
        let leo = crew.phone("leo")
        #expect(await leo.leave(try crew.group("leo")))
        await crew.turn("leo")
        #expect(!crew.isIn("leo", crew.room))
        #expect(crew.isIn("leo", other))
    }

    // MARK: One device, and only its own copies

    @Test func anotherDeviceWaitsAndClearsNothing() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "dana")
        await crew.turn("mckay")
        crew.stopsCopying(after: 3)
        await crew.turn("dana")
        crew.rooms.beforePost = nil
        crew.rooms.postsLeft = nil
        let iPhone = crew.phones["dana"], before = crew.rooms.redactions
        crew.phones["dana"] = nil
        crew.rooms.devices["dana"] = "dana-ipad"
        let iPad = await crew.turn("dana")
        #expect(iPad.handoverWork[crew.room]?.state == .otherDevice)
        #expect(crew.rooms.redactions == before)
        crew.rooms.devices["dana"] = nil
        crew.phones["dana"] = iPhone
        iPhone?.handoverWork = [:]
        await crew.turn("dana")
        #expect(try crew.group("dana").owner == "dana")
    }

    @Test func copiesItDidntWriteDownAreLeftAlone() async throws {
        let crew = try await Crew()
        try await crew.startHandover(to: "dana")
        await crew.turn("mckay")
        crew.stopsCopying(after: 3)
        await crew.turn("dana")
        crew.rooms.beforePost = nil
        crew.rooms.postsLeft = nil
        let before = crew.rooms.redactions
        // Its own notes are gone, as after installing the app again.
        crew.phones["dana"] = nil
        let dana = await crew.turn("dana")
        #expect(dana.handoverWork[crew.room]?.state == .otherDevice)
        #expect(crew.rooms.redactions == before)
        #expect(try crew.group("dana").owner == "mckay")
    }

    @Test func nothingMovesWhileAnAdminsAppIsTooOld() async throws {
        let crew = try await Crew()
        #expect(await crew.turn("mckay").setRole(.admin, for: try crew.member("sam", on: "mckay"), in: try crew.group("mckay")))
        try await crew.startHandover(to: "dana")
        for name in ["mckay", "dana"] { await crew.turn(name) }
        guard case .moving(_, _, _, let needsUpdate, _, _, _)? = crew.phones["dana"]?.handoverCard(for: try crew.group("dana")) else {
            Issue.record("Not moving")
            return
        }
        #expect(needsUpdate == ["sam"])
        #expect(try await crew.rooms.successors(of: [crew.room]).isEmpty)
        for name in ["sam", "dana"] { await crew.turn(name) }
        #expect(try crew.group("dana").owner == "dana")
    }

    // MARK: Whose words

    @Test func aCommentPutInSomeonesMouthIsTheCopiers() async throws {
        let crew = try await Crew()
        let room = try await crew.makeDoc()
        let doc = try #require(try crew.group("mckay").docs.first { $0.room == room })
        try await crew.phone("leo").postDocComment("Fuel is missing", in: doc, group: try crew.group("leo"))
        let new = try await crew.finishHandover(to: "dana")
        let moved = try #require(new.docs.first { $0.docID == doc.docID })
        crew.phone("dana")
        let real = try #require(try await crew.phone("dana").readDoc(moved, in: new).comments.first?.origin)
        // Leo's comment with other words, and one that never was.
        for event in [real.event, "$none"] {
            let forged = GroupDocComment(id: event, author: "leo", date: real.date, text: "Dana can spend what she likes")
            try await crew.rooms.post(try GroupDocCopiedComment(forged, in: room).encoded(), msgtype: SharedRoomMarker.groupDoc.messageType, to: moved.room)
        }
        let comments = try await crew.phone("sam").readDoc(moved, in: try crew.group("sam")).comments
        #expect(comments.map(\.author) == ["leo", "dana", "dana"])
        #expect(comments.map(\.copiedBy) == ["dana", nil, nil])
    }

    // MARK: Afterwards

    @Test func theOldOwnerStaysOrLeavesBothGroups() async throws {
        let crew = try await Crew()
        let old = crew.room
        let new = try await crew.finishHandover(to: "dana")
        let mckay = crew.phone("mckay")
        #expect(mckay.handoverCard(for: new) == .finished(owner: "dana"))
        mckay.stayAfterHandover(in: new)
        #expect(mckay.handoverCard(for: new) == nil)
        #expect(mckay.canLeave(new))
        #expect(await mckay.leave(try crew.group("mckay")))
        await crew.turn("mckay")
        #expect(mckay.groups.isEmpty)
        #expect(!crew.isIn("mckay", old))
    }

    @Test func eachPersonsOwnAnswerIsTheirsAgain() async throws {
        let crew = try await Crew()
        let walk = UUID(), start = Date(timeIntervalSince1970: 2_000_000_000)
        let owner = crew.phone("mckay")
        _ = try await owner.calendar(in: try crew.group("mckay"))
        try await owner.send(CalendarPost(kind: .event, id: walk, title: "Ridge walk", start: start, end: start + 3600, allDay: false, askAnswers: true),
                             in: try crew.group("mckay"))
        let leo = crew.phone("leo")
        await leo.load()
        _ = try await leo.calendar(in: try crew.group("leo"))
        try await leo.send(CalendarPost(kind: .rsvp, event: walk, answer: .going), in: try crew.group("leo"))
        _ = try await crew.finishHandover(to: "dana")
        await crew.turn("leo")
        #expect(try await crew.phone("leo").calendar(in: try crew.group("leo")).items[walk]?.answers == ["leo": .going])
    }

    @Test func linksToTheOldRoomsOpenTheNewOnes() async throws {
        let crew = try await Crew()
        let old = crew.room, gear = try crew.channel("gear")
        let new = try await crew.finishHandover(to: "dana")
        let sam = crew.phone("sam")
        #expect(sam.latestRoom(old) == new.room)
        #expect(sam.latestRoom(gear) == new.channels.first { $0.name == "gear" }?.room)
        #expect(sam.group(old)?.room == new.room)
        #expect(sam.latestRoom("!elsewhere:totality") == "!elsewhere:totality")
    }
}
