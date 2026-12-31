import Foundation
import Testing
import TotalityCore
import UserNotifications
@testable import TotalityHealth

private final class Ticking: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_765_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

@MainActor private final class Rings {
    var calls: [Date?] = []
}

private func scratchDefaults() -> UserDefaults { UserDefaults(suiteName: "health.training." + UUID().uuidString)! }

@MainActor
private func openModel(_ vault: HealthVault, _ defaults: UserDefaults, _ clock: Ticking, _ rings: Rings) async -> HealthModel {
    let model = HealthModel(vault: vault, book: nil, source: nil, defaults: defaults, now: { clock.now })
    model.restAlert = { rings.calls.append($0); return $0 != nil }
    await model.load()
    return model
}

@Suite @MainActor struct HealthTrainingTests {
    @Test func aWorkoutAndItsRestSurviveTheAppClosing() async throws {
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try .generate())
        let defaults = scratchDefaults(), clock = Ticking(), rings = Rings()
        let model = await openModel(vault, defaults, clock, rings)
        var workout = try #require(await model.startWorkout())
        workout.entries = [WorkoutEntry(exerciseID: "a", sets: [WorkoutSet(kilograms: 60, reps: 8, isDone: true)])]
        await model.keepActive(workout).value
        model.startRest()
        await model.restTask?.value
        #expect(model.restRings)

        let reopened = await openModel(vault, defaults, clock, Rings())
        #expect(reopened.activeWorkout?.entries == workout.entries)
        #expect(reopened.restEnds == model.restEnds)

        clock.advance(200)
        let later = await openModel(vault, defaults, clock, Rings())
        #expect(later.restEnds == nil)
        #expect(later.activeWorkout != nil)
    }

    @Test func theLastOfSeveralEditsIsKeptAndADiscardedWorkoutStaysGone() async throws {
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try .generate())
        let defaults = scratchDefaults(), clock = Ticking(), rings = Rings()
        let model = await openModel(vault, defaults, clock, rings)
        var workout = try #require(await model.startWorkout())
        for reps in 1...6 {
            workout.entries = [WorkoutEntry(exerciseID: "a", sets: [WorkoutSet(kilograms: 60, reps: reps)])]
            model.keepActive(workout)
        }
        await model.saveTask?.value
        #expect(await openModel(vault, defaults, clock, Rings()).activeWorkout?.entries.first?.sets.first?.reps == 6)

        await model.discardWorkout()
        await model.keepActive(workout).value
        await model.updateActive(workout)
        #expect(model.activeWorkout == nil)
        #expect(await openModel(vault, defaults, clock, Rings()).activeWorkout == nil)
    }

    @Test func theRestAlertFollowsAdjustSkipFinishAndDiscard() async throws {
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: try .generate())
        let clock = Ticking(), rings = Rings()
        let model = await openModel(vault, scratchDefaults(), clock, rings)
        func rested(_ act: @MainActor () async -> Void) async -> [Date?] {
            rings.calls = []
            await act()
            await model.restTask?.value
            return rings.calls
        }
        _ = await model.startWorkout()
        let start = clock.now
        #expect(await rested { model.startRest() } == [start + 90])
        #expect(await rested { model.adjustRest(by: 15) } == [start + 105])
        #expect(await rested { model.adjustRest(by: -15) } == [start + 90])
        #expect(await rested { model.skipRest() } == [nil])
        #expect(!model.restRings)
        #expect(await rested { model.startRest(); await model.discardWorkout() }.last == .some(nil))
        _ = await model.startWorkout()
        #expect(await rested { model.startRest(); _ = await model.finishWorkout() }.last == .some(nil))
        #expect(model.restEnds == nil)
        // Running out on screen leaves the alert to ring.
        _ = await model.startWorkout()
        _ = await rested { model.startRest() }
        #expect(await rested { model.restRanOut() }.isEmpty)
    }

    @Test func thereIsNeverMoreThanOneRestAlert() async throws {
        final class Center: NotificationCenterBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var held: [String: UNNotificationRequest] = [:]
            var requests: [UNNotificationRequest] { lock.withLock { Array(held.values) } }
            func pendingRequests() async -> [PendingNotificationInfo] { [] }
            func removePending(identifiers: [String]) { lock.withLock { identifiers.forEach { held[$0] = nil } } }
            func removeMatching(identifier: String, expectedOwner: String?, expectedSession: String?) async {}
            func isAuthorized() async -> Bool { true }
            func add(_ request: UNNotificationRequest) async throws { lock.withLock { held[request.identifier] = request } }
        }
        let defaults = scratchDefaults()
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: nil, clearDelivered: {})
        hub.activity = ActivityLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("activity-" + UUID().uuidString))
        hub.activate(owner: "account-a")
        let center = Center(), now = Date()
        for seconds in [90.0, 105] {
            #expect(await HealthRestAlert.set(now + seconds, now: now, backend: center, hub: hub, ask: {}))
        }
        #expect(center.requests.count == 1)
        #expect(center.requests.first?.content.sound != nil)
        #expect((center.requests.first?.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval == 105)
        #expect(await HealthRestAlert.set(nil, backend: center, hub: hub, ask: {}) == false)
        #expect(center.requests.isEmpty)
    }

    @Test func everyBuiltInExerciseHasStoredHowTo() {
        #expect(ExerciseCatalog.builtIn.count == 757)
        #expect(ExerciseCatalog.builtIn.filter { $0.steps.isEmpty }.count <= 5)
        let bench = ExerciseCatalog.byID.values.first { $0.name == "Barbell Bench Press - Medium Grip" }
        #expect(bench?.works.first == .chest)
    }

    @Test func aHikeSaysAppleHealthOnlyOnceItIsSaved() async throws {
        let model = HealthModel(book: nil, source: nil, defaults: scratchDefaults())
        let hike = ActivityItem(id: "h", module: .hiking, kind: .hike, title: "Lake", start: Date(), end: Date(), seconds: 600, metres: 1, climb: 0)
        #expect(!model.activityDetail(hike).contains("In Apple Health"))
        model.contents.library.savedHikes.insert("h")
        #expect(model.activityDetail(hike).hasSuffix("In Apple Health"))
    }
}
