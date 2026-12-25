import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// mckay made Trail Crew and hands it to dana. The rules only: `GroupHandoverMoveTests` has the move itself.
@Suite("Group handover rules")
struct GroupHandoverTests {
    private let group = "!crew:totality", gear = "!gear:totality"
    private let people: Set<String> = ["mckay", "dana", "sam"]
    private let asked = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = UUID()
    private var rooms: Set<String> { [group, gear] }

    /// Every step of the move comes from this device of Dana's, unless a test says another.
    private let phone = "dana-phone"

    @discardableResult
    private func take(_ step: HandoverStep, _ sender: String, in handover: inout GroupHandover, after seconds: TimeInterval = 60) -> Bool {
        handover.take(step, from: sender, at: asked + seconds, people: people, rooms: rooms)
    }

    private func moving() -> GroupHandover {
        var handover = GroupHandover(owner: "mckay", room: group)
        take(.offer(id, to: "dana"), "mckay", in: &handover, after: 0)
        take(.accept(id), "dana", in: &handover)
        take(.lease(id, device: phone), "dana", in: &handover)
        return handover
    }

    @Test func aWholeHandover() {
        var handover = moving()
        #expect(handover.phase == .moving)
        #expect(take(.moved(id, from: gear, to: "!gear2:totality", device: phone), "dana", in: &handover))
        // Not before every room has one to follow it.
        #expect(!take(.finished(id, device: phone), "dana", in: &handover))
        #expect(take(.moved(id, from: group, to: "!crew2:totality", device: phone), "dana", in: &handover))
        #expect(take(.finished(id, device: phone), "dana", in: &handover))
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
        take(.moved(id, from: gear, to: "!gear2:totality", device: phone), "dana", in: &handover)
        #expect(take(.cancel(id), "mckay", in: &handover))
        #expect(handover.phase == .none && handover.cancelled == [id: "dana"])
        #expect(handover.abandoned == ["!gear2:totality"])
        // Dana's phone, still going, changes nothing.
        #expect(!take(.moved(id, from: group, to: "!crew2:totality", device: phone), "dana", in: &handover))
        // The rooms of a stopped move are never used for the next one.
        let again = UUID()
        take(.offer(again, to: "dana"), "mckay", in: &handover)
        take(.accept(again), "dana", in: &handover)
        take(.lease(again, device: phone), "dana", in: &handover)
        #expect(!take(.moved(again, from: gear, to: "!gear2:totality", device: phone), "dana", in: &handover))
        #expect(take(.moved(again, from: gear, to: "!gear3:totality", device: phone), "dana", in: &handover))
    }

    @Test func aDocNobodyCanOpenDoesntHoldItUpButTheGroupItselfAlwaysMoves() {
        var handover = moving()
        #expect(!take(.left(id, gear), "sam", in: &handover))
        #expect(!take(.left(id, group), "dana", in: &handover))
        #expect(take(.left(id, gear), "mckay", in: &handover))
        #expect(!take(.finished(id, device: phone), "dana", in: &handover))
        take(.moved(id, from: group, to: "!crew2:totality", device: phone), "dana", in: &handover)
        #expect(!take(.finished(id, device: phone), "mckay", in: &handover))
        #expect(take(.finished(id, device: phone), "dana", in: &handover))
        #expect(!take(.cancel(id), "mckay", in: &handover))
    }

    @Test func changesWaitOnlyWhileCopyingAndNeverForLong() {
        var handover = moving()
        #expect(!handover.isCopying(at: asked + 120))
        #expect(!take(.copying(id, device: phone), "sam", in: &handover))
        #expect(take(.copying(id, device: phone), "dana", in: &handover, after: 100))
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
        for sender in ["sam", "mckay"] { #expect(!take(.moved(id, from: gear, to: "!trap:totality", device: phone), sender, in: &handover)) }
        #expect(!take(.moved(id, from: "!other:totality", to: "!trap:totality", device: phone), "dana", in: &handover))
        #expect(!take(.moved(id, from: gear, to: group, device: phone), "dana", in: &handover))
        #expect(!take(.moved(id, from: gear, to: "https://example.com", device: phone), "dana", in: &handover))
        #expect(take(.moved(id, from: gear, to: "!gear2:totality", device: phone), "dana", in: &handover))
    }

    @Test func aSecondTryNeverSendsPeopleToTwoRooms() {
        var handover = moving()
        take(.moved(id, from: gear, to: "!gear2:totality", device: phone), "dana", in: &handover)
        #expect(!take(.moved(id, from: gear, to: "!gear3:totality", device: phone), "dana", in: &handover))
        #expect(!take(.moved(id, from: group, to: "!gear2:totality", device: phone), "dana", in: &handover))
        #expect(handover.moved == [gear: "!gear2:totality"])
    }

    @Test func anotherPhonePicksUpWhereItStopped() throws {
        let steps: [(HandoverStep, String)] = [
            (.offer(id, to: "dana"), "mckay"), (.accept(id), "dana"), (.lease(id, device: phone), "dana"),
            (.moved(id, from: gear, to: "!gear2:totality", device: phone), "dana"),
        ]
        var handover = GroupHandover(owner: "mckay", room: group)
        for (step, sender) in steps {
            take(try JSONDecoder().decode(HandoverStep.self, from: JSONEncoder().encode(step)), sender, in: &handover)
        }
        #expect(handover.phase == .moving && handover.moved == [gear: "!gear2:totality"])
    }

    // MARK: Missing posts

    @Test func aMissingPostStopsItUntilTheOwnerStartsAgain() {
        var handover = moving()
        take(.moved(id, from: gear, to: "!gear2:totality", device: phone), "dana", in: &handover)
        take(.moved(id, from: group, to: "!crew2:totality", device: phone), "dana", in: &handover)
        // Someone else's, or from before it began, says nothing about it.
        handover.missed(from: "sam", at: asked + 70)
        handover.missed(from: "mckay", at: asked - 70)
        #expect(!handover.hasGap)
        handover.missed(from: "mckay", at: asked + 70)
        #expect(handover.hasGap)
        #expect(!take(.finished(id, device: phone), "dana", in: &handover))
        #expect(take(.cancel(id), "mckay", in: &handover))
        #expect(take(.offer(UUID(), to: "dana"), "mckay", in: &handover))
        #expect(!handover.hasGap)
    }

    @Test func anOfferWithAPostMissingCantBeAccepted() {
        var handover = GroupHandover(owner: "mckay", room: group)
        take(.offer(id, to: "dana"), "mckay", in: &handover, after: 0)
        handover.missed(from: "mckay", at: asked + 30)
        #expect(!take(.accept(id), "dana", in: &handover))
        #expect(handover.phase == .asked)
    }

    // MARK: One device at a time

    @Test func onlyTheDeviceWhoseTurnItIsMovesAnything() {
        var handover = moving()
        #expect(!take(.lease(id, device: "dana-ipad"), "dana", in: &handover))
        #expect(!take(.lease(id, device: "sam-phone"), "sam", in: &handover))
        #expect(!take(.moved(id, from: gear, to: "!gear2:totality", device: "dana-ipad"), "dana", in: &handover))
        #expect(take(.moved(id, from: gear, to: "!gear2:totality", device: phone), "dana", in: &handover))
    }

    @Test func aTurnThatRanOutGoesToTheOtherDevice() {
        var handover = moving()
        let late = 60 + GroupHandover.leaseTime
        #expect(!take(.moved(id, from: gear, to: "!gear2:totality", device: phone), "dana", in: &handover, after: late))
        #expect(take(.lease(id, device: "dana-ipad"), "dana", in: &handover, after: late))
        #expect(!take(.lease(id, device: phone), "dana", in: &handover, after: late + 1))
        #expect(!take(.finished(id, device: phone), "dana", in: &handover, after: late + 1))
        #expect(take(.moved(id, from: gear, to: "!gear2:totality", device: "dana-ipad"), "dana", in: &handover, after: late + 1))
    }

    @Test func aTurnIsNeverLongerThanAnyOther() {
        var handover = moving()
        var step = HandoverStep.lease(id, device: phone)
        step.seconds = 1_000_000
        #expect(take(step, "dana", in: &handover))
        #expect(handover.lease?.until == asked + 60 + GroupHandover.leaseTime)
    }

    // MARK: What the new owner is lent

    @Test func whatTheyHadIsKeptUntilTheOwnerGivesItBack() {
        var handover = moving()
        #expect(!take(.lent(id, level: 50, role: nil), "dana", in: &handover))
        #expect(take(.lent(id, level: 50, role: nil), "mckay", in: &handover))
        // Said again after a crash, it would name what they were lent.
        #expect(!take(.lent(id, level: 75, role: nil), "mckay", in: &handover))
        #expect(take(.lent(id, doc: gear, access: nil), "mckay", in: &handover))
        #expect(!take(.lent(id, doc: gear, access: .edit), "mckay", in: &handover))
        take(.cancel(id), "mckay", in: &handover)
        #expect(handover.lent?.level == 50 && handover.lent?.docs == [gear: GroupDocAccess?.none])
        #expect(!take(.offer(UUID(), to: "sam"), "mckay", in: &handover))
        #expect(!take(.returned(id), "dana", in: &handover))
        #expect(take(.returned(id), "mckay", in: &handover))
        #expect(handover.lent == nil)
        #expect(take(.offer(UUID(), to: "sam"), "mckay", in: &handover))
    }

    /// Kept on the owner's phone too, where a doc that didn't name them has to stay apart from one that isn't in it.
    @Test func whatWasLentReadsBackTheSame() throws {
        let lent = GroupHandover.Lent(to: "dana", level: 50, role: UUID(), docs: [gear: GroupDocAccess?.none, group: .comment])
        let data = try JSONEncoder().encode([group: [id: lent]])
        #expect(try JSONDecoder().decode([String: [UUID: GroupHandover.Lent]].self, from: data) == [group: [id: lent]])
    }

    @Test func whatDeletingTookIsKeptUntilItsPutBack() {
        var handover = GroupHandover(owner: "mckay", room: group)
        let lock = UUID()
        #expect(!take(.locked(lock, from: 75), "dana", in: &handover))
        #expect(take(.locked(lock, from: 90), "mckay", in: &handover, after: 0))
        // The first one stands, through any number of offers.
        #expect(!take(.locked(UUID(), from: 100), "mckay", in: &handover, after: 0))
        take(.offer(id, to: "dana"), "mckay", in: &handover, after: 0)
        take(.decline(id), "dana", in: &handover)
        #expect(handover.lockedFrom == 90 && handover.isOver(at: asked + 60))
        #expect(!take(.unlocked(lock), "dana", in: &handover))
        #expect(!take(.unlocked(id), "mckay", in: &handover))
        #expect(take(.unlocked(lock), "mckay", in: &handover))
        #expect(handover.lockID == nil && handover.lockedFrom == nil)
    }

    @Test func anOfferIsOverOnceNobodyCanAcceptIt() {
        var handover = GroupHandover(owner: "mckay", room: group)
        #expect(handover.isOver(at: asked))
        take(.offer(id, to: "dana"), "mckay", in: &handover, after: 0)
        #expect(!handover.isOver(at: asked + 60))
        #expect(handover.isOver(at: asked + GroupHandover.answerTime))
        take(.accept(id), "dana", in: &handover)
        #expect(!handover.isOver(at: asked + GroupHandover.answerTime))
    }

    /// The app of today skips these posts.
    @Test func groupsReadsNothingFromThem() throws {
        let body = String(decoding: try JSONEncoder().encode(HandoverStep.offer(id, to: "dana")), as: UTF8.self)
        #expect(GroupPost.decode(body) == nil)
    }
}
