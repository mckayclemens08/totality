import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Group boards and totals (GAP-39): what a hiking record is in a group's room, and which ones count.
@MainActor
struct HikingRecordTests {
    private let record = HikingRecord(onBoard: true, season: "2026-Q4", miles: 12.5, feet: 3_000)

    private func body(_ record: HikingRecord) throws -> String { try HikingRecordPost(hikingRecord: record).encoded() }

    private func history(_ posts: [(String, String)], members: [(String, Int, Bool)]) -> SharedRoomHistory {
        let levels = Dictionary(members.map { ($0.0, $0.1) }, uniquingKeysWith: max)
        let events: [SharedRoomEvent] = [.roles(levels)] + posts.enumerated().map {
            .post(id: "\($0.offset)", sender: $0.element.0, date: Date(), body: $0.element.1)
        }
        return SharedRoomHistory(events: events,
                                 members: members.map { SharedRoomMember(username: $0.0, level: $0.1, isInvited: $0.2) },
                                 isEncrypted: true)
    }

    @Test func eachMembersLatestCountsAndOnlyTheirs() throws {
        var newer = record
        newer.miles = 20
        let read = HikingRecordPost.reading(history(
            [("dana", try body(record)), ("sam", try body(record)), ("dana", try body(newer)), ("sam", try body(.empty)),
             ("gone", try body(record)), ("guest", try body(record)), ("asked", try body(record))],
            members: [("dana", 50, false), ("sam", 50, false), ("guest", 10, false), ("asked", 50, true)]))
        #expect(read == ["dana": newer, "sam": .empty], "left, guests and invited people don't count")
    }

    @Test func aForgedSenderOrASillyFigureChangesNothing() throws {
        // Whoever a body names, it counts for the one who sent it.
        let forged = #"{"v":1,"kind":"availability","sender":"dana","hikingRecord":{"onBoard":true,"season":"2026-Q4","miles":900,"feet":1}}"#
        let silly = ["-1", "1e9", "5001"].map { #"{"v":1,"kind":"availability","hikingRecord":{"onBoard":true,"season":"2026-Q4","miles":\#($0),"feet":1}}"# }
        let read = HikingRecordPost.reading(history(
            [("dana", try body(record)), ("sam", forged)] + silly.map { ("dana", $0) },
            members: [("dana", 50, false), ("sam", 50, false)]))
        #expect(read["dana"] == record)
        #expect(read["sam"]?.miles == 900)
        #expect(throws: (any Error).self) { try HikingRecordPost(hikingRecord: HikingRecord(onBoard: true, season: "2026-Q4", miles: .infinity, feet: 0)).encoded() }
    }

    @Test func appsAlreadyInUseKeepQuietAboutIt() throws {
        for sent in [try body(record), try body(.empty)] {
            #expect(SharedRoomMarker.isBackground(type: SharedRoomMarker.group.messageType, body: sent))
            #expect(GroupPost.decode(sent) == nil)
            #expect(AgentPost.decode(sent) == nil)
        }
        #expect(SharedRoomMarker.hasNoMessages(name: SharedRoomMarker.group.name, topic: nil))
    }

    @Test func aMemberPostsInTheGroupsOwnRoomAndLeavingTakesItBack() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Trail Crew", template: .club, showStatus: false))
        rooms.rooms[room]?.joined.insert("dana")
        rooms.rooms[room]?.invited.remove("dana")
        rooms.rooms[room]?.levels["dana"] = 50
        rooms.rooms[room]?.timeline.append(.roles(["mckay": 100, "dana": 50]))
        rooms.me = "dana"
        let dana = GroupsModel(rooms: rooms)
        await dana.load()
        let before = try #require(await dana.hikingGroups()?.first)
        #expect(before.records.isEmpty && before.me == "dana" && before.people.contains("dana"))
        try await dana.postHikingRecord(record, to: room)
        #expect(await dana.hikingGroups()?.first?.records["dana"] == record)
        #expect(rooms.rooms.filter { $0.key != room }.allSatisfy { other in
            !other.value.timeline.contains { if case .post(_, "dana", _, _) = $0 { true } else { false } }
        })
        let group = try #require(dana.group(room))
        #expect(await dana.leave(group))
        let last = rooms.rooms[room]?.timeline.compactMap { event -> HikingRecord? in
            if case .post(_, "dana", _, let sent) = event { HikingRecordPost.decode(sent) } else { nil }
        }.last
        #expect(last == .empty)
    }
}
