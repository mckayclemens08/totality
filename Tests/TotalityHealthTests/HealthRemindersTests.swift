import Foundation
import Testing
import TotalityCore
import UserNotifications
@testable import TotalityHealth

@Suite struct HealthRemindersTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(_ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: hour))!
    }

    @Test func onlyGoalsNotMetArePlanned() {
        let goals = HealthGoals(kilocalories: 2000, protein: 120, carbs: 0, fat: 0, steps: 10_000)
        let plans = HealthReminders.plan(
            goals: goals, intake: HealthIntake(kilocalories: 1550, protein: 130), steps: 12_000, trainedToday: false,
            allowed: { _ in true }, now: at(9), calendar: calendar
        )
        #expect(plans.map(\.key) == ["calories", "workout"])
        #expect(plans.first?.body == "450 kcal left today")
        #expect(plans.first?.at == at(20))
    }

    @Test func switchedOffOrPastTimeIsNotPlanned() {
        let goals = HealthGoals.starting
        let off = HealthReminders.plan(goals: goals, intake: HealthIntake(), steps: nil, trainedToday: false,
                                       allowed: { $0 == "workout" }, now: at(9), calendar: calendar)
        #expect(off.map(\.key) == ["workout"])
        let late = HealthReminders.plan(goals: goals, intake: HealthIntake(), steps: 0, trainedToday: false,
                                        allowed: { _ in true }, now: at(21), calendar: calendar)
        #expect(late.isEmpty)
    }

    @Test func noStepNumberIsNotZeroSteps() {
        let plans = HealthReminders.plan(goals: .starting, intake: HealthIntake(kilocalories: 5000, protein: 500), steps: nil,
                                         trainedToday: true, allowed: { _ in true }, now: at(9), calendar: calendar)
        #expect(plans.isEmpty)
    }

    @Test func eligibleSortsChronologicallyRespectsBudgetAndKindFilter() {
        let plans = [
            HealthReminders.Planned(key: "calories", title: "Cal", body: "", at: at(20)),
            HealthReminders.Planned(key: "workout", title: "Workout", body: "", at: at(18)),
            HealthReminders.Planned(key: "steps", title: "Steps", body: "", at: at(20)),
        ]
        let filtered = HealthReminders.eligible(plans, room: 1) { $0 != "workout" }
        #expect(filtered.map(\.key) == ["calories"])
        let chronological = HealthReminders.eligible(plans, room: 2) { _ in true }
        #expect(chronological.map(\.key) == ["workout", "calories"])
    }

    @MainActor @Test func scheduleReconcilesPreferenceDisableOrAccountSwitchDuringAdd() async throws {
        final class FakeBackend: NotificationCenterBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var _pending: [String] = []
            private var _removedPending: [String] = []
            private var _removedDelivered: [String] = []
            var onAdd: (@MainActor @Sendable () -> Void)?

            var pending: [String] { lock.withLock { _pending } }
            var removedPending: [String] { lock.withLock { _removedPending } }
            var removedDelivered: [String] { lock.withLock { _removedDelivered } }

            func pendingIdentifiers() async -> [String] { lock.withLock { _pending } }
            func removePending(identifiers: [String]) {
                lock.withLock {
                    _removedPending.append(contentsOf: identifiers)
                    _pending.removeAll { identifiers.contains($0) }
                }
            }
            func removeDelivered(identifiers: [String]) {
                lock.withLock { _removedDelivered.append(contentsOf: identifiers) }
            }
            func isAuthorized() async -> Bool { true }
            func add(_ request: UNNotificationRequest) async throws {
                let id = request.identifier
                lock.withLock { _pending.append(id) }
                if let hook = lock.withLock({ defer { onAdd = nil }; return onAdd }) {
                    await MainActor.run { hook() }
                }
            }
        }
        let defaults = UserDefaults(suiteName: "health.race." + UUID().uuidString)!
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: nil, clearDelivered: {})
        hub.activate(owner: "account-a")
        let backend = FakeBackend()
        backend.onAdd = { hub.preferences.set(.health, on: false) }
        let plan = [HealthReminders.Planned(key: "calories", title: "Cal", body: "", at: at(20))]
        await HealthReminders.schedule(plan, backend: backend, hub: hub)
        #expect(!backend.pending.contains(HealthReminders.prefix + "calories"))
        #expect(backend.removedPending.contains(HealthReminders.prefix + "calories"))
        #expect(backend.removedDelivered.contains(HealthReminders.prefix + "calories"))
    }
}
