import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

private final class Phone: TaskReminderScheduling, @unchecked Sendable {
    var notifications: [PlannedTaskNotification] = []
    var places: [PlannedPlace] = []
    func replace(with notifications: [PlannedTaskNotification], places: [PlannedPlace]) async {
        self.notifications = notifications
        self.places = places
    }
    func access() async -> ReminderAccess { ReminderAccess() }
    func requestNotifications() async -> Bool { true }
    func requestAlwaysLocation() async {}
}

private final class Alarms: AlarmMaker, @unchecked Sendable {
    let module = ModuleID.clock
    let kinds: Set<ContentKind> = []
    var held: [String: [UUID]] = [:]
    var removed: [UUID] = []
    func makeAlarm(_ draft: AlarmDraft) async throws -> AlarmMade {
        AlarmMade(id: UUID(), label: draft.label, fireDate: draft.fireDate, isRealAlarm: true)
    }
    func alarms(madeFrom module: ModuleID, itemID: String) async -> [UUID] { held[itemID] ?? [] }
    func removeAlarm(_ id: UUID) async { removed.append(id) }
}

@MainActor
@Suite("Stage 7: reminder room, undo, alarms and shared edits")
struct Stage7TaskBehaviorTests {
    private func model() async throws -> TasksModel {
        let vault = TaskVault(store: MemoryBlobs(), rootKey: try .generate())
        let model = TasksModel(vault: vault)
        model.deleteUndoTime = .seconds(60)
        await model.load()
        return model
    }

    private func place(_ name: String, _ latitude: Double) -> ReminderPlace {
        ReminderPlace(name: name, latitude: latitude, longitude: 0, radius: 100, onArrival: true)
    }

    @Test("Places past the 20 are counted as waiting, never dropped, and a freed one is refilled")
    func waiting() async throws {
        let model = try await model()
        let phone = Phone()
        model.reminderCenter = phone
        let added = await model.add((1...30).map { "Errand \($0)" }.joined(separator: "\n"), in: .anytime)
        for (index, task) in added.enumerated() { await model.addReminder(task.id, .place(place("P\(index)", Double(index)))) }
        await model.planReminders()
        #expect(phone.places.count == 30)
        #expect(model.waitingReminders == 10)
        await model.toggle(added[0].id)
        await model.planReminders()
        #expect(phone.places.count == 29)
        #expect(model.waitingReminders == 9)
    }

    @Test("Moving near place 30 makes it one of the 20 watched")
    func nearest() {
        let places = (0..<30).map {
            PlannedPlace(id: "\($0)", taskID: UUID(), place: place("P\($0)", Double($0)), title: "", body: "")
        }
        #expect(!TaskReminderPlanner.nearest(places, latitude: 0, longitude: 0).contains { $0.id == "29" })
        let moved = TaskReminderPlanner.nearest(places, latitude: 29, longitude: 0)
        #expect(moved.count == 20 && moved.first?.id == "29")
        #expect(TaskReminderPlanner.nearest(places, latitude: nil, longitude: nil).map(\.id) == (0..<20).map(String.init))
    }

    @Test("Undoing a tick puts the snooze back")
    func undoSnooze() async throws {
        let model = try await model()
        let task = try #require(await model.add("Call the registrar", in: .anytime).first)
        await model.snooze(task.id, .fifteenMinutes)
        let until = try #require(model.tasks.first?.snoozedUntil)
        await model.toggle(task.id)
        await model.undoCompletion()
        #expect(model.tasks.first?.snoozedUntil == until)
        #expect(model.tasks.first?.isCompleted == false)
    }

    @Test("Deleting a task with an alarm asks; the alarm goes only when the delete is for good")
    func alarmQuestion() async throws {
        let model = try await model()
        let alarms = Alarms()
        model.alarmMaker = alarms
        let task = try #require(await model.add("Catch the train", in: .anytime).first)
        let alarm = UUID()
        alarms.held[task.id.uuidString] = [alarm]
        await model.delete(tasks: [task.id])
        #expect(model.alarmQuestion?.alarms == [alarm])
        #expect(model.tasks.count == 1)
        await model.answerAlarmQuestion(keepAlarms: false)
        model.undoDelete()
        #expect(model.tasks.map(\.id) == [task.id])
        #expect(alarms.removed.isEmpty)
        await model.delete(tasks: [task.id])
        await model.answerAlarmQuestion(keepAlarms: true)
        await model.finishPendingDelete()
        #expect(alarms.removed.isEmpty && model.tasks.isEmpty)
        let other = try #require(await model.add("Catch the bus", in: .anytime).first)
        alarms.held[other.id.uuidString] = [alarm]
        await model.delete(tasks: [other.id])
        await model.answerAlarmQuestion(keepAlarms: false)
        await model.finishPendingDelete()
        #expect(alarms.removed == [alarm])
    }

    private func shared() throws -> (SharedListState, [UUID]) {
        let list = TaskList(name: "Trip", kind: .project, createdAt: Date(timeIntervalSince1970: 0))
        var state = SharedListState(room: "!r")
        state.apply(.roles(["ana": 100, "ben": 50]))
        state.apply(.post(id: "0", sender: "ana", date: Date(), body: try SharedPost(kind: .list, list: list).encoded()))
        var ids: [UUID] = []
        for name in ["a", "b", "c"] {
            // All on the same order, as copies of old lists can be.
            let task = TaskItem(title: name, place: .anytime, listID: list.id, createdAt: Date(timeIntervalSince1970: Double(ids.count)))
            state.apply(.post(id: name, sender: "ana", date: Date(), body: try SharedPost(kind: .task, task: task).encoded()))
            ids.append(task.id)
        }
        return (state, ids)
    }

    private func receive(_ posts: [SharedPost?], from sender: String, into state: inout SharedListState) throws {
        for post in posts.compactMap({ $0 }) {
            state.apply(.post(id: UUID().uuidString, sender: sender, date: Date(), body: try post.encoded()))
        }
    }

    @Test("Two-user: offline renames, retitles and drags all survive; a removed editor's queued change doesn't")
    func offlineEdits() throws {
        var (state, ids) = try shared()
        let start = state
        let now = Date()
        let mine = [start.renamePost("Spring trip", at: now)] + start.movePosts(ids[2], onto: ids[0], at: now)
        let theirs = [start.changePost(ids[1], at: now.addingTimeInterval(1)) { $0.title = "Book beds" }]
        try receive(mine, from: "ana", into: &state)
        try receive(theirs, from: "ben", into: &state)
        #expect(state.displayName == "Spring trip")
        #expect(state.liveTasks.map(\.task.title) == ["c", "a", "Book beds"])
        try receive(state.movePosts(ids[2], onto: ids[1], at: now.addingTimeInterval(2)), from: "ben", into: &state)
        #expect(state.liveTasks.map(\.task.title) == ["a", "Book beds", "c"])
        state.apply(.roles(["ana": 100]))
        let before = state.liveTasks
        try receive([state.renamePost("Mine now", at: now.addingTimeInterval(3)),
                     state.changePost(ids[0], at: now.addingTimeInterval(3)) { $0.title = "x" }], from: "ben", into: &state)
        #expect(state.displayName == "Spring trip" && state.liveTasks == before)
    }
}
