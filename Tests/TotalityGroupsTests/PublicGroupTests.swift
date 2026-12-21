import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

@MainActor
@Suite("Public group exposure (A2)")
struct PublicGroupTests {
    @Test func publicSummaryExposesOnlyAllowedFieldsAndAdminCanToggle() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Wasatch Crew", template: .workplace, showStatus: false))
        let created = try #require(owner.group(room))
        #expect(created.isPublic == false)
        #expect(created.publicSummary == nil)

        #expect(await owner.update(created, name: "Wasatch Crew", showStatus: false, isPublic: true, summary: "Weekend alpine trips"))
        let pub = try #require(owner.group(room))
        #expect(pub.isPublic == true)
        let card = try #require(pub.publicSummary)
        #expect(card.name == "Wasatch Crew")
        #expect(card.description == "Weekend alpine trips")
        #expect(card.memberCount == 1)

        // Snapshot preserves isPublic and description.
        let snap = GroupPost.snapshot(of: pub)
        #expect(snap.isPublic == true)
        #expect(snap.summary == "Weekend alpine trips")

        // Pending invite does not inflate public memberCount.
        rooms.rooms[room]?.invited.insert("pending")
        rooms.rooms[room]?.levels["pending"] = GroupRole.member.rawValue
        await owner.load()
        #expect(owner.group(room)?.publicSummary?.memberCount == 1)

        // Regular members cannot toggle Public.
        rooms.rooms[room]?.joined.insert("priya")
        rooms.rooms[room]?.levels["priya"] = GroupRole.member.rawValue
        rooms.me = "priya"
        let member = GroupsModel(rooms: rooms)
        await member.load()
        let memberGroup = try #require(member.group(room))
        #expect(await member.update(memberGroup, name: "Wasatch Crew", showStatus: false, isPublic: false) == false)
    }
}
