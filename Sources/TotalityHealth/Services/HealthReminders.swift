import Foundation
import TotalityCore
import UserNotifications

/// Health's evening nudges (spec §6): one per goal that isn't met yet today, at a fixed time, planned on
/// this iPhone from what's logged here. Planned again whenever food or a workout is logged or Health
/// refreshes, and taken back the moment the goal is met. Nothing about them leaves the phone.
public enum HealthReminders {
    public struct Planned: Equatable, Sendable {
        public let key: String
        public let title: String
        public let body: String
        public let at: Date
    }

    /// When each kind goes off, as hour and minute.
    static let times: [String: (Int, Int)] = ["calories": (20, 0), "protein": (20, 0), "steps": (20, 0), "workout": (18, 0)]

    /// Which reminders today still needs. Ones whose time has passed, or whose goal is met, aren't planned.
    public static func plan(
        goals: HealthGoals, intake: HealthIntake, steps: Int?, trainedToday: Bool,
        allowed: (String) -> Bool, now: Date, calendar: Calendar = .current, evening: Int = 20 * 60
    ) -> [Planned] {
        func at(_ key: String) -> Date? {
            let time = key == "workout" ? times[key] : (evening / 60, evening % 60)
            guard let (hour, minute) = time,
                  let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now), date > now else { return nil }
            return date
        }
        var planned: [Planned] = []
        // One food reminder, not one for calories and another for protein.
        let energyLeft = Int((goals.kilocalories - intake.kilocalories).rounded())
        let proteinLeft = Int((goals.protein - intake.protein).rounded())
        let wantsProtein = allowed("protein") && goals.protein > 0 && proteinLeft > 0
        if allowed("calories"), energyLeft > 0, let date = at("calories") {
            let protein = wantsProtein ? " · \(proteinLeft) g of protein to go" : ""
            planned.append(Planned(key: "calories", title: "Food goal", body: "\(energyLeft.formatted()) kcal left today" + protein, at: date))
        } else if wantsProtein, let date = at("protein") {
            planned.append(Planned(key: "protein", title: "Protein goal", body: "\(proteinLeft) g of protein to go", at: date))
        }
        // Steps only when Apple Health gives a number; no number isn't zero steps.
        if allowed("steps"), let steps, steps < goals.steps, let date = at("steps") {
            planned.append(Planned(key: "steps", title: "Steps goal", body: "\((goals.steps - steps).formatted()) steps to go today", at: date))
        }
        if allowed("workout"), !trainedToday, let date = at("workout") {
            planned.append(Planned(key: "workout", title: "Workout", body: "No workout logged yet today", at: date))
        }
        return planned
    }

    public static let prefix = "health.goal."

    /// Where plans go. Does nothing until the app points it at iOS (tests have no notification centre).
    @MainActor public static var scheduler: @MainActor ([Planned]) async -> Void = { _ in }

    public static func cancelPending() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: times.keys.map { prefix + $0 } + [HealthRestAlert.id])
    }

    /// The Notifications page changed: a goal switched off doesn't ring tonight. One switched on is planned
    /// the next time Health looks at the day.
    @MainActor
    public static func alertSwitchesChanged(
        hub: NotificationHub = .shared, backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared
    ) {
        let off = NotificationHub.healthGoalKinds.filter { !hub.allows($0) || !hub.preferences.isOn(.health) }
        backend.removePending(identifiers: off.map { prefix + $0.key })
    }

    /// Soonest eligible Health reminders within the remaining notification slot budget.
    static func eligible(_ planned: [Planned], room: Int, allowed: (String) -> Bool) -> [Planned] {
        guard room > 0 else { return [] }
        return Array(planned.filter { allowed($0.key) }.sorted { $0.at < $1.at }.prefix(room))
    }

    /// Replaces today's planned reminders with these, in iOS.
    @MainActor
    public static func schedule(
        _ planned: [Planned],
        backend: any NotificationCenterBackend = DefaultNotificationCenterBackend.shared,
        hub: NotificationHub = .shared
    ) async {
        guard let owner = hub.owner else { return }
        let revision = hub.accountRevision
        let pending = await backend.pendingRequests()
        guard hub.owner == owner, hub.accountRevision == revision else { return }
        backend.removePending(identifiers: times.keys.map { prefix + $0 })
        guard hub.preferences.isOn(.health) else { return }
        let room = PendingAlertBudget.available(replacing: prefix, pending: pending.map(\.identifier))
        let candidates = eligible(planned, room: room) { key in
            NotificationHub.healthGoalKinds.first { $0.key == key }.map(hub.allows) ?? false
        }
        await PendingAlertBudget.makeRoom(for: candidates.count, prefix: prefix, backend: backend)
        for item in candidates {
            let id = prefix + item.key
            guard owner == hub.owner, hub.accountRevision == revision, hub.preferences.isOn(.health),
                  let kind = NotificationHub.healthGoalKinds.first(where: { $0.key == item.key }),
                  hub.allows(kind) else { continue }
            // Carry the occurrence date (ISO day string) so late taps after midnight land on the right day.
            let dayStamp = String(Int(Calendar.current.startOfDay(for: item.at).timeIntervalSince1970))
            // A nudge about a goal, not a time the person set, so it waits for Focus to end.
            let request = AlertRequest.make(
                id: id, title: item.title, from: NotificationWording.subtitle(for: .health), body: item.body, thread: "health.goals",
                target: NotificationTarget(module: .health, kind: item.key, item: dayStamp, owner: owner), at: item.at,
                quiet: hub.preferences.isQuiet(at: item.at), comesThroughFocus: false, session: revision
            )
            do {
                try await backend.add(request)
            } catch {
                continue
            }
            let stillValid = owner == hub.owner && hub.accountRevision == revision && hub.preferences.isOn(.health) && hub.allows(kind)
            if !stillValid {
                await backend.removeMatching(identifier: id, expectedOwner: owner, expectedSession: revision.uuidString)
                if owner != hub.owner || hub.accountRevision != revision { return }
            }
        }
    }
}

extension HealthModel {
    /// Plans tonight's goal reminders from what's logged now. Only once goals are set.
    public func planGoalReminders() async {
        let hub = NotificationHub.shared
        guard let reminderOwner, reminderOwner == hub.owner else { return }
        let today = now()
        let trained = finishedWorkouts.contains { Calendar.current.isDate($0.startedAt, inSameDayAs: today) }
            || activities.contains { Calendar.current.isDate($0.start, inSameDayAs: today) }
        let planned = settings.goalsSet ? HealthReminders.plan(
            goals: goals, intake: intake, steps: day?.steps, trainedToday: trained,
            allowed: { key in NotificationHub.healthGoalKinds.first { $0.key == key }.map(hub.allows) ?? false }, now: today,
            evening: reminderMinutes
        ) : []
        await HealthReminders.scheduler(planned)
    }
}
