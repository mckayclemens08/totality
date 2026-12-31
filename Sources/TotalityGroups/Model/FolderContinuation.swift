import Foundation
#if os(iOS)
@preconcurrency import BackgroundTasks
#endif

@MainActor
final class FolderContinuation {
    var report: (GroupFolderUpload) -> Void = { _ in }
    var finish: (Bool) -> Void = { _ in }
}

#if os(iOS)
extension GroupsModel {
    func beginContinuation(_ id: UUID, group: Group) {
        guard #available(iOS 26.0, *), snapshotStore != nil else { return }
        // A registration lives for the process. A retry needs a fresh identifier.
        let identifier = "app.totality.ios.folder." + UUID().uuidString
        let continuation = FolderContinuation()
        let room = group.room
        let scheduler = BGTaskScheduler.shared
        guard scheduler.register(forTaskWithIdentifier: identifier, using: .main, launchHandler: { [weak self, weak continuation] task in
            MainActor.assumeIsolated {
                guard let self, let continuation, self.folderContinuations[id] === continuation,
                      let upload = self.folderUploads[room], upload.id == id,
                      let work = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.continuedFolders.insert(id)
                work.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, self.folderUploads[room]?.id == id else { return }
                        self.endContinuation(id, success: false)
                    }
                }
                continuation.report = { value in
                    work.progress.totalUnitCount = Int64(value.total)
                    work.progress.completedUnitCount = Int64(value.done)
                }
                continuation.finish = { success in work.setTaskCompleted(success: success) }
                continuation.report(upload)
            }
        }) else { return }
        folderContinuations[id] = continuation
        continuation.finish = { _ in scheduler.cancel(taskRequestWithIdentifier: identifier) }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "Adding files", subtitle: "Group Docs")
        request.strategy = .fail
        do { try scheduler.submit(request) }
        catch { folderContinuations[id] = nil }
    }

    func endContinuation(_ id: UUID, success: Bool) {
        continuedFolders.remove(id)
        folderContinuations.removeValue(forKey: id)?.finish(success)
    }
}
#endif
