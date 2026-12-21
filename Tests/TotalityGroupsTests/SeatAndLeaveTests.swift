import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite("Seat-holding invites (A3) and owner leave (A4)")
struct SeatAndLeaveTests {
    @Test func pendingInvitesHoldSeatsFor7DaysThenExpireAndFreeSeat() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Full Crew", template: .empty, showStatus: false))
        // 1 owner + 198 joined + 1 pending invite = 200 seats held.
        for i in 0..<198 {
            let name = "m\(i)"
            rooms.rooms[room]?.joined.insert(name)
            rooms.rooms[room]?.levels[name] = GroupRole.member.rawValue
        }
        rooms.rooms[room]?.invited.insert("pending1")
        rooms.rooms[room]?.levels["pending1"] = GroupRole.member.rawValue
        owner.recordInviteTimestamp("pending1", in: room, at: Date().addingTimeInterval(-3 * 86_400))
        await owner.load()
        let full = try #require(owner.group(room))
        #expect(owner.seatCount(in: full) == GroupLimits.maxMembers)

        // 201st invite is blocked while pending invite still holds its seat.
        #expect(await owner.invite("overflow", as: .member, to: full) == false)
        #expect(owner.notice?.contains("200") == true)
        #expect(rooms.rooms[room]?.invited.contains("overflow") != true)

        // Once the pending invite is older than 7 days, it expires and frees the seat.
        owner.recordInviteTimestamp("pending1", in: room, at: Date().addingTimeInterval(-(GroupLimits.inviteSeatLifetime + 60)))
        await owner.load()
        let reopened = try #require(owner.group(room))
        #expect(owner.expiredPendingInvites(in: reopened).map(\.username) == ["pending1"])
        #expect(owner.seatCount(in: reopened) == GroupLimits.maxMembers - 1)
        #expect(await owner.invite("overflow", as: .member, to: reopened))
        #expect(rooms.rooms[room]?.invited.contains("overflow") == true)
        #expect(rooms.rooms[room]?.invited.contains("pending1") != true)
    }

    @Test func failedExpiryRevocationKeepsTimestampAndReinviteRenews() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Retry Crew", template: .empty, showStatus: false))
        rooms.rooms[room]?.invited.insert("stale")
        rooms.rooms[room]?.levels["stale"] = GroupRole.member.rawValue
        owner.recordInviteTimestamp("stale", in: room, at: Date().addingTimeInterval(-(GroupLimits.inviteSeatLifetime + 60)))
        rooms.failKick.insert(room)
        await owner.load()
        let group = try #require(owner.group(room))
        #expect(await owner.invite("fresh", as: .member, to: group))
        // Failed kick kept stale pending and preserved its expired timestamp for retry.
        #expect(rooms.rooms[room]?.invited.contains("stale") == true)
        #expect(owner.expiredPendingInvites(in: try #require(owner.group(room))).map(\.username) == ["stale"])

        // Reinviting an expired username clears expiry and renews the 7-day hold.
        rooms.failKick.removeAll()
        await owner.load()
        #expect(await owner.invite("stale", as: .member, to: try #require(owner.group(room))))
        #expect(owner.expiredPendingInvites(in: try #require(owner.group(room))).isEmpty)
        #expect(rooms.rooms[room]?.invited.contains("stale") == true)
    }

    @Test func ownerCannotLeaveAndGroupIsNeverDeleted() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Ridge Club", template: .empty, showStatus: false))
        let group = try #require(owner.group(room))
        #expect(owner.canLeave(group) == false)
        #expect(await owner.leave(group) == false)
        #expect(owner.notice?.contains("Choose a new owner") == true)
        #expect(owner.notice?.contains("never deletes") == true)
        #expect(rooms.rooms[room]?.joined.contains("mckay") == true)

        // A regular member can leave.
        rooms.rooms[room]?.joined.insert("priya")
        rooms.rooms[room]?.levels["priya"] = GroupRole.member.rawValue
        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        await member.load()
        let memberGroup = try #require(member.group(room))
        #expect(member.canLeave(memberGroup) == true)
        #expect(await member.leave(memberGroup))
        #expect(rooms.rooms[room]?.joined.contains("priya") == false)
        #expect(rooms.rooms[room]?.joined.contains("mckay") == true)
    }
}
