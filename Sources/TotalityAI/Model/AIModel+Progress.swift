import Foundation
import TotalityCore

/// The model's download in the progress box. Bytes are the same share of the same size the page shows.
extension AIModel {
    private static let downloadKey = "ai-model"

    func reportDownload() {
        let job = jobs.id(for: Self.downloadKey).flatMap { jobs.job($0)?.isOver == false ? $0 : nil }
        if closed { return endDownloadReport() }
        switch localModelStatus {
        case .downloading(let progress):
            let percent = Int(min(max(progress, 0), 1) * 100)
            let id: UUID
            if let job, jobs.job(job)?.state == .running {
                guard downloadPercent != percent else { return }
                id = job
            } else {
                #if os(iOS)
                let needsAppOpen = false
                #else
                let needsAppOpen = true
                #endif
                id = job ?? jobs.start(ProgressJob(module: .ai, name: preferredModel.name, icon: "arrow.down.circle",
                                                   destination: "To Ask", key: Self.downloadKey))
                jobs.update(id, item: nil, needsAppOpen: needsAppOpen)
                jobs.replace(downloadControls(), of: id)
                jobs.set(id, .running)
            }
            downloadPercent = percent
            let total = Int(preferredModel.byteCount)
            jobs.report(id, .bytes(done: total / 100 * percent, total: total))
        case .failed(let message):
            guard let job else { return }
            jobs.replace(downloadControls(), of: job)
            jobs.set(job, .failed(title: "Didn’t download", detail: message))
        case .ready:
            if let job, jobs.job(job)?.state == .running { jobs.finish(job) }
        case .notDownloaded:
            // Stopped from the page: what came down is kept, and it can carry on.
            if let job, jobs.job(job)?.state == .running { jobs.set(job, .paused) }
        }
    }

    private func downloadControls() -> ProgressControls {
        var controls = ProgressControls()
        controls.pause = { [weak self] in self?.cancelModelDownload() }
        let again: @MainActor () -> Void = { [weak self] in
            Task { [weak self] in
                await self?.downloadLocalModel()
                // One that couldn't start says how things stand.
                self?.reportDownload()
            }
        }
        controls.resume = again
        controls.retry = again
        controls.cancel = { [weak self] () -> String in
            self?.cancelModelDownload()
            return "Stopped. What came down is kept."
        }
        return controls
    }

    func endDownloadReport() {
        downloadPercent = nil
        if let job = jobs.id(for: Self.downloadKey) { jobs.end(job) }
    }
}
