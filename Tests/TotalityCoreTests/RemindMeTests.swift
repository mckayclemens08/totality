import Foundation
import Testing
@testable import TotalityCore

actor RemindMeRecordedAlerts: RemindMeAlerts {
    var last: [RemindMeItem] = []
    var owners: [String?] = []
    func replace(with items: [RemindMeItem], owner: String?) async {
        last = items
        owners.append(owner)
    }
}

final class RemindMeClock: @unchecked Sendable {
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
}

@MainActor
@Suite(ScratchFolder())
struct RemindMeTests {
    let folder = ScratchFolder.root.appending(path: "remindme-\(UUID().uuidString)")
    let clock = RemindMeClock()
    let alerts = RemindMeRecordedAlerts()

    private func make() -> RemindMe {
        let clock = clock
        return RemindMe(folder: folder, alerts: alerts, now: { clock.now })
    }

    private func item(_ minutes: Double, title: String = "Saturday at Chautauqua") -> RemindMeItem {
        RemindMeItem(target: NotificationTarget(module: .mail, kind: "conversation", item: UUID().uuidString),
                     title: title, source: "Mail · Ana Reyes", fireDate: clock.now.addingTimeInterval(minutes * 60))
    }

    private func settle(_ remind: RemindMe) async {
        await remind.settled()
    }

    @Test func addsKeepsOrderAndBindsToTheAccount() async throws {
        let remind = make()
        #expect(throws: RemindMeError.unavailable) { try remind.add(item(60)) }
        remind.open(owner: "acct-1")
        try remind.add(item(120, title: "Later"))
        try remind.add(item(30, title: "Sooner"))
        #expect(remind.upcoming.map(\.title) == ["Sooner", "Later"])
        #expect(remind.upcoming.allSatisfy { $0.target.owner == "acct-1" })
        #expect(throws: RemindMeError.past) { try remind.add(item(-1)) }
        await settle(remind)
        #expect(await alerts.last.map(\.title) == ["Sooner", "Later"])

        let reopened = make()
        reopened.open(owner: "acct-1")
        #expect(reopened.upcoming.map(\.title) == ["Sooner", "Later"])
        let other = make()
        other.open(owner: "acct-2")
        #expect(other.upcoming.isEmpty)
    }

    @Test func changeTimeRemoveAndPastOnesDrop() async throws {
        let remind = make()
        remind.open(owner: "acct-1")
        let first = item(30)
        try remind.add(first)
        try remind.add(item(90, title: "Bring the map"))
        try remind.reschedule(first.id, to: clock.now.addingTimeInterval(180 * 60))
        #expect(remind.upcoming.map(\.title) == ["Bring the map", "Saturday at Chautauqua"])
        try remind.remove(first.id)
        #expect(remind.upcoming.map(\.title) == ["Bring the map"])
        clock.now = clock.now.addingTimeInterval(100 * 60)
        #expect(remind.upcoming.isEmpty)
        let reopened = make()
        reopened.open(owner: "acct-1")
        #expect(reopened.items.isEmpty)
    }

    @Test func capsTitlesAndCount() throws {
        let remind = make()
        remind.open(owner: "acct-1")
        #expect(item(10, title: String(repeating: "a", count: 500)).title.count == RemindMe.titleLimit)
        for minute in 1...RemindMe.limit { try remind.add(item(Double(minute))) }
        #expect(throws: RemindMeError.full) { try remind.add(item(500)) }
    }

    @Test func signingOutClearsAlertsAndEraseRemovesTheFile() async throws {
        let remind = make()
        remind.open(owner: "acct-1")
        try remind.add(item(30))
        remind.close()
        #expect(remind.items.isEmpty)
        #expect(remind.phase == .closed)
        await settle(remind)
        #expect(await alerts.last.isEmpty)
        remind.erase(owner: "acct-1")
        let reopened = make()
        reopened.open(owner: "acct-1")
        #expect(reopened.items.isEmpty)
        #expect(reopened.phase == .ready)
    }

    @Test func aDamagedFileIsPutAsideAndANewListStarts() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: folder.appending(path: "acct-1.json"))
        let remind = make()
        remind.open(owner: "acct-1")
        #expect(remind.phase == .ready)
        #expect(remind.notice != nil)
        #expect(try Data(contentsOf: folder.appending(path: "acct-1.damaged")) == Data("not json".utf8))
        try remind.add(item(30))
        #expect(remind.upcoming.count == 1)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}
