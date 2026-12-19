import Foundation
import Testing
import TotalityCore
@testable import TotalityHiking

@MainActor
final class FakeEvents: EventMaker {
    var failures = 0
    var made: [EventPlan] = []
    func makeEvent(_ plan: EventPlan) async throws {
        if failures > 0 {
            failures -= 1
            throw EventMakingError.notSaved
        }
        made.append(plan)
    }
}

final class FakeTasks: TaskMaker, @unchecked Sendable {
    let module = ModuleID.tasks
    let kinds: Set<ContentKind> = [.task]
    var failing: Set<String> = []
    var made: [TaskDraft] = []
    func makeTask(_ draft: TaskDraft) async throws -> TaskMade {
        if failing.contains(draft.title) { throw HikingError.failed }
        made.append(draft)
        return TaskMade(id: UUID(), title: draft.title, place: "Inbox")
    }
}

@Suite @MainActor struct TripTemplateTests {
    let denver: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        return calendar
    }()

    func template() -> TripTemplate {
        TripTemplate(name: "Saturday in the foothills", trailID: "way/1", trailName: "Chautauqua loop", trailMetres: 6437,
                     startHour: 8, startMinute: 0, hours: 2.5, packing: ["Water bottles", "Traction cleats"])
    }

    @Test("Templates are sealed: the stored blob holds neither the name nor the packing list")
    func sealed() async throws {
        let store = MemoryBlobStore()
        let log = HikeLog(store: store, rootKey: try ContentRootKey.generate())
        try await log.save(template())
        #expect(await log.templates().map(\.name) == ["Saturday in the foothills"])
        let blobs = store.all
        #expect(blobs.keys.allSatisfy { $0.hasSuffix(HikeLog.templateSuffix) })
        for data in blobs.values {
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains("foothills") && !text.contains("cleats"))
        }
        #expect(HikeLog.sealedPurposes[HikeLog.templateSuffix] == .hikeTemplate)
        #expect(await log.hikes().isEmpty)
    }

    @Test("A trip starts at the template's time and its packing is due at 6 PM the evening before")
    func planTimes() throws {
        let day = try #require(denver.date(from: DateComponents(year: 2026, month: 12, day: 19)))
        // A fixed "now" keeps this test from failing once the date has passed.
        let now = try #require(denver.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let plan = TripPlan(template: template(), day: day, calendar: denver, now: now)
        #expect(denver.dateComponents([.day, .hour, .minute], from: plan.start) == DateComponents(day: 19, hour: 8, minute: 0))
        #expect(plan.end.timeIntervalSince(plan.start) == 2.5 * 3600)
        #expect(denver.dateComponents([.day, .hour], from: plan.packingDue) == DateComponents(day: 18, hour: 18))
    }

    @Test("When part of a trip fails, what saved is kept and Retry makes only what's missing")
    func partialFailureRetry() async throws {
        let model = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try .generate()), location: nil,
                                units: HikeUnits(metric: false))
        let events = FakeEvents()
        let tasks = FakeTasks()
        tasks.failing = ["Traction cleats"]
        model.eventMaker = events
        model.taskMaker = tasks
        let day = try #require(denver.date(from: DateComponents(year: 2026, month: 12, day: 19)))
        let plan = TripPlan(template: template(), day: day, calendar: denver)

        let first = await model.createTrip(plan)
        #expect(first.eventSaved)
        #expect(first.packed == [0])
        #expect(first.packingFailed)
        #expect(!first.isDone(for: plan))
        #expect(events.made.count == 1)
        #expect(events.made.first?.title == "Saturday in the foothills")
        #expect(tasks.made.first?.due == plan.packingDue)

        tasks.failing = []
        let second = await model.createTrip(plan, after: first)
        #expect(second.isDone(for: plan))
        #expect(!second.hasFailure)
        #expect(events.made.count == 1)
        #expect(tasks.made.map(\.title) == ["Water bottles", "Traction cleats"])
    }

    @Test("Without the Calendar or Tasks, nothing is made and the trip says which is missing")
    func missingMakers() async throws {
        let model = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try .generate()), location: nil,
                                units: HikeUnits(metric: false))
        let plan = TripPlan(template: template(), day: Date(), calendar: denver)
        let progress = await model.createTrip(plan)
        #expect(progress.missingCalendar && progress.missingTasks)
        #expect(!progress.eventSaved && progress.packed.isEmpty)
    }

    @Test("Saving trims the name, drops empty packing items and keeps times in range")
    func cleaned() async throws {
        let model = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try .generate()), location: nil,
                                units: HikeUnits(metric: false))
        var raw = template()
        raw.name = "  Saturday  "
        raw.packing = ["Map", "  ", ""]
        raw.startHour = 30
        #expect(await model.saveTemplate(raw))
        let saved = try #require(model.templates.first)
        #expect(saved.name == "Saturday")
        #expect(saved.packing == ["Map"])
        #expect(saved.startHour == 23)
        await model.deleteTemplate(saved)
        #expect(model.templates.isEmpty)
    }
}

@Suite @MainActor struct TripTemplateReviewTests {
    let denver: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        return calendar
    }()

    @Test("A trip whose start has passed can't be made, and packing after 6 PM the evening before is due at the start")
    func pastTimes() throws {
        let template = TripTemplate(name: "Dawn patrol", startHour: 8, packing: ["Headlamp"])
        let saturday = try #require(denver.date(from: DateComponents(year: 2026, month: 12, day: 19)))
        let nineAM = try #require(denver.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 9)))
        #expect(!TripPlan(template: template, day: saturday, calendar: denver, now: nineAM).isAhead)
        let fridayNight = try #require(denver.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 21)))
        let late = TripPlan(template: template, day: saturday, calendar: denver, now: fridayNight)
        #expect(late.isAhead)
        #expect(late.packingDue == late.start)
    }

    @Test("Tasks from a trip point back at its template, which Hiking can still find")
    func sourcePointsAtTemplate() async throws {
        let model = HikingModel(log: HikeLog(store: MemoryBlobStore(), rootKey: try .generate()), location: nil,
                                units: HikeUnits(metric: false))
        await model.load()
        let template = TripTemplate(name: "No route", packing: ["Map"])
        #expect(await model.saveTemplate(template))
        let tasks = FakeTasks()
        model.taskMaker = tasks
        model.eventMaker = FakeEvents()
        let day = Date().addingTimeInterval(3 * 86400)
        _ = await model.createTrip(TripPlan(template: template, day: day, calendar: denver))
        let itemID = try #require(tasks.made.first?.source.itemID)
        #expect(itemID == TripTemplate.itemPrefix + template.id.uuidString)
        #expect(model.hasItem(itemID))
        await model.deleteTemplate(try #require(model.templates.first))
        #expect(!model.hasItem(itemID))
    }
}
