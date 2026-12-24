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
            await model.moveGroups()
            await model.poolTopUpTask?.value
        }
        return model
    }

    /// The app was closed and opened again: only what's in the rooms is left.
    func reopen(_ name: String) { phones[name] = nil }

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
            .moving(0, of: try crew.group("sam").channels.count, waitsFor: "mckay", isPaused: false, canCancel: false))
        #expect(try await crew.rooms.successors(of: [crew.room]).isEmpty)
        for name in ["mckay", "sam"] { await crew.turn(name) }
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

    @Test(arguments: [0, 1, 2, 4, 7, 9, 12, 15, 18, 22, 27])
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
        guard case .moving(_, _, nil, isPaused: true, canCancel: false) = dana.handoverCard(for: try crew.group("dana")) else {
            Issue.record("It should say it's paused.")
            return
        }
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
        crew.rooms.post(try HandoverStep.copying(id).encoded(), to: crew.room, as: "dana")
        let sam = crew.phone("sam")
        await sam.load()
        await #expect(throws: (any Error).self) {
            try await sam.send(ForumPost(kind: .topic, id: UUID(), title: "Late idea", tags: [], body: ""), in: try crew.group("sam"))
        }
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
