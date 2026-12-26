import Foundation
import os
#if os(iOS)
import BackgroundTasks
#endif

/// The one scheduler that keeps modules up to date before they're opened. Modules join through the
/// registry as `ModuleRefresher`s; the app calls `refresh()` at launch, on coming back, every `every`
/// while it's in front, and `runInBackground()` when iOS grants a background refresh.
///
/// iOS decides when a background refresh runs, usually a few times an hour at most, and only while the
/// content key can open, which is while the phone is unlocked. Instant alerts with the app closed come
/// through push (`PushSetup`); this is the fallback.
@MainActor
public final class AppRefresh {
    public static let shared = AppRefresh()
    /// What iOS knows the background refresh by. It's listed under BGTaskSchedulerPermittedIdentifiers.
    public static let backgroundIdentifier = "app.totality.client.refresh"
    /// How often modules fetch while Totality is in front (default floor for high-frequency modules).
    public static let every = Duration.seconds(60)
    /// Decision B2: per-module refresh intervals while the app is open.
    public static func interval(for module: ModuleID) -> Duration {
        switch module {
        case .messages, .mail:
            Duration.seconds(60)
        case .calendar, .tasks, .social:
            Duration.seconds(300)
        default:
            Duration.seconds(900)
        }
    }
    /// The soonest iOS is asked to run the next background refresh.
    public static let soonest: TimeInterval = 15 * 60

    /// The modules to refresh. Nil until content opens, and again while the key moves.
    /// Replacing or clearing the registry clears per-module timestamps so a new account fetches right away.
    public var registry: ModuleRegistry? {
        didSet {
            lastRefreshed.removeAll()
            opened += 1
        }
    }
    /// Things kept fresh on the same beat that aren't modules, like settings' storage bars. They run after
    /// the modules, which may have just stored or removed something.
    public var extras: [String: @MainActor () async -> Void] = [:]
    /// The order modules are warmed and refreshed in: most-used first (Ruling A5, GAP-67).
    /// Every module appears here so one file decides the warm-up order.
    public static let moduleOrder: [ModuleID] = [
        .messages, .mail, .reader, .calendar, .tasks, .social, .groups,
        .weather, .photos, .player, .contacts, .clock, .hiking, .health,
        .news, .web, .ai, .calls, .money
    ]

    /// Priority rank for a module during warm-up and refresh.
    public static func priority(for module: ModuleID) -> Int {
        moduleOrder.firstIndex(of: module) ?? moduleOrder.count
    }

    /// Modules the person removed from Home. Kept only for backwards compatibility during the transition
    /// to the fixed Home (HOME-01, GAP-67): empty by default so every module is prepared.
    public var removed: Set<ModuleID> = []
    private var running: Task<Void, Never>?
    private var lastRefreshed: [ModuleID: ContinuousClock.Instant] = [:]
    /// Counts registries, so a refresh begun for one account never marks another's modules as done.
    private var opened = 0
    /// The beat is never exact, so a module due within this long of it goes now, not a whole beat later.
    public static let slack = Duration.seconds(5)
    public static func isDue(last: ContinuousClock.Instant?, now: ContinuousClock.Instant, every: Duration) -> Bool {
        guard let last else { return true }
        return last.duration(to: now) + slack >= every
    }
    /// Runs before anything is fetched in the background: what was closed when the app was left opens again.
    public var beforeBackground: (@MainActor () async -> Void)?
    /// Runs when a background refresh ends, cut short or not, before iOS suspends the app again.
    public var afterBackground: (@MainActor () async -> Void)?
    /// Background work going on now. A push can arrive during a refresh, and the first to end mustn't close the
    /// message store under the other.
    private var holds = 0
    public var isWorkingInBackground: Bool { holds > 0 }

    public func beginBackgroundWork() async {
        holds += 1
        await beforeBackground?()
    }

    public func endBackgroundWork() async {
        holds = max(0, holds - 1)
        if holds == 0 { await afterBackground?() }
    }
    private static let log = Logger(subsystem: "app.totality.client", category: "refresh")

    public init() {}

    /// Every eligible module fetches what's new, one after another, honoring per-module refresh intervals (B2).
    /// Pass `force: true` to ignore intervals (e.g. pull-to-refresh or launch).
    public func refresh(force: Bool = false) async {
        if let running {
            await running.value
            return
        }
        // Counted from when a refresh starts, so a slow one doesn't push the next one back.
        let now = ContinuousClock.now
        let refreshers = (registry?.refreshers ?? [])
            .filter { refresher in
                guard !removed.contains(refresher.module) else { return false }
                if force { return true }
                return Self.isDue(last: lastRefreshed[refresher.module], now: now, every: Self.interval(for: refresher.module))
            }
            .sorted { Self.priority(for: $0.module) < Self.priority(for: $1.module) }
        let extras = extras.sorted { $0.key < $1.key }.map(\.value)
        let opened = opened
        let task = Task { @MainActor in
            for refresher in refreshers {
                guard !Task.isCancelled, opened == self.opened else { return }
                let start = ContinuousClock.now
                await refresher.refreshAhead()
                if opened == self.opened { lastRefreshed[refresher.module] = now }
                let took = (ContinuousClock.now - start).components
                let milliseconds = Int(took.seconds * 1000 + took.attoseconds / 1_000_000_000_000_000)
                let module = refresher.module.rawValue
                Self.log.notice("\(module, privacy: .public) took \(milliseconds, privacy: .public) ms")
            }
            for extra in extras {
                guard !Task.isCancelled else { return }
                await extra()
            }
        }
        running = task
        // When iOS ends a background refresh, the work it was waiting on stops too.
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        running = nil
    }

    /// Asks iOS for the next background refresh. Asking again replaces the earlier request.
    public func scheduleBackground() {
        #if os(iOS)
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.soonest)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    /// One background refresh. The next is asked for first, so one iOS cuts short still leads to another.
    /// Alerts are collected first, so a window iOS cuts short has still posted what's new.
    public func runInBackground() async {
        scheduleBackground()
        await beginBackgroundWork()
        if let notify = extras["notifications"] { await notify() }
        await refresh()
        await endBackgroundWork()
    }
}
