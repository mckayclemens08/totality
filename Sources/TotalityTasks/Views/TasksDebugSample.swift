#if DEBUG
import Foundation

extension TasksModel {
    /// Seeds the approved mockup's four sample tasks (`1 of 4`) in memory only.
    public func applyDebugSample() {
        skipsAutomaticLoad = true
        let now = self.now
        let today = self.today
        let list = TaskList(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000301")!,
            name: "Uintas trip",
            kind: .project,
            createdAt: now
        )
        func make(_ n: Int, _ title: String, done: Bool = false) -> TaskItem {
            TaskItem(
                id: UUID(uuidString: String(format: "00000000-0000-0000-0000-0000000003%02d", n))!,
                title: title,
                when: today,
                listID: list.id,
                order: Double(n),
                createdAt: now,
                completedAt: done ? now : nil
            )
        }
        lists = [list]
        tasks = [
            make(1, "Print permit", done: true),
            make(2, "Fuel canister"),
            make(3, "Charge lamp"),
            make(4, "Call Leo"),
        ]
        refreshFailed = false
        phase = .ready
    }
}
#endif

#if DEBUG
import TotalityCore
import TotalityUI

private final class SampleTaskStorage: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var data: [String: Data] = [:]
    func read(_ name: String) throws -> Data? { lock.withLock { data[name] } }
    func write(_ value: Data, as name: String) throws { lock.withLock { data[name] = value } }
    func delete(_ name: String) throws { _ = lock.withLock { data.removeValue(forKey: name) } }
    func names() throws -> [String] { lock.withLock { Array(data.keys) } }
}

@MainActor public struct TasksSample {
    public let model: TasksModel
    public let shared: SharedListsModel

    public static func packingHistory() throws -> SharedRoomHistory {
        let now = DebugSampleAssets.homeDate
        let sample = SharedListsModel.sampleLists(now: now, calendar: .current)
        guard let packing = sample.lists.first, let list = packing.list else { throw TaskVaultError.notFound }
        var events: [SharedRoomEvent] = [.roles(["mckay": 100, "Dana": 50, "Sam": 50])]
        func append(_ body: String, by sender: String) {
            events.append(.post(id: UUID().uuidString, sender: sender, date: now, body: body))
        }
        append(try SharedPost(kind: .list, list: list).encoded(), by: "mckay")
        for row in packing.liveTasks {
            let person = row.assignee == "me" ? "mckay" : row.assignee
            append(try SharedPost(kind: .task, task: row.task, assignment: .init(username: person, at: now)).encoded(), by: "Dana")
        }
        for comment in packing.comments {
            append(try GroupDocCommentPost(targetID: comment.taskID, text: comment.text).encoded(), by: comment.author)
        }
        return SharedRoomHistory(events: events, members: [
            SharedRoomMember(username: "mckay", role: .owner), SharedRoomMember(username: "Sam", role: .editor),
            SharedRoomMember(username: "Dana", role: .editor)
        ], isEncrypted: true)
    }

    public init(page: String?, state: String) {
        let now = DebugSampleAssets.homeDate
        let vault = try? TaskVault(store: SampleTaskStorage(), rootKey: .generate())
        let model = TasksModel(vault: vault, now: { now })
        self.model = model
        model.skipsAutomaticLoad = true
        model.samplePage = page ?? "tasks"
        if state == "loading" || state == "empty" {
            shared = SharedListsModel(rooms: nil)
            if state == "empty" { model.phase = .ready }
            return
        }
        shared = .sampleLists(now: now, calendar: model.calendar)
        model.applyDebugSample()
        model.seedLists(page: page)
        model.refreshFailed = state == "failed"
    }
}

extension TasksModel {
    fileprivate func seedLists(page: String?) {
        let outdoors = TaskList(name: "Outdoors", kind: .area, createdAt: now)
        let house = TaskList(name: "House", kind: .area, order: 1, createdAt: now)
        let tomorrow = today.adding(days: 1, in: calendar)
        let before = TaskList.Heading(title: "Before we go")
        let cabin = TaskList.Heading(title: "At the cabin")
        lists[0].areaID = outdoors.id
        lists[0].deadline = tomorrow
        lists[0].headings = [before, cabin]
        let trip = lists[0].id
        tasks[0].headingID = before.id
        tasks[1].headingID = before.id
        tasks[0].time = TaskTime(hour: 9)
        tasks[1].time = TaskTime(hour: 9)
        tasks[1].reminders = [TaskReminder(kind: .place(ReminderPlace(name: "REI", latitude: 40.7, longitude: -111.9)))]
        tasks[1].notes = "Isobutane, 230 g. Sam has the spare stove, so one is enough."
        tasks[1].checklist = [.init(title: "Check the old one\u{2019}s weight", isDone: true), .init(title: "Ask Sam about the adapter")]
        tasks[1].source = TaskSource(module: .messages, itemID: "sample", title: "Dana Whitfield", detail: "I have the spare stove")
        tasks[2].listID = nil
        tasks[2].time = TaskTime(hour: 14)
        tasks[2].checklist = [.init(title: "Find charger", isDone: true), .init(title: "Plug in", isDone: true), .init(title: "Unplug")]
        tasks[3].listID = nil
        tasks[3].isEvening = true
        tasks[3].repeatRule = RepeatRule(kind: .weekly, weekdays: [6], start: today)
        lists += [outdoors, house, TaskList(name: "Spring garden", kind: .project, areaID: outdoors.id, order: 1, createdAt: now),
                  TaskList(name: "Basement", kind: .project, areaID: house.id, status: .someday, createdAt: now),
                  TaskList(name: "Winter gear", kind: .project, status: .finished, createdAt: now),
                  TaskList(name: "Overdue at home", kind: .smart, rules: SmartRules(rules: [
                    SmartRule(kind: .tag, tag: "home"), SmartRule(kind: .deadline, days: -1)
                  ]), createdAt: now)]
        for (index, title) in ["Split wood", "Fill the cooler"].enumerated() {
            tasks.append(TaskItem(title: title, place: .anytime, listID: trip, headingID: cabin.id, order: Double(index), createdAt: now))
        }
        for (index, title) in ["Renew passport", "Ask about the roof box", "Wax skis"].enumerated() {
            tasks.append(TaskItem(title: title, order: Double(index), createdAt: now))
        }
        for (index, title) in ["Book campsite", "Order microspikes"].enumerated() {
            let day = today.adding(days: -1 - index * 2, in: calendar)
            tasks.append(TaskItem(title: title, createdAt: day.start(in: calendar), completedAt: day.date(at: .noon, in: calendar)))
        }
        if page == "smart" {
            for (index, title) in ["Change the furnace filter", "Fix the gate", "Return the drill"].enumerated() {
                tasks.append(TaskItem(title: title, deadline: today.adding(days: [-24, -13, -5][index], in: calendar),
                                      tags: ["home"], createdAt: now))
            }
        }
        tasks.append(TaskItem(title: "Pack the car", when: tomorrow, createdAt: now))
        let dawn = tomorrow.date(at: TaskTime(hour: 6, minute: 30)!, in: calendar)
        events = [AgendaItem(id: "hike", title: "Dawn hike", start: dawn, end: dawn.addingTimeInterval(3600), isAllDay: false)]
        for (index, title) in ["Permit approved", "Dana: cabin deposit"].enumerated() {
            var task = TaskItem(title: title, place: .anytime, createdAt: now)
            task.reminders = [TaskReminder(kind: .at(tomorrow.adding(days: index * 2, in: calendar), TaskTime(hour: 8 - index)!))]
            tasks.append(task)
        }
        let ref = ContentRef(module: .ai, kind: .aiMemory, id: UUID(), keyRef: .plain,
                             preview: .init(title: "Look over the Trail Crew chat"))
        sampleReviews = [TaskReview(ref: ref, date: tomorrow.adding(days: 1, in: calendar).date(at: TaskTime(hour: 18)!, in: calendar))]
    }
}
#endif
