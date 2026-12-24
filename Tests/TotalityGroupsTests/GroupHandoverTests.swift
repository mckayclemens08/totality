import Foundation
import Testing
@testable import TotalityGroups

/// mckay made Trail Crew and hands it to dana. The rules only; no room is made.
@Suite("Group handover rules")
struct GroupHandoverTests {
    private let group = "!crew:totality", gear = "!gear:totality"
    private let people: Set<String> = ["mckay", "dana", "sam"]
    private let asked = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = UUID()
    private var rooms: Set<String> { [group, gear] }

    @discardableResult
    private func take(_ step: HandoverStep, _ sender: String, in handover: inout GroupHandover, after seconds: TimeInterval = 60) -> Bool {
        handover.take(step, from: sender, at: asked + seconds, people: people, rooms: rooms)
    }

    private func moving() -> GroupHandover {
        var handover = GroupHandover(owner: "mckay")
        take(.offer(id, to: "dana"), "mckay", in: &handover, after: 0)
        take(.accept(id), "dana", in: &handover)
        return handover
    }

    @Test func aWholeHandover() {
        var handover = moving()
        #expect(handover.phase == .moving)
        #expect(handover.next(in: [group, gear], group: group) == gear)
        #expect(take(.moved(id, from: gear, to: "!gear2:totality"), "dana", in: &handover))
        #expect(handover.next(in: [group, gear], group: group) == group)
        // Not before every room has one to follow it.
        #expect(!take(.finished(id), "dana", in: &handover))
        #expect(take(.moved(id, from: group, to: "!crew2:totality"), "dana", in: &handover))
        #expect(handover.next(in: [group, gear], group: group) == nil)
        #expect(take(.finished(id), "dana", in: &handover))
        #expect(handover.phase == .finished)
    }

    @Test func onlyTheOwnerOffersAndOnlyToSomeoneInTheGroup() {
        var handover = GroupHandover(owner: "mckay")
        #expect(!take(.offer(id, to: "dana"), "dana", in: &handover))
        #expect(!take(.offer(id, to: "sam"), "dana", in: &handover))
        #expect(!take(.offer(id, to: "mckay"), "mckay", in: &handover))
        #expect(!take(.offer(id, to: "eve"), "mckay", in: &handover))
        #expect(handover.phase == .none)
    }

    @Test func onlyThePersonAskedAnswersAndInTime() {
        var handover = GroupHandover(owner: "mckay")
        take(.offer(id, to: "dana"), "mckay", in: &handover, after: 0)
        #expect(!take(.accept(id), "sam", in: &handover))
        #expect(!take(.accept(id), "mckay", in: &handover))
        #expect(!take(.accept(UUID()), "dana", in: &handover))
        #expect(!take(.accept(id), "dana", in: &handover, after: GroupHandover.answerTime))
        #expect(handover.phase == .asked)
        #expect(take(.decline(id), "dana", in: &handover))
        #expect(handover.phase == .declined)
    }

    @Test func aCancelledOfferCantBeAcceptedOrUsedAgain() {
        var handover = GroupHandover(owner: "mckay")
        take(.offer(id, to: "dana"), "mckay", in: &handover, after: 0)
        #expect(!take(.cancel(id), "sam", in: &handover))
        #expect(take(.cancel(id), "mckay", in: &handover))
        #expect(!take(.accept(id), "dana", in: &handover))
        #expect(!take(.offer(id, to: "dana"), "mckay", in: &handover))
        #expect(take(.offer(UUID(), to: "sam"), "mckay", in: &handover))
    }

    @Test func aMoveUnderWayCantBeCancelledOrOfferedToSomeoneElse() {
        var handover = moving()
        #expect(!take(.cancel(id), "mckay", in: &handover))
        #expect(!take(.offer(UUID(), to: "sam"), "mckay", in: &handover))
        #expect(handover.heir == "dana")
    }

    @Test func forgedSuccessorsAreRefused() {
        var handover = moving()
        for sender in ["sam", "mckay"] { #expect(!take(.moved(id, from: gear, to: "!trap:totality"), sender, in: &handover)) }
        #expect(!take(.moved(id, from: "!other:totality", to: "!trap:totality"), "dana", in: &handover))
        #expect(!take(.moved(id, from: gear, to: group), "dana", in: &handover))
        #expect(!take(.moved(id, from: gear, to: "https://example.com"), "dana", in: &handover))
        #expect(take(.moved(id, from: gear, to: "!gear2:totality"), "dana", in: &handover))
        // Dana says so, but the server says someone else made it, or doesn't know.
        #expect(handover.successor(of: gear) { _ in "sam" } == nil)
        #expect(handover.successor(of: gear) { _ in nil } == nil)
        #expect(handover.successor(of: gear) { _ in "dana" } == "!gear2:totality")
    }

    @Test func aSecondTryNeverSendsPeopleToTwoRooms() {
        var handover = moving()
        take(.moved(id, from: gear, to: "!gear2:totality"), "dana", in: &handover)
        #expect(!take(.moved(id, from: gear, to: "!gear3:totality"), "dana", in: &handover))
        #expect(!take(.moved(id, from: group, to: "!gear2:totality"), "dana", in: &handover))
        #expect(handover.moved == [gear: "!gear2:totality"])
    }

    @Test func anotherPhonePicksUpWhereItStopped() throws {
        let steps: [(HandoverStep, String)] = [
            (.offer(id, to: "dana"), "mckay"), (.accept(id), "dana"), (.moved(id, from: gear, to: "!gear2:totality"), "dana"),
        ]
        var handover = GroupHandover(owner: "mckay")
        for (step, sender) in steps {
            take(try JSONDecoder().decode(HandoverStep.self, from: JSONEncoder().encode(step)), sender, in: &handover)
        }
        #expect(handover.next(in: [group, gear], group: group) == group)
    }

    /// The app of today skips these posts.
    @Test func groupsReadsNothingFromThem() throws {
        let body = String(decoding: try JSONEncoder().encode(HandoverStep.offer(id, to: "dana")), as: UTF8.self)
        #expect(GroupPost.decode(body) == nil)
    }
}
