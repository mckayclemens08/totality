import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

@Suite @MainActor struct LinkedItemsTests {
    private let mailLink = TaskSource(module: .mail, itemID: UUID().uuidString, title: "Saturday at Chautauqua", detail: "Ana Reyes")
    private let mapLink = TaskSource(module: .reader, itemID: UUID().uuidString, title: "Chautauqua trail map")

    @Test("A task with no links stores no links key, and links survive a save and reopen")
    func storage() throws {
        var task = TaskItem(title: "Pack traction cleats", createdAt: agreed)
        let plain = try JSONEncoder().encode(task)
        #expect(!String(decoding: plain, as: UTF8.self).contains("links"))
        task.links = [mailLink, mapLink]
        let reopened = try JSONDecoder().decode(TaskItem.self, from: JSONEncoder().encode(task))
        #expect(reopened.links == [mailLink, mapLink])
        task.links = (0..<30).map { TaskSource(module: .tasks, itemID: "\($0)", title: "t\($0)") }
        #expect(task.links.count == TaskItem.linkLimit)
    }

    @Test("Links merge as their own part: a link added on one device and a title changed on another both survive")
    func merge() {
        let base = TaskItem(title: "Pack", createdAt: agreed)
        var phone = base
        phone.links = [mailLink]
        phone.noteChanges(from: base, at: agreed.addingTimeInterval(60))
        var web = base
        web.title = "Pack traction cleats"
        web.noteChanges(from: base, at: agreed.addingTimeInterval(120))
        for merged in [phone.merged(with: web), web.merged(with: phone)] {
            #expect(merged.links == [mailLink])
            #expect(merged.title == "Pack traction cleats")
        }
    }

    @Test("A calendar link keeps the task out of Ask, even after it's removed")
    func calendarStaysOutOfAsk() async throws {
        let ticks = Ticks()
        let model = TasksModel(vault: TaskVault(store: MemoryBlobs(), rootKey: try .generate()), calendar: denver, now: { ticks.next() })
        await model.load()
        let task = try #require(await model.addTask(title: "Bring the map"))
        #expect(task.isAvailableToAsk)
        await model.addLink(SearchHit(module: .calendar, itemID: "evt-1", title: "Hike"), to: task.id)
        let linked = try #require(model.tasks.first { $0.id == task.id })
        #expect(!linked.isAvailableToAsk)
        await model.removeLink(linked.links[0], from: task.id)
        let after = try #require(model.tasks.first { $0.id == task.id })
        #expect(after.links.isEmpty)
        #expect(!after.isAvailableToAsk)
    }

    @Test("Add link takes only linkable results, never the task itself or a repeat")
    func addAndRemove() async throws {
        let model = TasksModel(vault: TaskVault(store: MemoryBlobs(), rootKey: try .generate()), calendar: denver, now: { agreed })
        await model.load()
        let task = try #require(await model.addTask(title: "Pack traction cleats"))
        let hit = SearchHit(module: .mail, itemID: mailLink.itemID, title: "Saturday at Chautauqua", detail: "Ana Reyes", snippet: "Meet at 8")
        #expect(!model.canLink(SearchHit(module: .tasks, itemID: task.id.uuidString, title: "self"), to: task))
        #expect(!model.canLink(SearchHit(module: .weather, itemID: "x", title: "Boulder"), to: task))
        await model.addLink(hit, to: task.id)
        await model.addLink(hit, to: task.id)
        var saved = try #require(model.tasks.first { $0.id == task.id })
        #expect(saved.links.count == 1)
        #expect(saved.links[0].title == "Saturday at Chautauqua")
        #expect(saved.links[0].quote == nil)
        #expect(!model.canLink(hit, to: saved))
        await model.removeLink(saved.links[0], from: task.id)
        saved = try #require(model.tasks.first { $0.id == task.id })
        #expect(saved.links.isEmpty)
        #expect(saved.isAvailableToAsk)
    }
}

@Suite @MainActor struct LinkedItemsReviewTests {
    private let link = TaskSource(module: .mail, itemID: "thread-1", title: "Biopsy results", detail: "Dr. Lee")

    @Test("Shared posts never carry a task's links")
    func sharedPostsDropLinks() throws {
        var task = TaskItem(title: "Call back", createdAt: agreed)
        task.links = [link]
        let encoded = try SharedPost(kind: .task, task: task).encoded()
        #expect(!encoded.contains("Biopsy"))
        #expect(!encoded.contains("links"))
    }

    @Test("A copy from a device that can't read links doesn't wipe them on a tie")
    func olderDeviceTie() throws {
        let base = TaskItem(title: "Call back", createdAt: agreed)
        var linked = base
        linked.links = [link]
        linked.noteChanges(from: base, at: agreed.addingTimeInterval(60))
        // An older build drops the links but keeps their edit time, then renames the task.
        var older = linked
        older.links = []
        older.title = "Call back today"
        older.edits["title"] = agreed.addingTimeInterval(120)
        for merged in [linked.merged(with: older), older.merged(with: linked)] {
            #expect(merged.links == [link])
            #expect(merged.title == "Call back today")
        }
    }

    @Test("The next copy of a repeating task keeps its links and stays out of Ask after a calendar link")
    func repeatsKeepLinks() throws {
        var task = TaskItem(title: "Weekly review", when: day(2026, 11, 16), createdAt: agreed)
        task.repeatRule = RepeatRule(kind: .daily, start: day(2026, 11, 16))
        task.links = [TaskSource(module: .calendar, itemID: "evt", title: "Review")]
        task.completedAt = moment(2026, 11, 16)
        let next = try #require(TaskRepeats.following(task, completedAt: moment(2026, 11, 16), in: denver))
        #expect(next.links == task.links)
        #expect(!next.isAvailableToAsk)
    }
}

/// A clock that moves a second on each read, as a real one would between edits.
final class Ticks: @unchecked Sendable {
    private var seconds: TimeInterval = 0
    func next() -> Date {
        seconds += 1
        return agreed.addingTimeInterval(seconds)
    }
}

@Suite struct TaskDraftDueTests {
    @Test("A draft's due date and time become the task's deadline")
    func dueBecomesDeadline() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        let due = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 18)))
        let draft = TaskDraft(title: "Water bottles", source: TaskSource(module: .hiking, itemID: "way/1", title: "Saturday"), due: due)
        let task = TaskConnections.task(from: draft, order: 1, now: due, in: calendar)
        #expect(task.deadline == TaskDay(year: 2026, month: 12, day: 18))
        #expect(task.deadlineTime == TaskTime(hour: 18))
        #expect(task.when == nil)
    }
}

@Suite @MainActor struct TasksWidgetTests {
    @Test("A widget list shows open tasks soonest first, with day and time")
    func lists() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        var later = TaskItem(title: "Pick up the map", place: .inbox, order: 1, createdAt: agreed)
        later.deadline = TaskDay(year: 2026, month: 11, day: 21)
        later.deadlineTime = TaskTime(hour: 7)
        var sooner = TaskItem(title: "Pack traction cleats", place: .inbox, order: 2, createdAt: agreed)
        sooner.deadline = TaskDay(year: 2026, month: 11, day: 20)
        sooner.deadlineTime = TaskTime(hour: 18)
        let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 9))!
        func detail(_ task: TaskItem, _ now: Date) -> String {
            TasksModel.widgetDetail(task, in: calendar, now: now).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        #expect(detail(sooner, monday) == "Friday · 6:00 PM")
        #expect(detail(sooner, calendar.date(byAdding: .day, value: 4, to: monday)!) == "Today · 6:00 PM")
        #expect(detail(sooner, calendar.date(byAdding: .day, value: 7, to: monday)!).hasPrefix("Overdue · "))
        #expect(detail(sooner, calendar.date(byAdding: .day, value: -14, to: monday)!) == "Nov 20 · 6:00 PM")
        #expect(TasksModel.widgetDue(sooner, in: calendar)! < TasksModel.widgetDue(later, in: calendar)!)
        let plain = TaskItem(title: "Someday", place: .inbox, order: 3, createdAt: agreed)
        #expect(TasksModel.widgetDetail(plain, in: calendar, now: monday).isEmpty)
    }
}
