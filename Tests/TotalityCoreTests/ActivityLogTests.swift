import Foundation
import Testing
@testable import TotalityCore

@MainActor
@Suite struct ActivityLogTests {
    private let like = NotificationKind(module: .social, key: "like", name: "Likes", detail: "")
    private let chat = NotificationKind(module: .messages, key: "message", name: "Messages", detail: "")

    private func note(_ id: String, kind: NotificationKind? = nil, owner: String? = "a", date: Date = Date()) -> AppNotification {
        let kind = kind ?? like
        return AppNotification(
            id: id, kind: kind, title: "@jonah_r liked your post", body: "First frost", thread: "p1",
            target: NotificationTarget(module: kind.module, kind: "post", item: "p1", owner: owner), date: date
        )
    }

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("activity-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func recordsOnceAndCountsUnread() {
        let log = ActivityLog(directory: folder())
        log.activate(owner: "a")
        log.record([note("1"), note("2")], owner: "a")
        log.record([note("1")], owner: "a")
        #expect(log.entries.count == 2)
        #expect(log.unreadCount() == 2)
        log.markRead("1")
        #expect(log.unreadCount() == 1)
        log.markAllRead(module: .social)
        #expect(log.unreadCount() == 0)
    }

    @Test func encryptedWordsFollowShowMessageText() {
        let log = ActivityLog(directory: folder())
        log.activate(owner: "a")
        log.record([note("1"), AppNotification(
            id: "2", kind: like, title: "@jonah_r commented on your post", body: "See you there", isPrivate: true, thread: "p1",
            target: NotificationTarget(module: .social, kind: "post", item: "p1", owner: "a"), date: Date()
        )], owner: "a")
        let entries = Dictionary(uniqueKeysWithValues: log.entries.map { ($0.id, $0) })
        #expect(entries["1"]?.shownBody(showsPrivateText: false) == "First frost")
        #expect(entries["2"]?.shownBody(showsPrivateText: false) == "" && entries["2"]?.shownBody(showsPrivateText: true) == "See you there")
        // One kept before the list knew which were encrypted.
        let old = ActivityLog.Entry(id: "3", module: .social, kind: "closeFriendsPost", title: "", body: "Party Friday",
                                    target: NotificationTarget(module: .social, kind: "post", item: "p2"), date: Date())
        #expect(old.shownBody(showsPrivateText: false) == "")
        let comment = ActivityLog.Entry(id: "4", module: .social, kind: "comment", title: "", body: "See you there",
                                        target: NotificationTarget(module: .social, kind: "post", item: "p3"), date: Date())
        #expect(comment.shownBody(showsPrivateText: false) == "")
    }

    @Test func encryptedWordsAreNotWrittenDownWithMessageTextOff() {
        let log = ActivityLog(directory: folder())
        log.activate(owner: "a")
        log.record([note("1"), AppNotification(
            id: "2", kind: like, title: "@jonah_r commented on your post", body: "See you there", isPrivate: true, thread: "p1",
            target: NotificationTarget(module: .social, kind: "post", item: "p1", owner: "a"), date: Date()
        )], owner: "a", keepsPrivateText: false)
        #expect(Set(log.entries.map(\.body)) == ["First frost", ""])
    }

    @Test func anotherAccountsItemsNeverShow() {
        let log = ActivityLog(directory: folder())
        log.activate(owner: "a")
        log.record([note("1", owner: "b")], owner: "a")
        log.record([note("2")], owner: "b")
        #expect(log.entries.isEmpty)
    }

    @Test func chatsAndMailStayInTheirOwnInboxes() {
        let log = ActivityLog(directory: folder())
        log.activate(owner: "a")
        log.record([note("1", kind: chat), note("2")], owner: "a")
        #expect(log.entries.map(\.id) == ["2"])
    }

    @Test func keptPerAccountOnDisk() {
        let dir = folder()
        let first = ActivityLog(directory: dir)
        first.activate(owner: "a")
        first.record([note("1")], owner: "a")
        first.markRead("1")
        let again = ActivityLog(directory: dir)
        again.activate(owner: "a")
        #expect(again.entries.map(\.id) == ["1"])
        #expect(again.entries.first?.read == true)
        let other = ActivityLog(directory: dir)
        other.activate(owner: "b")
        #expect(other.entries.isEmpty)
    }

    @Test func oldItemsAreDropped() {
        let log = ActivityLog(directory: folder())
        log.activate(owner: "a")
        log.record([note("old", date: Date().addingTimeInterval(-40 * 86_400)), note("new")], owner: "a")
        #expect(log.entries.map(\.id) == ["new"])
    }
}
