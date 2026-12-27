import Foundation
import Testing
import TotalityCore
import UserNotifications
@testable import TotalityTasks

/// Step 3: reminders, nagging within iOS's limit, and snooze.
@Suite struct ReminderTests {
    private let wed = day(2026, 11, 18)

    private func task(_ title: String = "Submit the Hegel paper", reminders: [TaskReminder.Kind], nagging: Nagging? = nil) -> TaskItem {
        var task = TaskItem(title: title, deadline: wed, createdAt: agreed)
        task.deadlineTime = TaskTime(hour: 23, minute: 59)
        task.reminders = reminders.map { TaskReminder(kind: $0) }
        task.nagging = nagging
        return task
    }

    @Test("Time and deadline reminders ring when they should")
    func fireDates() {
        let t = task(reminders: [])
        #expect(TaskReminder(kind: .at(wed, TaskTime(hour: 20)!)).fireDate(for: t, in: denver) == moment(2026, 11, 18, 20))
        #expect(TaskReminder(kind: .beforeDeadline(.hour)).fireDate(for: t, in: denver) == moment(2026, 11, 18, 22, 59))
        #expect(TaskReminder(kind: .beforeDeadline(.day)).fireDate(for: t, in: denver) == moment(2026, 11, 17, 23, 59))
        #expect(TaskReminder(kind: .beforeDeadline(.morningOf)).fireDate(for: t, in: denver) == moment(2026, 11, 18, 9))
        var noTime = t
        noTime.deadlineTime = nil
        #expect(TaskReminder(kind: .beforeDeadline(.hour)).fireDate(for: noTime, in: denver) == nil)
    }

    @Test("Nagging gives up at midnight, 16 at most, the first included")
    func naggingRun() {
        let run = Nagging(everyMinutes: 15).run(from: moment(2026, 11, 18, 20), in: denver)
        #expect(run.count == 16)
        #expect(run.first == moment(2026, 11, 18, 20))
        #expect(run.last == moment(2026, 11, 18, 23, 45))
        let five = Nagging(everyMinutes: 5).run(from: moment(2026, 11, 18, 20), in: denver)
        #expect(five.count == Nagging.maxPerRun)
        let hour = Nagging(everyMinutes: 30, giveUp: .afterHours(1)).run(from: moment(2026, 11, 18, 20), in: denver)
        #expect(hour == [moment(2026, 11, 18, 20), moment(2026, 11, 18, 20, 30)])
    }

    @Test("Nagging picks up where it is after the app opens late, and never passes the budget")
    func planWithinLimit() {
        let nagged = task(reminders: [.at(wed, TaskTime(hour: 20)!)], nagging: Nagging(everyMinutes: 5))
        // Opened at 9:02pm: the 8pm run is 16, every 5 minutes to 9:15; those before 9:02 are gone.
        let plan = TaskReminderPlanner.plan([nagged], now: moment(2026, 11, 18, 21, 2), calendar: denver)
        #expect(plan.first?.fireDate == moment(2026, 11, 18, 21, 5))
        #expect(plan.count == 3)
        // Many nagging tasks: the soonest fill the budget and no more.
        let many = (0..<10).map { i in
            task("Task \(i)", reminders: [.at(wed, TaskTime(hour: 18, minute: i)!)], nagging: Nagging(everyMinutes: 10))
        }
        let full = TaskReminderPlanner.plan(many, now: moment(2026, 11, 18, 12), calendar: denver)
        #expect(full.count == TaskReminderPlanner.budget)
        #expect(full == full.sorted { $0.fireDate < $1.fireDate })
        #expect(TaskReminderPlanner.plan(many, now: moment(2026, 11, 18, 12), calendar: denver, budget: 5).count == 5)
        #expect(Set(full.map(\.id)).count == full.count)
    }

    @Test("Finished tasks and past reminders ring no more")
    func finishedAndPast() {
        var done = task(reminders: [.at(wed, TaskTime(hour: 20)!)], nagging: Nagging())
        done.completedAt = moment(2026, 11, 18, 19)
        #expect(TaskReminderPlanner.plan([done], now: moment(2026, 11, 18, 12), calendar: denver).isEmpty)
        let past = task(reminders: [.at(day(2026, 11, 17), TaskTime(hour: 20)!)])
        #expect(TaskReminderPlanner.plan([past], now: moment(2026, 11, 18, 12), calendar: denver).isEmpty)
    }

    @Test("Snoozing pauses nagging until it ends, then nagging picks up")
    func snooze() {
        var nagged = task(reminders: [.at(wed, TaskTime(hour: 20)!)], nagging: Nagging(everyMinutes: 15))
        nagged.snoozedUntil = moment(2026, 11, 18, 20, 40)
        let plan = TaskReminderPlanner.plan([nagged], now: moment(2026, 11, 18, 20, 25), calendar: denver)
        #expect(plan.first?.fireDate == moment(2026, 11, 18, 20, 40))
        #expect(!plan.contains { $0.fireDate < moment(2026, 11, 18, 20, 40) })
        #expect(plan.dropFirst().first?.fireDate == moment(2026, 11, 18, 20, 55))
        // Without nagging, a snooze is one reminder.
        var plain = task(reminders: [.at(wed, TaskTime(hour: 20)!)])
        plain.snoozedUntil = moment(2026, 11, 18, 20, 15)
        #expect(TaskReminderPlanner.plan([plain], now: moment(2026, 11, 18, 20, 1), calendar: denver).map(\.fireDate) == [moment(2026, 11, 18, 20, 15)])
    }

    @Test("Snooze lengths are fixed: 15 minutes, or tomorrow at 9")
    func snoozeLengths() {
        let now = moment(2026, 11, 18, 20, 15)
        #expect(ReminderAction.Snooze.fifteenMinutes.until(from: now, in: denver) == moment(2026, 11, 18, 20, 30))
        #expect(ReminderAction.Snooze.tomorrowMorning.until(from: now, in: denver) == moment(2026, 11, 19, 9))
    }

    @Test("A notification carries the real title and the due line, and no notes or place")
    func words() throws {
        var t = task(reminders: [.at(wed, TaskTime(hour: 20)!)], nagging: Nagging())
        t.notes = "Private draft notes"
        let listID = UUID()
        t.listID = listID
        let plan = TaskReminderPlanner.plan([t], listNames: [listID: "PHIL 425"], now: moment(2026, 11, 18, 12), calendar: denver)
        let first = try #require(plan.first)
        #expect(first.title == "Submit the Hegel paper")
        #expect(first.body.contains("PHIL 425"))
        #expect(first.body.contains("Reminding you every 15 min."))
        #expect(!first.body.contains("Private"))
        #expect(TaskReminderPlanner.taskID(in: first.id) == t.id)
    }

    @Test func savedBoundariesUseFeetAndKeepDirectionSeparate() {
        var place = ReminderPlace(name: "Ranger cottage", latitude: 39.998, longitude: -105.28)
        #expect(abs(place.radiusFeet - 500) < 0.001)
        place.radiusFeet = 50
        #expect(abs(place.radius - 30.48) < 0.001)
        place.radiusFeet = 1_100
        #expect(abs(place.radius - 304.8) < 0.001)
        var leaving = place
        leaving.onArrival = false
        let tasks = [task("Pack lunch", reminders: [.place(leaving), .place(place)])]
        #expect(ReminderPlace.saved(in: tasks) == [place])
    }

    @Test("Places to watch stay within iOS's 20")
    func placeLimit() {
        let place = ReminderPlace(name: "Marriott Library", latitude: 40.7623, longitude: -111.8465)
        let tasks = (0..<25).map { task("Return book \($0)", reminders: [.place(place)]) }
        let watched = TaskReminderPlanner.places(tasks, calendar: denver)
        #expect(watched.count == TaskReminderPlanner.placeLimit)
        #expect(watched.first?.body == "Arriving at Marriott Library")
    }

    @MainActor
    @Test("Complete and Snooze from a notification apply once Tasks opens")
    func queuedActions() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = ReminderActionQueue(file: file)
        let vault = TaskVault(store: MemoryBlobs(), rootKey: try .generate())
        let snoozed = task("Email Dr. Lee", reminders: [.at(wed, TaskTime(hour: 20)!)])
        let finished = task(reminders: [.at(wed, TaskTime(hour: 20)!)])
        try await vault.save(snoozed)
        try await vault.save(finished)
        let tappedAt = moment(2026, 11, 18, 20)
        let snooze = try #require(ReminderAction(taskID: snoozed.id, response: ReminderAction.Snooze.fifteenMinutes.rawValue, at: tappedAt, calendar: denver))
        let complete = try #require(ReminderAction(taskID: finished.id, response: ReminderAction.completeID, at: moment(2026, 11, 18, 20, 1), calendar: denver))
        try writer.add(snooze, owner: "account-a")
        try writer.add(complete, owner: "account-a")
        try writer.add(complete, owner: "account-b")
        let queue = ReminderActionQueue(file: file)
        let model = TasksModel(vault: vault, calendar: denver, now: { moment(2026, 11, 18, 20, 5) })
        model.actionQueue = (queue, "account-a")
        await model.applyQueuedActions()
        #expect(try queue.pending(for: "account-a") == [snooze, complete])
        await model.load()
        #expect(model.tasks.first { $0.id == snoozed.id }?.snoozedUntil == moment(2026, 11, 18, 20, 15))
        #expect(model.tasks.first { $0.id == finished.id }?.completedAt == moment(2026, 11, 18, 20, 1))
        #expect(try queue.pending(for: "account-a").isEmpty)
        #expect(try queue.pending(for: "account-b") == [complete])
    }

    @MainActor
    @Test func queuedActionStaysOnDiskWhenTheTaskSaveFails() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let queue = ReminderActionQueue(file: file)
        let vault = TaskVault(store: MemoryBlobs(), rootKey: try .generate())
        let original = task(reminders: [])
        try await vault.save(original)
        let model = TasksModel(vault: vault)
        await model.load()
        await vault.close()
        model.actionQueue = (queue, "account-a")
        let action = ReminderAction(taskID: original.id, kind: .complete, at: agreed)
        try queue.add(action, owner: "account-a")
        await model.applyQueuedActions()
        #expect(try ReminderActionQueue(file: file).pending(for: "account-a") == [action])
        #expect(model.tasks.first?.isCompleted == false)
    }

    @Test("A task saved before step 3 still opens, with no reminders")
    func olderTask() throws {
        let old = #"{"id":"6F1C2C8E-6B39-4C5B-9C0E-2B7B9E2F1A11","title":"Call Gran","createdAt":0}"#
        let task = try JSONDecoder().decode(TaskItem.self, from: Data(old.utf8))
        #expect(task.reminders.isEmpty)
        #expect(task.repeatRule == nil)
    }

    @Test("Reminders and repeats merge as their own parts")
    func merge() {
        let base = task(reminders: [])
        var mine = base
        mine.reminders = [TaskReminder(kind: .beforeDeadline(.morningOf))]
        mine.noteChanges(from: base, at: moment(2026, 11, 18, 10))
        var theirs = base
        theirs.repeatRule = RepeatRule(kind: .daily, start: wed)
        theirs.noteChanges(from: base, at: moment(2026, 11, 18, 11))
        let merged = mine.merged(with: theirs)
        #expect(merged.reminders == mine.reminders)
        #expect(merged.repeatRule == theirs.repeatRule)
        #expect(merged == theirs.merged(with: mine))
    }
}


extension ReminderTests {
    @MainActor
    @Test func bannerOpensExactTaskReadOnlyAndMissingTaskClearsTheRequest() async throws {
        let original = task("Call the dentist", reminders: [])
        let vault = TaskVault(store: MemoryBlobs(), rootKey: try .generate())
        try await vault.save(original)
        let model = TasksModel(vault: vault)
        let request = SystemTaskReminders.request(id: "test", taskID: original.id, title: original.title, body: "", at: nil, owner: "account-a")
        let target = try #require(NotificationTarget(userInfo: request.content.userInfo))
        #expect(target.owner == "account-a" && target.item == original.id.uuidString)
        let legacy = SystemTaskReminders.target(from: ["task": original.id.uuidString])
        #expect(legacy?.item == target.item && legacy?.owner == nil)
        #expect(ReminderAction(taskID: original.id, response: UNNotificationDefaultActionIdentifier, at: agreed, calendar: denver) == nil)
        model.requestedTask = original.id
        #expect(model.takeRequestedTask() == nil && model.requestedTask == original.id)
        await model.load()
        #expect(model.takeRequestedTask() == original)
        #expect(model.tasks.first?.isCompleted == false)
        let missingID = UUID()
        model.requestedTask = missingID
        // Under the approved no-timeout waiting design (HOME-18, alerts-check cause 3), a cache miss
        // retains the request as "Still arriving" until it arrives or the person explicitly closes it.
        #expect(model.takeRequestedTask() == nil && model.requestedTask == missingID && model.requestedTaskStillArriving == missingID && model.notice == nil)
        model.dismissRequestedTask()
        #expect(model.requestedTask == nil && model.requestedTaskStillArriving == nil)
    }
}

private final class PendingAlerts: NotificationCenterBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [String: UNNotificationRequest] = [:]
    var onRead: (@MainActor @Sendable () -> Void)?
    var onAdd: (@MainActor @Sendable () -> Void)?
    var ids: [String] { lock.withLock { held.keys.sorted() } }
    func content(_ id: String) -> UNNotificationContent? { lock.withLock { held[id]?.content } }

    func pendingRequests() async -> [PendingNotificationInfo] {
        let all = lock.withLock { Array(held.values) }
        if let hook = lock.withLock({ defer { onRead = nil }; return onRead }) { await MainActor.run { hook() } }
        return all.map {
            PendingNotificationInfo(
                identifier: $0.identifier, owner: NotificationTarget(userInfo: $0.content.userInfo)?.owner,
                session: $0.content.userInfo[DefaultNotificationCenterBackend.sessionUserInfoKey] as? String
            )
        }
    }
    func removePending(identifiers: [String]) { lock.withLock { for id in identifiers { held[id] = nil } } }
    func removeMatching(identifier: String, expectedOwner: String?, expectedSession: String?) async {
        lock.withLock {
            guard held[identifier]?.content.userInfo[DefaultNotificationCenterBackend.sessionUserInfoKey] as? String == expectedSession else { return }
            held[identifier] = nil
        }
    }
    func isAuthorized() async -> Bool { true }
    func add(_ request: UNNotificationRequest) async throws {
        lock.withLock { held[request.identifier] = request }
        if let hook = lock.withLock({ defer { onAdd = nil }; return onAdd }) { await MainActor.run { hook() } }
    }
}

extension ReminderTests {
    @MainActor private func hub() -> NotificationHub {
        let defaults = UserDefaults(suiteName: "tasks.reminders." + UUID().uuidString)!
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), clearDelivered: {})
        hub.activity = ActivityLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("activity-" + UUID().uuidString))
        return hub
    }

    private func planned(_ title: String, at date: Date) -> PlannedTaskNotification {
        let id = UUID()
        return PlannedTaskNotification(id: TaskReminderPlanner.notificationID(id, date), taskID: id, fireDate: date, title: title, body: "")
    }

    @Test("A refresh that outlasts a sign-out sets nothing for the next account")
    @MainActor func remindersBelongToWhoeverIsSignedIn() async {
        let hub = hub()
        let soon = Date().addingTimeInterval(600)
        let alerts = PendingAlerts()
        hub.activate(owner: "ben")
        let bens = planned("Ben's", at: soon)
        #expect(await SystemTaskReminders.schedule([bens], owner: "ben", backend: alerts, hub: { hub }))
        #expect(alerts.ids == [bens.id])

        hub.activate(owner: "ana")
        alerts.onRead = { hub.activate(owner: "ben") }
        #expect(await !SystemTaskReminders.schedule([planned("Ana's", at: soon)], owner: "ana", backend: alerts, hub: { hub }))
        #expect(alerts.ids == [bens.id])

        hub.activate(owner: "ana")
        let empty = PendingAlerts()
        empty.onAdd = { hub.resetAccount() }
        #expect(await !SystemTaskReminders.schedule([planned("Ana's", at: soon), planned("Another", at: soon)], owner: "ana", backend: empty, hub: { hub }))
        #expect(empty.ids.isEmpty)

        // Signing out clears whatever is left.
        #expect(await SystemTaskReminders.schedule([], owner: nil, backend: alerts, hub: { hub }))
        #expect(alerts.ids.isEmpty)
    }

    @Test("Quiet hours silence a task's reminder, as they do an event's")
    @MainActor func quietHoursApply() async throws {
        let hub = hub()
        hub.activate(owner: "ana")
        let soon = Date().addingTimeInterval(600)
        let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: soon)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let alerts = PendingAlerts()
        let item = planned("Call the dentist", at: soon)
        _ = await SystemTaskReminders.schedule([item], owner: "ana", backend: alerts, hub: { hub })
        #expect(try #require(alerts.content(item.id)).sound != nil)
        hub.preferences.quietHoursOn = true
        hub.preferences.quietStart = minute
        hub.preferences.quietEnd = (minute + 5) % (24 * 60)
        _ = await SystemTaskReminders.schedule([item], owner: "ana", backend: alerts, hub: { hub })
        let quiet = try #require(alerts.content(item.id))
        #expect(quiet.sound == nil && quiet.interruptionLevel == .passive)
        hub.preferences.set(.tasks, on: false)
        _ = await SystemTaskReminders.schedule([item], owner: "ana", backend: alerts, hub: { hub })
        #expect(alerts.ids.isEmpty)
    }
}
