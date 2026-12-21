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
            private var _pending: [String: PendingNotificationInfo] = [:]
            private var _removedPending: [String] = []
            var onAdd: (@MainActor @Sendable () -> Void)?

            var pendingIDs: [String] { Array(lock.withLock { _pending.keys }).sorted() }
            var removedPending: [String] { lock.withLock { _removedPending } }
            func seed(_ id: String, owner: String?, session: String?) {
                lock.withLock { _pending[id] = PendingNotificationInfo(identifier: id, owner: owner, session: session) }
            }
            func owner(of id: String) -> String? { lock.withLock { _pending[id]?.owner } }

            func pendingRequests() async -> [PendingNotificationInfo] { lock.withLock { Array(_pending.values) } }
            func removePending(identifiers: [String]) {
                lock.withLock {
                    for id in identifiers {
                        _removedPending.append(id)
                        _pending.removeValue(forKey: id)
                    }
                }
            }
            func removeMatching(identifier: String, expectedOwner: String?, expectedSession: String?) async {
                lock.withLock {
                    guard let current = _pending[identifier],
                          current.session == expectedSession,
                          expectedSession != nil || current.owner == expectedOwner else { return }
                    _removedPending.append(identifier)
                    _pending.removeValue(forKey: identifier)
                }
            }
            func isAuthorized() async -> Bool { true }
            func add(_ request: UNNotificationRequest) async throws {
                let info = PendingNotificationInfo(
                    identifier: request.identifier,
                    owner: NotificationTarget(userInfo: request.content.userInfo)?.owner,
                    session: request.content.userInfo[DefaultNotificationCenterBackend.sessionUserInfoKey] as? String
                )
                lock.withLock { _pending[info.identifier] = info }
                if let hook = lock.withLock({ defer { onAdd = nil }; return onAdd }) {
                    await MainActor.run { hook() }
                }
            }
        }
        let defaults = UserDefaults(suiteName: "health.race." + UUID().uuidString)!
        let hub = NotificationHub(store: NotificationSettingsStore(defaults: defaults), seen: SeenAlerts(defaults: defaults), poster: nil, clearDelivered: {})
        hub.activity = ActivityLog(directory: FileManager.default.temporaryDirectory.appendingPathComponent("activity-" + UUID().uuidString))
        hub.activate(owner: "account-a")
        let backend = FakeBackend()
        backend.onAdd = { hub.preferences.set(.health, on: false) }
        let plan = [HealthReminders.Planned(key: "calories", title: "Cal", body: "", at: at(20))]
        await HealthReminders.schedule(plan, backend: backend, hub: hub)
        #expect(backend.pendingIDs.isEmpty)
        #expect(backend.removedPending.last == HealthReminders.prefix + "calories")

        // Switching to account-b and replacing fixed "health.goal.calories" mid-add must not get wiped by A's reconciliation.
        hub.preferences.set(.health, on: true)
        let switchBackend = FakeBackend()
        switchBackend.onAdd = {
            hub.activate(owner: "account-b")
            switchBackend.seed(HealthReminders.prefix + "calories", owner: "account-b", session: hub.accountRevision.uuidString)
        }
        await HealthReminders.schedule(plan, backend: switchBackend, hub: hub)
        #expect(switchBackend.owner(of: HealthReminders.prefix + "calories") == "account-b")
    }
}
