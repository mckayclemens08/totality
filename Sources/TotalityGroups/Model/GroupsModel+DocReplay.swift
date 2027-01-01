import Foundation
import TotalityCore

extension GroupsModel {
    /// An open editor owns its own retries. On a cold start we can send without opening a web view.
    func replayDocDrafts() async {
        #if DEBUG
        if debugDocs { return }
        #endif
        guard !replayingDocs, !closed, let snapshotStore, let host = docHosts[.reader] else { return }
        replayingDocs = true
        defer { replayingDocs = false }
        for draft in await snapshotStore.docDrafts().values {
            guard !closed, !Task.isCancelled else { return }
            guard !editingDocs.contains(draft.room) else { continue }
            guard !unresolvedRooms.contains(draft.group), !stale.contains(draft.group) else { continue }
            do {
                guard let live = group(draft.group), !isSaved(live),
                      let doc = live.docs.first(where: { $0.room == draft.room && $0.docKind == .reader }),
                      !draft.payloads.isEmpty else { throw SharedRoomError.notAllowed }
                let fresh = try await openDocState(doc, in: live)
                guard fresh.accessLevel >= 50, fresh.state.replay.docID == draft.docID else { throw SharedRoomError.notAllowed }
                guard fresh.state.isComplete, !fresh.state.hasUncoveredGap else { continue }
                let sent = Set(fresh.state.replay.sanitizedHistory.events.compactMap { event -> String? in
                    guard case .post(_, let sender, _, let body) = event,
                          sender.lowercased() == ownUsername?.lowercased() else { return nil }
                    return body
                })
                for payload in draft.payloads where !sent.contains(payload) {
                    guard !closed, !editingDocs.contains(draft.room),
                          await snapshotStore.docDrafts()[draft.room]?.id == draft.id else { return }
                    try await postDocMutation(payload, in: doc, group: live)
                }
                try await snapshotStore.finishDraft(draft)
            } catch SharedRoomError.notAllowed {
                guard !closed, !editingDocs.contains(draft.room),
                      await snapshotStore.docDrafts()[draft.room]?.id == draft.id else { continue }
                if await host.keepPrivateCopy(title: draft.title, text: draft.text) {
                    try? await snapshotStore.finishDraft(draft)
                    notice = "Your own copy is in Reader."
                }
            } catch {
                // Keep it sealed until the next successful refresh.
            }
        }
    }
}
