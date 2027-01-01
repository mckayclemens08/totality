import Foundation
import Testing
@testable import TotalityGroups

@MainActor
@Suite(ScratchFolder())
struct HomeTests {
    #if DEBUG
    @Test func homeDismissMenuLeavesInvitationAvailableInGroups() throws {
        let model = GroupsModel(rooms: FakeRooms())
        model.applyDebugSample()
        let invite = try #require(model.invites.first)
        var hidden = Set<String>()
        let cards = GroupInviteCards(model: model) { hidden.insert($0) }
        let dismiss = try #require(cards.invitationCard(for: invite).onDismiss)
        dismiss()
        #expect(hidden == [invite.room])
        #expect(!GroupInviteCards.shows(model, dismissed: hidden))
        #expect(model.invites == [invite])
        #expect(model.confirmedInvites.contains(invite))
    }

    @Test func homeSamplePillAndInvitation() throws {
        let model = GroupsModel(rooms: FakeRooms())
        model.applyDebugSample()
        let crew = try #require(model.visibleGroups.first)
        #expect(crew.name == "Trail Crew")
        #expect(model.unreadCount(crew) == 2)
        let invite = try #require(GroupInviteCards.visibleInvites(model).first)
        let card = GroupInviteCards(model: model).invitationCard(for: invite)
        #expect(card.title == "Wasatch Book Club")
        #expect(card.detail == "Priya invited you")
        #expect(!GroupInviteCards.shows(model, dismissed: [invite.room]))
        #expect(GroupInviteCards.shows(model))
    }
    #endif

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
        let root = ScratchFolder.root.appending(path: suite)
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

    @Test("Joining an invite opens the pending group immediately before accept completes (HOME-12)")
    func joinOpensPendingGroupBeforeAcceptReturns() async throws {
        let rooms = FakeRooms()
        let ownerModel = GroupsModel(rooms: rooms)
        let room = try #require(await ownerModel.create(name: "Trail Crew", template: .club, showStatus: false))
        #expect(try await ownerModel.invite("ana", as: .member, to: #require(ownerModel.group(room))))

        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        await model.load()
        let invite = try #require(model.invites.first { $0.room == room })

        var sawPendingOpenDuringAccept = false
        rooms.onAccept = { accepted in
            if accepted == room, model.groupToOpen == room, model.group(room) == nil {
                sawPendingOpenDuringAccept = true
            }
        }
        await model.join(invite, openImmediately: true)
        #expect(sawPendingOpenDuringAccept)
        #expect(model.group(room) != nil)
    }

    @Test("GroupInviteCards advances one actionable invitation at a time after dismissal (HOME-12 / HOME-13)")
    func inviteCardsAdvanceOneAtATimeAfterDismissal() async throws {
        let rooms = FakeRooms()
        let ownerModel = GroupsModel(rooms: rooms)
        let first = try #require(await ownerModel.create(name: "First Crew", template: .club, showStatus: false))
        let second = try #require(await ownerModel.create(name: "Second Crew", template: .club, showStatus: false))
        #expect(try await ownerModel.invite("ana", as: .member, to: #require(ownerModel.group(first))))
        #expect(try await ownerModel.invite("ana", as: .member, to: #require(ownerModel.group(second))))

        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        await model.load()

        let initial = GroupInviteCards.visibleInvites(model, dismissed: [])
        #expect(initial.count == 2)
        let shownFirst = try #require(initial.first)

        let afterDismiss = GroupInviteCards.visibleInvites(model, dismissed: [shownFirst.room])
        #expect(afterDismiss.count == 1)
        #expect(afterDismiss.first?.room != shownFirst.room)

        let afterBoth = GroupInviteCards.visibleInvites(model, dismissed: Set(initial.map(\.room)))
        #expect(afterBoth.isEmpty)
        #expect(!GroupInviteCards.shows(model, dismissed: Set(initial.map(\.room))))
    }
}
