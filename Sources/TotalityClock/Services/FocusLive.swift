import Foundation
import TotalityCore
#if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif

/// The Focus card's buttons. They work on the saved round itself, so they do with the app closed.
public enum FocusControls {
    /// The saved round changed from the Lock Screen.
    static let changed = Notification.Name("clock.focusChanged")

    /// Called once, as the app starts.
    @MainActor public static func install() {
        #if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
        FocusControlIntent.handler = { stops, owner in
            let now = Date()
            guard let session = press(stops: stops, at: now, in: .standard) else { return }
            try? await NotificationAlarms(owner: owner).replaceFocusNotifications(for: session, now: { Date() })
            await FocusActivity.follow(session, at: now, owner: owner)
            NotificationCenter.default.post(name: changed, object: nil)
        }
        #endif
    }

    /// Stop, or else pause or resume whatever is showing, which after a session's end is its break.
    @MainActor static func press(stops: Bool, at now: Date, in defaults: UserDefaults) -> FocusSession? {
        guard var log = ClockModel.savedFocus(in: defaults) else { return nil }
        FocusLog.advance(&log, at: now)
        let action: FocusSession.Action = stops ? .stop : log.session.status == .paused ? .resume : .pause
        FocusSession.apply(action, to: &log.session, at: now)
        return ClockModel.saveFocus(log, in: defaults) ? log.session : nil
    }
}

#if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
/// Keeps the Focus card on the Lock Screen and in the Dynamic Island in step with the round.
@MainActor enum FocusActivity {
    static func follow(_ session: FocusSession, at now: Date, owner: String?) async {
        guard session.status != .ready else { return await end() }
        let isBreak = session.phase == .rest
        let state = FocusActivityAttributes.ContentState(
            isBreak: isBreak, number: session.number, rounds: FocusSession.roundSize, endsAt: session.endsAt,
            breakEndsAt: isBreak ? nil : session.endsAt?.addingTimeInterval(FocusSession.breakSeconds),
            pausedSeconds: FocusSession.remaining(session, at: now)
        )
        let content = ActivityContent(state: state, staleDate: session.endsAt)
        guard await !update(content) else { return }
        // iOS only starts one while the app is in front; the next opening tries again.
        _ = try? Activity.request(attributes: FocusActivityAttributes(owner: owner), content: content)
    }

    /// Changes the card that's showing, and takes away any other. False when there's none.
    nonisolated private static func update(_ content: ActivityContent<FocusActivityAttributes.ContentState>) async -> Bool {
        var updated = false
        for activity in Activity<FocusActivityAttributes>.activities where activity.activityState == .active || activity.activityState == .stale {
            if updated {
                await activity.end(nil, dismissalPolicy: .immediate)
            } else {
                await activity.update(content)
                updated = true
            }
        }
        return updated
    }

    nonisolated static func end() async {
        for activity in Activity<FocusActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
#endif
