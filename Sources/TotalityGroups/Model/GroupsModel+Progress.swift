import Foundation
import TotalityCore

/// What the progress box shows of a group's uploads. It reads the same state as the card in Docs, so the numbers match,
/// and its buttons are the card's.
extension GroupsModel {
    struct FolderReport: Equatable {
        let id: UUID
        var done: Int
        var state: ProgressJob.State
        var doc: String?
        var needsAppOpen: Bool
        var canPause: Bool
    }

    struct FileReport: Equatable {
        let id: UUID
        var percent: Int
        var waiting: Bool
    }

    private static func folderKey(_ room: String) -> String { "group-folder-\(room)" }
    private static func fileKey(_ room: String) -> String { "group-file-\(room)" }

    func reportFolderUploads() {
        guard !closed, !reportsStopped else { return }
        for room in Set(folderUploads.keys).union(folderReports.keys) { reportFolder(room) }
    }

    func reportFolder(_ room: String) {
        guard !closed, !reportsStopped else { return }
        let key = Self.folderKey(room)
        guard let folder = folderUploads[room] else {
            guard let last = folderReports.removeValue(forKey: room), let job = jobs.id(for: key),
                  jobs.job(job)?.isOver == false else { return }
            if !cancelledFolderIDs.contains(last.id) {
                if let total = jobs.job(job).flatMap({ if case .items(_, let total) = $0.amount { total } else { nil } }) {
                    jobs.report(job, .items(done: total, total: total))
                }
                jobs.finish(job)
            } else if !cancellingFromBox {
                jobs.end(job)
            }
            return
        }
        let state: ProgressJob.State
        if folder.isPaused {
            state = .paused
        } else if folder.isRunning {
            state = folder.isWaiting ? .waiting : .running
        } else {
            let left = folder.total - folder.done
            state = .failed(title: left == 1 ? "1 file didn’t go" : "\(left.formatted()) files didn’t go",
                            detail: "\(folder.done.formatted()) are in")
        }
        let carriesOn = continuedFolders.contains(folder.id)
        let report = FolderReport(id: folder.id, done: folder.done, state: state, doc: folder.room,
                                  needsAppOpen: !carriesOn, canPause: folder.isRunning)
        let last = folderReports[room]
        var job = last?.id == folder.id ? jobs.id(for: key) : nil
        if job != nil, last == report, jobs.job(job!)?.state == state { return }
        if job == nil {
            // One that has already stopped says so on its own card.
            guard folder.isRunning || folder.isPaused else { return }
            let name = group(room)?.name
            job = jobs.start(ProgressJob(module: .groups, name: folder.name, icon: "folder",
                                         destination: name.map { "To \($0)" } ?? "To a group", key: key,
                                         amount: .items(done: folder.done, total: folder.total)))
        }
        guard let job else { return }
        folderReports[room] = report
        jobs.replace(folderControls(room, folder: folder), of: job)
        jobs.update(job, item: folder.room ?? room, needsAppOpen: !carriesOn)
        jobs.report(job, .items(done: folder.done, total: folder.total))
        jobs.set(job, state)
    }

    private func folderControls(_ room: String, folder: GroupFolderUpload) -> ProgressControls {
        var controls = ProgressControls()
        // While it's pausing, what's on its way is finishing, and there's nothing to press.
        if folder.isRunning, !folder.isPaused {
            controls.pause = { [weak self] in
                guard let self, let group = group(room) else { return }
                pauseFolder(in: group)
            }
        }
        let again: @MainActor () -> Void = { [weak self] in
            guard let self, let group = group(room) else { return }
            retryFolder(in: group)
            // Refused, so the box says how it really stands.
            folderReports[room]?.state = .running
            reportFolder(room)
        }
        if !folder.isRunning {
            if folder.isPaused { controls.resume = again } else { controls.retry = again }
        }
        controls.cancel = { [weak self] () -> String in
            guard let self, let group = group(room), let now = folderUploads[room] else { return "" }
            let said = now.done > 0 ? "\(now.done.formatted()) of \(now.total.formatted()) are in. The rest weren’t sent."
                : now.sent.isEmpty ? "Nothing was added." : "Stopped. What was on its way may still arrive."
            cancellingFromBox = true
            defer { cancellingFromBox = false }
            stopFolder(in: group)
            return said
        }
        return controls
    }

    func reportFileUploads() {
        guard !closed, !reportsStopped else { return }
        for room in Set(docUploadState.keys).union(fileReports.keys) { reportFile(room) }
    }

    func reportFile(_ room: String) {
        guard !closed, !reportsStopped else { return }
        let key = Self.fileKey(room)
        switch docUploadState[room] {
        case nil:
            // Gone without finishing: cancelled, dismissed, or waiting as a row in Docs.
            guard fileReports.removeValue(forKey: room) != nil, !cancellingFromBox, let job = jobs.id(for: key),
                  jobs.job(job)?.isOver == false else { return }
            jobs.end(job)
        case .uploading(let id, let filename, let progress):
            let percent = Int((min(max(progress, 0), 1) * 100).rounded())
            var job = fileReports[room]?.id == id ? jobs.id(for: key) : nil
            let waiting = waitingFiles.contains(id)
            let report = FileReport(id: id, percent: percent, waiting: waiting)
            if job != nil, fileReports[room] == report { return }
            if job == nil {
                let name = group(room)?.name
                job = jobs.start(ProgressJob(module: .groups, name: filename, icon: "doc",
                                             destination: name.map { "To \($0)" } ?? "To a group", key: key,
                                             item: room))
            }
            guard let job else { return }
            fileReports[room] = report
            var controls = ProgressControls()
            // As on the card: nothing to stop once it's all up.
            if percent < 100 || waiting, docUploadTasks[room] != nil {
                controls.cancel = { [weak self] () -> String in
                    guard let self, let group = group(room) else { return "" }
                    cancellingFromBox = true
                    defer { cancellingFromBox = false }
                    cancelUpload(in: group)
                    return "Not uploaded. The original is still on your phone."
                }
            }
            jobs.replace(controls, of: job)
            jobs.report(job, .share(Double(percent) / 100))
            jobs.set(job, waiting ? .waiting : .running)
        case .failed:
            guard fileReports[room] != nil, let job = jobs.id(for: key), jobs.job(job)?.isOver == false else { return }
            var controls = ProgressControls()
            controls.retry = { [weak self] in
                guard let self, let group = group(room) else { return }
                startRetryUpload(in: group)
                let task = docUploadTasks[room]
                // One that couldn't even start leaves the failure as it was.
                Task { [weak self] in
                    _ = await task?.value
                    self?.reportFile(room)
                }
            }
            jobs.replace(controls, of: job)
            jobs.set(job, .failed(title: "Didn’t upload", detail: "Still on your phone"))
        }
    }

    func finishFileReport(_ room: String, doc: String) {
        guard !closed, !reportsStopped, fileReports.removeValue(forKey: room) != nil,
              let job = jobs.id(for: Self.fileKey(room)) else { return }
        jobs.update(job, item: doc)
        jobs.finish(job)
    }

    /// Totality is done with this model, and nothing it started may go on showing.
    func endUploadReports() {
        for room in folderReports.keys { if let job = jobs.id(for: Self.folderKey(room)) { jobs.end(job) } }
        for room in fileReports.keys { if let job = jobs.id(for: Self.fileKey(room)) { jobs.end(job) } }
        folderReports = [:]
        fileReports = [:]
    }
}
