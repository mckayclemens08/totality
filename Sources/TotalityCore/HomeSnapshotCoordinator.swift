import Foundation

/// Coalesces encrypted Home snapshot saves into one debounced path (HOME-17 / Closing 48).
/// Whenever any module's live Home copy differs from the last saved value, schedules one save
/// after `delay` (or saves immediately on `flush()` when the app enters the background).
@MainActor
public final class HomeSnapshotCoordinator<Snapshot: Equatable & Sendable> {
    private var lastSaved: Snapshot?
    private var pending: Snapshot?
    private var task: Task<Void, Never>?
    private let delay: Duration
    private let wait: @MainActor (Duration) async throws -> Void
    private let save: @MainActor (Snapshot) async -> Void

    /// `wait` is the clock. A test hands in its own, so it decides when the delay is over.
    public init(
        delay: Duration = .seconds(1), wait: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        save: @escaping @MainActor (Snapshot) async -> Void
    ) {
        self.delay = delay
        self.wait = wait
        self.save = save
    }

    public func setInitial(_ snapshot: Snapshot?) {
        lastSaved = snapshot
        pending = nil
        task?.cancel()
        task = nil
    }

    public func update(_ snapshot: Snapshot) {
        guard snapshot != lastSaved else {
            pending = nil
            task?.cancel()
            task = nil
            return
        }
        pending = snapshot
        task?.cancel()
        let delay = self.delay, wait = self.wait
        task = Task { @MainActor [weak self] in
            try? await wait(delay)
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    public func flush() async {
        task?.cancel()
        task = nil
        guard let snapshot = pending, snapshot != lastSaved else {
            pending = nil
            return
        }
        lastSaved = snapshot
        pending = nil
        await save(snapshot)
    }

    public func reset() {
        lastSaved = nil
        pending = nil
        task?.cancel()
        task = nil
    }
}

/// Shared Home glance rules so live display and saved snapshots never disagree (HOME-17).
public enum HomeGlanceNormalization {
    /// A populated Mail or Messages inbox with zero unread items is NOT quiet/first-use.
    public static func conversation(_ glance: ModuleGlance?, isReady: Bool, hasRows: Bool) -> ModuleGlance? {
        guard let glance else { return nil }
        if isReady && glance.isQuiet && hasRows {
            return ModuleGlance(lines: glance.lines, lineTargets: glance.lineTargets)
        }
        return glance
    }
}
