import Foundation
import TotalityCore

/// One batch of files on its way into the library, as the progress box shows it. Its counts are the import page's.
@MainActor
final class ImportBox {
    private let jobs: ProgressJobs
    private let id: UUID
    private let count: Int
    private var added = 0
    private var failed = 0
    private var paused = false
    private var cancelled = false
    private var reported: (time: TimeInterval, percent: Int) = (0, -1)

    init(jobs: ProgressJobs, names first: String, count: Int) {
        self.jobs = jobs
        self.count = count
        id = jobs.start(ProgressJob(module: .reader, name: count == 1 ? first : "\(count.formatted()) files",
                                    icon: count == 1 ? "doc" : "square.and.arrow.down", destination: "To your library",
                                    amount: count == 1 ? .share(0) : .items(done: 0, total: count)))
        jobs.replace(controls(), of: id)
    }

    /// Cancelled, or signed out, which takes the job away.
    var isStopped: Bool { cancelled || jobs.job(id) == nil }

    private func controls() -> ProgressControls {
        var controls = ProgressControls()
        // A file on its way finishes, so one file alone has nothing to pause or stop.
        guard count > 1 else { return controls }
        controls.pause = { [weak self] in self?.paused = true }
        controls.resume = { [weak self] in self?.paused = false }
        controls.cancel = { [weak self] () -> String in
            guard let self else { return "" }
            cancelled = true
            paused = false
            return added == 0 ? "Stopped before any were added." : "\(added.formatted()) are in your library. The rest weren’t added."
        }
        return controls
    }

    func waitWhilePaused() async {
        while paused, !isStopped { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// One file's own progress, which only a batch of one shows.
    func share(_ fraction: Double) {
        guard count == 1 else { return }
        let percent = Int(min(max(fraction, 0), 1) * 100)
        guard percent > reported.percent else { return }
        reported.percent = percent
        jobs.report(id, .share(Double(percent) / 100))
    }

    func went(_ isIn: Bool) {
        if isIn { added += 1 } else { failed += 1 }
        guard count > 1 else { return }
        // Small files go faster than the box needs to redraw.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - reported.time >= 0.3 || added + failed == count else { return }
        reported.time = now
        jobs.report(id, .items(done: added, total: count))
    }

    func settle(retry: @escaping @MainActor () -> Void) {
        guard !isStopped else { return }
        guard failed > 0 else { return jobs.finish(id) }
        var controls = ProgressControls()
        let jobs = jobs, id = id
        controls.retry = {
            // The new run shows itself.
            jobs.end(id)
            retry()
        }
        jobs.replace(controls, of: id)
        jobs.set(id, .failed(title: failed == 1 ? "1 file wasn’t added" : "\(failed.formatted()) files weren’t added",
                             detail: added == 0 ? "" : "\(added.formatted()) are in"))
    }
}
