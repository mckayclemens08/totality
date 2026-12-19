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
    /// How often modules fetch while Totality is in front.
    public static let every = Duration.seconds(60)
    /// The soonest iOS is asked to run the next background refresh.
    public static let soonest: TimeInterval = 15 * 60

    /// The modules to refresh. Nil until content opens, and again while the key moves.
    public var registry: ModuleRegistry?
    /// Things kept fresh on the same beat that aren't modules, like settings' storage bars. They run after
    /// the modules, which may have just stored or removed something.
    public var extras: [String: @MainActor () async -> Void] = [:]
    /// Modules the person removed from Home. They don't fetch in the background until they're added back.
    public var removed: Set<ModuleID> = []
    private var running: Task<Void, Never>?
    /// Runs when a background refresh ends, cut short or not, before iOS suspends the app again.
    public var afterBackground: (@MainActor () async -> Void)?
    private static let log = Logger(subsystem: "app.totality.client", category: "refresh")

    public init() {}

    /// Every module fetches what's new, one after another. Asking while a refresh is under way waits for
    /// that one instead of starting another.
    public func refresh() async {
        if let running {
            await running.value
            return
        }
        let refreshers = (registry?.refreshers ?? []).filter { !removed.contains($0.module) }
        let extras = extras.sorted { $0.key < $1.key }.map(\.value)
        let task = Task { @MainActor in
            for refresher in refreshers {
                guard !Task.isCancelled else { return }
                let start = ContinuousClock.now
                await refresher.refreshAhead()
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
        if let notify = extras["notifications"] { await notify() }
        await refresh()
        await afterBackground?()
    }
}
