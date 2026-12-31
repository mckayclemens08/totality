import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

/// Adding and editing tasks, the rest (07b): through the model.
@Suite @MainActor struct Stage7TaskRestTests {
    private func model(_ store: MemoryBlobs = MemoryBlobs()) async throws -> TasksModel {
        let ticks = Ticks()
        let model = TasksModel(vault: TaskVault(store: store, rootKey: try .generate()), calendar: denver, now: { ticks.next() })
        await model.load()
        return model
    }

    @Test("Words typed into a new task are kept until added, so a sheet closed by accident loses nothing")
    func quickAddDraft() async throws {
        let model = try await model()
        model.quickAddDraft = "Water plants Mondays 8am #home"
        #expect(model.quickAddDraft == "Water plants Mondays 8am #home", "the next sheet starts with it")
        let made = await model.submitQuickAdd(model.quickAddDraft, in: .anytime, list: nil, heading: nil, day: nil, ignoring: [])
        #expect(made.map(\.title) == ["Water plants"])
        #expect(made.first?.tags == ["home"])
        #expect(made.first?.repeatRule != nil)
        #expect(model.quickAddDraft.isEmpty)
    }

    @Test("When and Move to change the task")
    func whenAndMove() async throws {
        let model = try await model()
        let task = try #require(await model.addTask(title: "Pack"))
        await model.schedule([task.id], .day(model.today, evening: true))
        #expect(model.tasks[0].when == model.today)
        #expect(model.tasks[0].isEvening)
        await model.move([task.id], to: .bucket(.someday))
        #expect(model.tasks[0].place == .someday)
        #expect(model.tasks[0].when == nil)
    }

    @Test("A place reminder is sealed before it's stored")
    func placeSealed() async throws {
        let store = MemoryBlobs()
        let model = try await model(store)
        let task = try #require(await model.addTask(title: "Buy fuel"))
        let place = ReminderPlace(name: "Quixotic Outfitters", latitude: 40.123456, longitude: -111.654321)
        await model.replaceReminder(task.id, TaskReminder(kind: .place(place)))
        #expect(model.tasks[0].reminders.count == 1)
        #expect(!store.everything.isEmpty)
        for secret in ["Quixotic", "40.123456", "111.654321"] {
            #expect(store.everything.range(of: Data(secret.utf8)) == nil)
        }
    }

    @Test("Each kind of link opens exactly that item, says when it's gone, and stays removable", arguments: [
        (ModuleID.mail, UUID().uuidString), (.messages, "!room:example.org"), (.photos, UUID().uuidString),
        (.reader, UUID().uuidString), (.web, "https://example.org/page"), (.calendar, "own-event-1"),
    ])
    func links(module: ModuleID, item: String) async throws {
        let model = try await model()
        let task = try #require(await model.addTask(title: "Follow up"))
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        await model.addLink(SearchHit(module: module, itemID: item, title: "The thing", date: date), to: task.id)
        let link = try #require(model.tasks[0].links.first)
        var opened: [TaskSource] = []
        var answer = TaskSourceAvailability.available
        model.onOpenSource = { opened.append($0); return answer }
        await model.openLink(link)
        #expect(opened.map(\.hit.module) == [module])
        #expect(opened.first?.itemID == item)
        #expect(opened.first?.date == date)
        #expect(model.notice == nil)
        if module == .web { #expect(link.webURL?.absoluteString == item) }
        answer = .missing
        await model.openLink(link)
        #expect(model.notice != nil)
        await model.removeLink(link, from: task.id)
        #expect(model.tasks[0].links.isEmpty)
    }

    @Test("Waiting shows on the list and clears when the link is removed")
    func waiting() async throws {
        let model = try await model()
        let task = try #require(await model.addTask(title: "Reply from Ana"))
        await model.change(task.id) {
            $0.source = TaskSource(module: .mail, itemID: UUID().uuidString, title: "Saturday", waiting: .init(since: agreed))
        }
        #expect(model.waitingList.open.map(\.id) == [task.id])
        await model.removeSource(of: task.id)
        #expect(model.waitingList.open.isEmpty)
        #expect(model.tasks[0].source == nil)
    }

    @Test("Moving into a shared list names who'll see it, sends no private parts, and takes it out of yours")
    func moveToShared() async throws {
        let server = FakeServer()
        _ = server.device(for: "priya")
        let shared = SharedListsModel(rooms: server.device(for: "mckay"), now: { agreed })
        await shared.refresh()
        let list = TaskList(name: "Packing", kind: .project, createdAt: agreed)
        let room = try #require(await shared.share(list, tasks: [], with: ["priya": .editor]))
        await shared.refresh()
        let model = try await model()
        model.observeSharedLists(shared)
        let task = try #require(await model.addTask(title: "Bring the stove"))
        await model.addReminder(task.id, .at(model.today, TaskReminder.morning))
        await model.addLink(SearchHit(module: .mail, itemID: UUID().uuidString, title: "Private subject"), to: task.id)
        #expect(model.shareTargets.map(\.room) == [room])
        let question = model.sharedMoveQuestion([task.id], to: room)
        #expect(question.contains("will see it"))
        #expect(question.lowercased().contains("priya"))
        #expect(question.contains("reminders and links will be removed"))

        #expect(await model.moveToShared([task.id], room: room))
        #expect(model.tasks.isEmpty)
        #expect(model.movedToShared == [task.id])
        await shared.refresh()
        let moved = try #require(shared.list(room)?.tasks[task.id]?.task)
        #expect(moved.title == "Bring the stove")
        #expect(moved.reminders.isEmpty)
        #expect(moved.links.isEmpty)
    }

    @Test("A viewer can't move anything into a shared list, and keeps their task")
    func viewerCannotMove() async throws {
        let server = FakeServer()
        let priyaRooms = server.device(for: "priya")
        let owner = SharedListsModel(rooms: server.device(for: "mckay"), now: { agreed })
        await owner.refresh()
        let list = TaskList(name: "Packing", kind: .project, createdAt: agreed)
        let room = try #require(await owner.share(list, tasks: [], with: ["priya": .viewer]))
        let priya = SharedListsModel(rooms: priyaRooms, now: { agreed })
        await priya.refresh()
        if let invite = priya.invites.first { await priya.accept(invite) }
        await priya.refresh()
        let model = try await model()
        model.observeSharedLists(priya)
        let task = try #require(await model.addTask(title: "Mine"))
        #expect(model.shareTargets.isEmpty)
        #expect(await model.moveToShared([task.id], room: room) == false)
        #expect(model.tasks.map(\.id) == [task.id])
        #expect(model.notice != nil)
    }
}
