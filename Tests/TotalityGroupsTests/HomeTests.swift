import Foundation
import Testing
@testable import TotalityGroups

@MainActor
struct HomeTests {
    @Test func activityUsesVerifiedChannelsAndKeepsSimultaneousUpdatesTogether() async throws {
        let rooms = FakeRooms()
        let model = GroupsModel(rooms: rooms)
        let studio = try #require(await model.create(name: "Studio North", template: .workplace, showStatus: false))
        let crew = try #require(await model.create(name: "Boulder crew", template: .club, showStatus: false))
        let group = try #require(model.group(studio))
        let channels = model.channels(of: group)
        rooms.counts = [channels[0].room: 4, channels[1].room: 1, "unrelated": 9]
        await model.load()
        #expect(model.openHomeTile() == studio)
        #expect(model.homeRows.first?.count == 5)
        #expect(model.homeRows.first?.activity == "#general · #random")
        rooms.counts[channels[1].room] = 2
        await model.load()
        #expect(model.homeRows.first?.activity == "#random")
        rooms.counts.removeAll()
        await model.load()
        #expect(model.homeRows.first?.activity == "#random")
        #expect(model.homeRows.first?.count == 0)
        model.setHidden(true, room: studio)
        #expect(model.openHomeTile() == crew)
        #expect(!model.homeGlance.lines.joined().contains("Studio North"))
    }

    @Test func orderAndVisibilityAreAccountScoped() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let rooms = FakeRooms()
        let account = UUID()
        func open(_ id: UUID) -> GroupsModel {
            GroupsModel(rooms: rooms, defaults: defaults, accountID: id, cacheRoot: root)
        }
        let model = open(account)
        let a = try #require(await model.create(name: "Boulder crew", template: .club, showStatus: false))
        let b = try #require(await model.create(name: "Family", template: .family, showStatus: false))
        let c = try #require(await model.create(name: "Studio North", template: .workplace, showStatus: false))
        model.setHidden(true, room: b)
        model.movePill(c, by: -1)
        model.movePill(c, by: -1)
        let restored = open(account)
        await restored.load()
        #expect(restored.visibleGroups.map(\.room) == [c, a])
        restored.movePill(c, by: 1)
        #expect(restored.visibleGroups.map(\.room) == [a, c])
        restored.setHidden(true, room: a)
        restored.setHidden(true, room: c)
        #expect(restored.openHomeTile() == nil)
        #expect(restored.showingHidden)
        restored.setHidden(false, room: b)
        #expect(restored.openHomeTile() == b)
        let other = open(UUID())
        await other.load()
        #expect(other.visibleGroups.map(\.room) == [a, b, c])
    }
}
