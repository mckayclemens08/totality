import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

@MainActor @Suite struct Stage7ListScreensTests {
    private func open(_ vault: TaskVault) async -> TasksModel {
        let model = TasksModel(vault: vault, calendar: denver, now: { agreed })
        await model.load()
        return model
    }

    @Test func countsUndoAndReopen() async throws {
        let store = MemoryBlobs()
        let key = try ContentRootKey.generate()
        let model = await open(TaskVault(store: store, rootKey: key))
        let today = try #require(await model.add("Print permit", in: .today).first)
        await model.add("Renew passport", in: .inbox)
        await model.add("Clean boots", in: .anytime)
        await model.add("Visit Moab", in: .someday)
        let day = model.today.adding(days: 1, in: denver)
        let later = try #require(await model.addTask(title: "Pack the car", scheduled: day))
        let order = TasksHomeView.pillOrder
        #expect(order.map { model.count($0) } == [1, 1, 1, 1, 1, 0])
        await model.toggle(later.id)
        #expect(model.count(.upcoming) == 0)
        #expect(model.count(.logbook) == 1)
        await model.undoCompletion()
        #expect(model.count(.upcoming) == 1)
        await model.toggle(today.id)
        #expect(model.progress.count == "1 of 1")
        #expect(model.weekTally.done == 1)
        #expect(model.logbook(matching: "permit").first?.tasks.first?.id == today.id)
        await model.delete(tasks: [today.id, later.id])
        #expect(model.weekTally.done == 0 && model.count(.upcoming) == 0)
        model.undoDelete()
        let again = await open(TaskVault(store: store, rootKey: key))
        #expect(order.map { again.count($0) } == [0, 1, 1, 1, 1, 1])
        #expect(again.weekTally.done == 1 && again.progress.done == 1)
        await again.toggle(today.id)
        let reopened = await open(TaskVault(store: store, rootKey: key))
        #expect(reopened.count(.logbook) == 0 && reopened.count(.today) == 1)
        #expect(reopened.weekTally.done == 0)
        #expect(!String(decoding: store.everything, as: UTF8.self).contains("Print permit"))
    }

    @Test func archiveIncludesUnfiledAndKeepsHeadings() async throws {
        let vault = TaskVault(store: MemoryBlobs(), rootKey: try .generate())
        let model = await open(vault)
        let area = try #require(await model.addList(name: "Outdoors", kind: .area))
        let project = try #require(await model.addList(name: "Trip", kind: .project, deadline: model.today))
        let parked = try #require(await model.addList(name: "Gear", kind: .project))
        let filed = try #require(await model.addList(name: "Garden", kind: .project, area: area.id))
        await model.addHeading("Packing", to: project.id)
        let heading = try #require(model.list(project.id)?.headings.first)
        await model.add("Fuel", in: .anytime, list: project.id, heading: heading.id)
        await model.add("Map", in: .anytime, list: area.id)
        await model.changeList(project.id) { $0.status = .finished }
        await model.changeList(parked.id) { $0.status = .someday }
        await model.changeList(filed.id) { $0.status = .finished }
        let again = await open(vault)
        #expect(Set(again.finishedProjects.map(\.id)) == [project.id, parked.id, filed.id])
        #expect(again.looseTasks(in: area).map(\.title) == ["Map"])
        let trip = try #require(again.list(project.id))
        #expect(trip.deadline == again.today)
        #expect(again.sections(of: trip).first?.tasks.first?.title == "Fuel")
        await again.changeList(parked.id) { $0.status = .active }
        #expect(again.projects(in: nil).map(\.id) == [parked.id])
        #expect(again.finishedProjects.count == 2)
    }

    @Test func filteredSelectionOnlyActsOnVisibleTasks() async throws {
        let vault = TaskVault(store: MemoryBlobs(), rootKey: try .generate())
        let model = await open(vault)
        let items = await model.add("Change filter\nMend fence\nBuy boots", in: .anytime)
        try #require(items.count == 3)
        await model.addTag("home", to: items.prefix(2).map(\.id))
        let yesterday = model.today.adding(days: -1, in: denver)
        await model.change(items[0].id) { $0.deadline = yesterday }
        let rules = SmartRules(rules: [.init(kind: .tag, tag: "home"), .init(kind: .deadline, days: -1)])
        let list = try #require(await model.addList(name: "Home", kind: .smart, rules: rules))
        #expect(model.tasks(matching: rules).map(\.id) == [items[0].id])
        await model.changeList(list.id) { $0.rules?.match = .any; $0.isPinned = true }
        let again = await open(vault)
        let smart = try #require(again.smartLists.first)
        #expect(smart.isPinned)
        let any = try #require(smart.rules)
        let selection = TaskSelection()
        selection.begin()
        selection.selectAll(again.tasks(matching: any).map(\.id))
        #expect(selection.ids.count == 2)
        selection.retainVisible(again.tasks(matching: rules).map(\.id))
        await again.complete(selection.ids)
        selection.end()
        #expect(again.count(.logbook) == 1)
        #expect(again.tasks(matching: any).map(\.id) == [items[1].id])
        selection.start(with: items[0].id)
        selection.retainVisible(again.logbook(matching: "boots").flatMap(\.tasks).map(\.id))
        #expect(selection.ids.isEmpty)
        selection.end()
        selection.dragging = items[1].id
        selection.isDragMoving = true
        #expect(selection.showsTray)
        await again.move([items[1].id], to: .bucket(.today))
        await again.delete(tasks: [], lists: [list.id])
        await again.finishPendingDelete()
        let finalModel = await open(vault)
        #expect(finalModel.smartLists.isEmpty)
        #expect(finalModel.tasks.count == 3 && finalModel.count(.today) == 1)
    }

    @Test func savedLinkNavigationAndReminderEdits() async throws {
        let vault = TaskVault(store: MemoryBlobs(), rootKey: try .generate())
        let model = await open(vault)
        let task = try #require(await model.add("Call ranger", in: .today).first)
        let source = TaskSource(module: .reader, itemID: UUID().uuidString, title: "Permit")
        await model.change(task.id) { $0.source = source; $0.links = [source] }
        await model.addReminder(task.id, .at(model.today, .noon))
        var reminder = try #require(model.tasks.first?.reminders.first)
        reminder.kind = .at(model.today, .evening)
        await model.replaceReminder(task.id, reminder)
        let again = await open(vault)
        let saved = try #require(again.tasks.first)
        #expect(saved.reminders == [reminder])
        var opened: [TaskSource] = []
        again.onOpenSource = { opened.append($0); return .available }
        await again.openSource(of: saved)
        await again.openLink(try #require(saved.links.first))
        #expect(opened == [source, source])
        again.onOpenSource = { _ in .missing }
        await again.openLink(source)
        #expect(again.notice != nil && again.tasks.count == 1)
        await again.removeReminder(task.id, reminder.id)
        let finalModel = await open(vault)
        #expect(finalModel.tasks.first?.reminders.isEmpty == true)
    }

    #if DEBUG
    @Test func samplesUseSeparateMemoryAndNoDeviceServices() async throws {
        let fixture = TasksSample(page: "tasks", state: "sample")
        let model = fixture.model
        #expect(model.todayRows.map(\.title) == ["Print permit", "Fuel canister", "Charge lamp", "Call Leo"])
        #expect(model.todayRows.map { TaskRules.part(of: $0) } == [.morning, .morning, .afternoon, .evening])
        #expect(model.progress.count == "1 of 4")
        #expect(model.reminderCenter == nil && model.alarmMaker == nil && model.actionQueue == nil)
        #expect(model.agenda == nil && model.replyWatchers.isEmpty && !fixture.shared.isAvailable)
        #expect(fixture.shared.assignedToMe.first?.task.assignedBy == "Dana")
        let packing = try #require(fixture.shared.lists.first)
        await fixture.shared.rename(packing.room, to: "Gear")
        await model.toggle(try #require(model.todayRows.last?.id))
        let fresh = TasksSample(page: "upcoming", state: "offline")
        #expect(fresh.model.progress.count == "1 of 4")
        #expect(fresh.shared.lists.first?.displayName == "Packing")
        #expect(fresh.model.upcoming.first?.events.first?.title == "Dawn hike")
        #expect(TasksSample(page: "tasks", state: "loading").model.phase == .loading)
        #expect(TasksSample(page: "tasks", state: "empty").model.tasks.isEmpty)
        let failed = TasksSample(page: "tasks", state: "failed")
        #expect(failed.model.refreshFailed && !failed.model.tasks.isEmpty)
        let history = try TasksSample.packingHistory()
        let replay = GroupDocReplay.replay(history, owner: "mckay")
        let preview = TasksGroupDocHost().preview(room: "sample", replay: replay)
        #expect(preview.title == "Packing" && preview.itemCount == 3)
    }
    #endif
}
