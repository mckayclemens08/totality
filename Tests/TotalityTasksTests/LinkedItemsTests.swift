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
        let model = TasksModel(vault: TaskVault(store: MemoryBlobs(), rootKey: try .generate()), calendar: denver, now: { agreed })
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
