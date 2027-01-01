import Foundation

/// Holds the launch screen until each Home tile has its first content, but never past `cap`. The jobs
/// keep running after the cap; a tile then shows what it has, or its own loading or empty state.
public enum FirstContent {
    public static func shouldImport(afterSignIn: Bool, hasCopies: Bool) -> Bool {
        afterSignIn && !hasCopies
    }

    /// Only a new sign-in on an empty device waits for the first download.
    @MainActor
    public static func start(_ jobs: [@MainActor () async -> Void], importing: Bool, cap: Duration) async {
        if importing {
            await wait(for: jobs, cap: cap)
        } else {
            for job in jobs { Task { @MainActor in await job() } }
        }
    }

    /// Production launch orchestration (HOME-17 / Closing item 28):
    /// waits ONLY for `readSnapshot()`, reveals Home immediately on returning opens (never waiting on any
    /// module load), runs deferred account/sync setup on BOTH branches without starting tile jobs twice,
    /// and waits up to `cap` only for a brand-new sign-in with no saved snapshot.
    @MainActor
    public static func open(
        afterSignIn: Bool,
        readSnapshot: @MainActor () async -> Bool,
        isCurrent: @escaping @MainActor () -> Bool,
        isTurnCurrent: @escaping @MainActor () -> Bool = { true },
        onImporting: @MainActor () -> Void,
        revealHome: @MainActor () -> Void,
        makeTileJobs: @MainActor () -> [@MainActor () async -> Void],
        runAccountSetup: @escaping @MainActor (_ startJobs: Bool) async -> Void,
        onBackgroundSetup: @MainActor (Task<Void, Never>) -> Void = { _ in },
        cap: Duration
    ) async {
        let hasSnapshot = await readSnapshot()
        guard isCurrent() else {
            // A same-turn sign-out or session swap still ends launch so the overlay never sticks (Closing 32).
            if isTurnCurrent() { revealHome() }
            return
        }
        if shouldImport(afterSignIn: afterSignIn, hasCopies: hasSnapshot) {
            onImporting()
            let jobs = makeTileJobs()
            await wait(for: jobs, cap: cap)
            if isCurrent() || isTurnCurrent() { revealHome() }
            guard isCurrent() else { return }
            await runAccountSetup(false)
        } else {
            revealHome()
            let task = Task { @MainActor in
                guard isCurrent() else { return }
                await runAccountSetup(true)
            }
            onBackgroundSetup(task)
        }
    }

    @MainActor
    public static func wait(for jobs: [@MainActor () async -> Void], cap: Duration) async {
        guard !jobs.isEmpty else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var finished = false
            var remaining = jobs.count
            func finish() {
                guard !finished else { return }
                finished = true
                done.resume()
            }
            for job in jobs {
                Task { @MainActor in
                    await job()
                    remaining -= 1
                    if remaining == 0 { finish() }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: cap)
                finish()
            }
        }
    }
}
