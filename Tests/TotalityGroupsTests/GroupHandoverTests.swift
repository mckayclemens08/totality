import Foundation
import Testing
@testable import TotalityGroups

/// mckay made Trail Crew and hands it to dana. The rules only: `GroupHandoverMoveTests` has the move itself.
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
        var handover = GroupHandover(owner: "mckay", room: group)
        take(.offer(id, to: "dana"), "mckay", in: &handover, after: 0)
        take(.accept(id), "dana", in: &handover)
        return handover
    }

    @Test func aWholeHandover() {
        var handover = moving()
        #expect(handover.phase == .moving)
        #expect(take(.moved(id, from: gear, to: "!gear2:totality"), "dana", in: &handover))
        // Not before every room has one to follow it.
        #expect(!take(.finished(id), "dana", in: &handover))
        #expect(take(.moved(id, from: group, to: "!crew2:totality"), "dana", in: &handover))
        #expect(take(.finished(id), "dana", in: &handover))
        #expect(handover.phase == .finished)
    }

    @Test func onlyTheOwnerOffersAndOnlyToSomeoneInTheGroup() {
        var handover = GroupHandover(owner: "mckay", room: group)
        #expect(!take(.offer(id, to: "dana"), "dana", in: &handover))
        #expect(!take(.offer(id, to: "sam"), "dana", in: &handover))
        #expect(!take(.offer(id, to: "mckay"), "mckay", in: &handover))
        #expect(!take(.offer(id, to: "eve"), "mckay", in: &handover))
        #expect(handover.phase == .none)
    }

    @Test func onlyThePersonAskedAnswersAndInTime() {
        var handover = GroupHandover(owner: "mckay", room: group)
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
        var handover = GroupHandover(owner: "mckay", room: group)
        take(.offer(id, to: "dana"), "mckay", in: &handover, after: 0)
        #expect(!take(.cancel(id), "sam", in: &handover))
        #expect(take(.cancel(id), "mckay", in: &handover))
        #expect(!take(.accept(id), "dana", in: &handover))
        #expect(!take(.offer(id, to: "dana"), "mckay", in: &handover))
        #expect(take(.offer(UUID(), to: "sam"), "mckay", in: &handover))
    }

    @Test func aMoveUnderWayBelongsToOnePersonAndTheOwnerCanStopIt() {
        var handover = moving()
        #expect(!take(.offer(UUID(), to: "sam"), "mckay", in: &handover))
        #expect(!take(.cancel(id), "dana", in: &handover))
        take(.moved(id, from: gear, to: "!gear2:totality"), "dana", in: &handover)
        #expect(take(.cancel(id), "mckay", in: &handover))
        #expect(handover.phase == .none && handover.wasCancelled)
        #expect(handover.abandoned == ["!gear2:totality"])
        // Dana's phone, still going, changes nothing.
        #expect(!take(.moved(id, from: group, to: "!crew2:totality"), "dana", in: &handover))
        // The rooms of a stopped move are never used for the next one.
        let again = UUID()
        take(.offer(again, to: "dana"), "mckay", in: &handover)
        take(.accept(again), "dana", in: &handover)
        #expect(!take(.moved(again, from: gear, to: "!gear2:totality"), "dana", in: &handover))
        #expect(take(.moved(again, from: gear, to: "!gear3:totality"), "dana", in: &handover))
    }

    @Test func aDocNobodyCanOpenDoesntHoldItUpButTheGroupItselfAlwaysMoves() {
        var handover = moving()
        #expect(!take(.left(id, gear), "sam", in: &handover))
        #expect(!take(.left(id, group), "dana", in: &handover))
        #expect(take(.left(id, gear), "mckay", in: &handover))
        #expect(!take(.finished(id), "dana", in: &handover))
        take(.moved(id, from: group, to: "!crew2:totality"), "dana", in: &handover)
        #expect(!take(.finished(id), "mckay", in: &handover))
        #expect(take(.finished(id), "dana", in: &handover))
        #expect(!take(.cancel(id), "mckay", in: &handover))
    }

    @Test func changesWaitOnlyWhileCopyingAndNeverForLong() {
        var handover = moving()
        #expect(!handover.isCopying(at: asked + 120))
        #expect(!take(.copying(id), "sam", in: &handover))
        #expect(take(.copying(id), "dana", in: &handover, after: 100))
        #expect(handover.isCopying(at: asked + 120))
        #expect(!handover.isCopying(at: asked + 100 + GroupHandover.copyTime))
    }

    @Test func linksFollowTheRoomsHoweverTheyAreWritten() {
        let ids = [UUID(): UUID()], old = ids.keys.first!, new = ids.values.first!
        let links = HandoverLinks(rooms: ["!ab/c:totality": "!xy+z:totality"], ids: ids)
        #expect(links.apply("room=!ab/c:totality") == "room=!xy+z:totality")
        #expect(links.apply("room=%21ab%2Fc%3Atotality") == "room=%21xy%2Bz%3Atotality")
        #expect(links.apply(old.uuidString) == new.uuidString)
        #expect(links.apply("Bring the big tent") == "Bring the big tent")
    }

    @Test func forgedSuccessorsAreRefused() {
        var handover = moving()
        for sender in ["sam", "mckay"] { #expect(!take(.moved(id, from: gear, to: "!trap:totality"), sender, in: &handover)) }
        #expect(!take(.moved(id, from: "!other:totality", to: "!trap:totality"), "dana", in: &handover))
        #expect(!take(.moved(id, from: gear, to: group), "dana", in: &handover))
        #expect(!take(.moved(id, from: gear, to: "https://example.com"), "dana", in: &handover))
        #expect(take(.moved(id, from: gear, to: "!gear2:totality"), "dana", in: &handover))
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
        var handover = GroupHandover(owner: "mckay", room: group)
        for (step, sender) in steps {
            take(try JSONDecoder().decode(HandoverStep.self, from: JSONEncoder().encode(step)), sender, in: &handover)
        }
        #expect(handover.phase == .moving && handover.moved == [gear: "!gear2:totality"])
    }

    /// The app of today skips these posts.
    @Test func groupsReadsNothingFromThem() throws {
        let body = String(decoding: try JSONEncoder().encode(HandoverStep.offer(id, to: "dana")), as: UTF8.self)
        #expect(GroupPost.decode(body) == nil)
    }
}
