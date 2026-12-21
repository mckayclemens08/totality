import Foundation
import Testing
@testable import TotalityCore

@Suite("Refresh intervals (B2) and notification policy (B4–B6)")
struct DecisionBatch7Tests {
    @MainActor @Test func refreshIntervalsMatchApprovedSchedule() {
        #expect(AppRefresh.interval(for: .messages) == Duration.seconds(60))
        #expect(AppRefresh.interval(for: .mail) == Duration.seconds(60))
        #expect(AppRefresh.interval(for: .calendar) == Duration.seconds(300))
        #expect(AppRefresh.interval(for: .tasks) == Duration.seconds(300))
        #expect(AppRefresh.interval(for: .social) == Duration.seconds(300))
        #expect(AppRefresh.interval(for: .weather) == Duration.seconds(900))
        #expect(AppRefresh.interval(for: .hiking) == Duration.seconds(900))
        #expect(AppRefresh.interval(for: .reader) == Duration.seconds(900))
    }

    @Test func socialLikesGroupWhileCommentsMentionsMessagesStayInstant() {
        let alerts = NotificationPolicy.groupSocial([
            .init(id: "l1", postID: "p1", kind: .like),
            .init(id: "l2", postID: "p1", kind: .like),
            .init(id: "l3", postID: "p1", kind: .like),
            .init(id: "c1", postID: "p1", kind: .comment),
            .init(id: "m1", postID: "p2", kind: .mention),
            .init(id: "d1", postID: "dm", kind: .message),
        ])
        #expect(alerts.count == 4)
        #expect(alerts.filter(\.isGrouped).first?.title == "3 new likes on your post")
        #expect(alerts.filter { !$0.isGrouped }.count == 3)
    }

    @Test func mentionsBreakThroughMutedChannelButNotMuteEverything() {
        #expect(NotificationPolicy.shouldDeliver(isMutedChannel: false, isMuteEverything: false, isDirectMention: false) == true)
        #expect(NotificationPolicy.shouldDeliver(isMutedChannel: true, isMuteEverything: false, isDirectMention: false) == false)
        #expect(NotificationPolicy.shouldDeliver(isMutedChannel: true, isMuteEverything: false, isDirectMention: true) == true)
        #expect(NotificationPolicy.shouldDeliver(isMutedChannel: true, isMuteEverything: true, isDirectMention: true) == false)
        #expect(NotificationPolicy.shouldDeliver(isMutedChannel: false, isMuteEverything: true, isDirectMention: true) == false)
    }

    @Test func alertPriorityRespectsClockCalendarTasksHealthAskOther() {
        let now = Date()
        let mixed = [
            PlannedReminder(id: "social.1", fireDate: now, title: "S", body: "", openItem: nil),
            PlannedReminder(id: "ai.1", fireDate: now, title: "A", body: "", openItem: nil),
            PlannedReminder(id: "health.1", fireDate: now, title: "H", body: "", openItem: nil),
            PlannedReminder(id: "tasks.1", fireDate: now, title: "T", body: "", openItem: nil),
            PlannedReminder(id: "calendar.1", fireDate: now, title: "C", body: "", openItem: nil),
            PlannedReminder(id: "clock.1", fireDate: now.addingTimeInterval(600), title: "Alarm", body: "", openItem: nil),
        ]
        let ordered = PendingAlertBudget.prioritize(mixed, limit: 64)
        #expect(ordered.map(\.id) == ["clock.1", "calendar.1", "tasks.1", "health.1", "ai.1", "social.1"])
        #expect(PendingAlertBudget.prioritize(mixed, limit: 2).map(\.id) == ["clock.1", "calendar.1"])

        // Lower-priority alerts never crowd out Calendar slots.
        let lowOnly = (0..<64).map { "social.\($0)" }
        #expect(PendingAlertBudget.available(replacing: "calendar.", pending: lowOnly) == 64)
        #expect(PendingAlertBudget.available(replacing: "tasks.", pending: Array(repeating: "calendar.x", count: 10)) == 54)
    }
}
