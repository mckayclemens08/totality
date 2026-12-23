import SwiftUI
import Testing
import TotalityCore
@testable import TotalityGroups

struct GroupAskTests {
    private let guide = AskSourceOption(kind: .doc(room: "!guide"), title: "Brand guide", detail: "Studio North")
    private let copy = AskSourceOption(kind: .doc(room: "!copy"), title: "Copy review", detail: "Studio North")

    @Test func chatIsDefaultAndJustOnceClearsBeforeFollowUp() {
        var selection = AskSelection(picked: [guide])
        let first = selection.take()
        #expect(first == [guide])
        #expect(selection.picked == [guide])
        selection.once = true
        let next = selection.take()
        #expect(next == [guide])
        #expect(selection.picked.isEmpty)
    }

    @Test func changedSourceCannotBackAnAnswerInFlight() {
        let old = AskSource(id: guide.id, title: guide.title, detail: guide.detail, text: "Friday")
        let new = AskSource(id: guide.id, title: guide.title, detail: guide.detail, text: "Monday")
        #expect(throws: UnavailableAskSources(remaining: [])) {
            try UnavailableAskSources.check([guide], opened: [new], matching: [old])
        }
    }

    @MainActor @Test func busyOverflowCoversTheLastAppointment() {
        let model = GroupsModel(rooms: FakeRooms())
        let start = Date()
        let busy = (0...AgentPost.maxSpans).map {
            DateInterval(start: start.addingTimeInterval(Double($0) * 120), duration: 60)
        }
        let post = model.reply(UUID(), busy: busy, within: DateInterval(start: start, duration: 86400))
        #expect(post.busy?.count == AgentPost.maxSpans)
        #expect(post.busy?.last?.end == busy.last?.end)
    }

    @Test func missingSourcesRequireAnExplicitNewChoice() throws {
        let source = AskSource(id: copy.id, title: copy.title, detail: copy.detail, text: "Ready for review")
        try UnavailableAskSources.check([copy], opened: [source])
        #expect(throws: UnavailableAskSources(remaining: [copy])) {
            try UnavailableAskSources.check([guide, copy], opened: [source])
        }
        #expect(throws: UnavailableAskSources(remaining: [])) {
            try UnavailableAskSources.check([guide], opened: [])
        }
    }

    @MainActor @Test func findGroupTimeMatchesMixedCaseMembersAndCloseCalendarClearsState() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        rooms.rooms[room]?.joined.insert("Priya")
        rooms.rooms[room]?.levels["Priya"] = GroupRole.member.rawValue

        await owner.load()
        let group = try #require(owner.group(room))
        await owner.setAskOn(true, in: group)
        owner.showAskReview = { _ in }
        owner.modelSettings = GroupModelSettingsProvider { _ in AnyView(EmptyView()) }

        #expect(owner.findGroupTime(group: "Studio North", people: "@priya", when: "tomorrow afternoon"))
        #expect(owner.askReview?.room == room)

        await owner.closeCalendar()
        #expect(owner.askReview == nil)
        #expect(owner.showAskReview == nil)
        #expect(owner.modelSettings == nil)
    }
}
