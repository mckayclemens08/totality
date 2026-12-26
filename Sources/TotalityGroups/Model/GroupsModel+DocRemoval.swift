import Foundation
import TotalityCore

/// Docs, files or a folder on their way out of a group.
struct GroupDocRemoval: Identifiable, Equatable, Sendable {
    let id = UUID()
    let title: String
    let total: Int
    /// What the list still has to lose, or gets back if it's undone or doesn't work.
    var left: [GroupDocRowItem]
    /// Until when it can be undone. Nil once it's being done, or when it was asked about first.
    var until: Date?
    /// Why it's waiting for Try again.
    var problem: String?

    var isRunning: Bool { until == nil && problem == nil }
    var done: Int { total - left.count }
}

extension GroupsModel {
    /// The owner and admins, unless the doc itself gives them less.
    static func canRemove(_ row: GroupDocRowItem) -> Bool {
        row.accessLevel >= GroupRole.admin.rawValue && row.problem == nil && !row.canRetryIncomplete
            // Closing it would take a folder's files with it.
            && (row.file != nil || row.folderName == nil)
    }

    /// The group's rows without what's being removed.
    func shownRows(_ rows: [GroupDocRowItem], in group: Group) -> [GroupDocRowItem] {
        let going = Set((docRemovals[group.room] ?? []).filter { $0.problem == nil }.flatMap { $0.left.map(\.id) })
        return going.isEmpty ? rows : rows.filter { !going.contains($0.id) }
    }

    /// Takes these out of the group for everyone. One that can be undone waits a few seconds first. Says why not, or nil.
    @discardableResult
    func removeDocs(_ rows: [GroupDocRowItem], titled title: String, canUndo: Bool, in group: Group) -> String? {
        let rows = rows.filter(Self.canRemove)
        guard !closed, !rows.isEmpty else { return SharedRoomError.notAllowed.message }
        if let folder = folderUploads[group.room], folder.isRunning, let top = GroupDocAttachment.shownFolder([folder.name]).first,
           rows.contains(where: { $0.doc.room == folder.room || $0.preview.folder.first == top }) {
            return "\(folder.name) is still being added. Stop it first, or wait until it’s done."
        }
        // One bar, so an earlier one goes now.
        for index in (docRemovals[group.room] ?? []).indices { docRemovals[group.room]?[index].until = nil }
        let removal = GroupDocRemoval(title: title, total: rows.count, left: rows, until: canUndo ? Date(timeIntervalSinceNow: docRemovalWait) : nil)
        docRemovals[group.room, default: []].append(removal)
        startRemoval(removal.id, in: group)
        return nil
    }

    func undoRemoval(_ id: UUID, in group: Group) {
        guard removal(id, in: group)?.until != nil else { return }
        endRemoval(id, in: group)
    }

    func retryRemoval(_ id: UUID, in group: Group) {
        guard removal(id, in: group)?.problem != nil else { return }
        change(id, in: group) { $0.problem = nil }
        startRemoval(id, in: group)
    }

    /// Gives up on what's left of one that didn't work.
    func endRemoval(_ id: UUID, in group: Group) {
        docRemovals[group.room]?.removeAll { $0.id == id }
        if docRemovals[group.room]?.isEmpty == true { docRemovals[group.room] = nil }
    }

    private func removal(_ id: UUID, in group: Group) -> GroupDocRemoval? { docRemovals[group.room]?.first { $0.id == id } }

    private func change(_ id: UUID, in group: Group, _ change: (inout GroupDocRemoval) -> Void) {
        guard let index = docRemovals[group.room]?.firstIndex(where: { $0.id == id }) else { return }
        change(&docRemovals[group.room]![index])
    }

    private func startRemoval(_ id: UUID, in group: Group) {
        let before = docRemovalTasks[group.room]
        docRemovalTasks[group.room] = Task { [weak self] in
            while let until = self?.removal(id, in: group)?.until, until > .now, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            self?.change(id, in: group) { $0.until = nil }
            // One at a time, so two never change the same folder at once.
            await before?.value
            await self?.carryOutRemoval(id, in: group)
        }
    }

    private func carryOutRemoval(_ id: UUID, in group: Group) async {
        guard let start = removal(id, in: group), start.isRunning else { return }
        var rooms: [String] = []
        for row in start.left where !rooms.contains(row.doc.room) { rooms.append(row.doc.room) }
        for (index, room) in rooms.enumerated() {
            // The first was asked for before Totality was left, and leaving waits for it.
            if index > 0 { await waitToBeInFront() }
            guard !closed, !Task.isCancelled, let now = removal(id, in: group) else { return }
            let rows = now.left.filter { $0.doc.room == room }
            var problem: String?
            for attempt in 1... {
                let left = timesLeft
                do {
                    folderSteps += 1
                    defer { folderSteps -= 1 }
                    try await remove(rows, from: rows[0].doc, in: self.group(group.room) ?? group)
                    problem = nil
                    break
                } catch {
                    problem = Self.describe(error)
                    if case .notAllowed = error as? SharedRoomError { problem = "You can’t remove this any more." }
                    // Being left partway says nothing about the doc. Doing it twice comes to the same.
                    guard left != timesLeft, attempt < 5 else { break }
                }
                await waitToBeInFront()
            }
            guard !closed else { return }
            if let problem { return change(id, in: group) { $0.problem = problem } }
            let gone = Set(rows.map(\.id))
            if case .ready(let listed) = docsLoadState[group.room] {
                docRowChanges[room, default: 0] += 1
                // Read again with the next change, so what someone else did meanwhile isn't missed.
                docChangesRead[room] = nil
                let left = listed.filter { !gone.contains($0.id) }
                docsLoadState[group.room] = left.isEmpty ? .empty : .ready(left)
            }
            change(id, in: group) { $0.left.removeAll { gone.contains($0.id) } }
        }
        endRemoval(id, in: group)
        await loadChangedDocs(in: self.group(group.room) ?? group)
    }

    /// Takes a folder's files out of its doc, or closes a doc that's something else. A folder's doc is never closed, even
    /// when it's empty, so what someone else adds to it meanwhile is never lost. An empty one isn't listed.
    private func remove(_ rows: [GroupDocRowItem], from doc: GroupDoc, in group: Group) async throws {
        try checkNotCopying(group)
        // Not in the group any more, which is what was asked for.
        guard group.listingIncomplete || group.docs.contains(where: { $0.room == doc.room }) else { return }
        let state = try await readDoc(doc, in: group)
        guard !state.isClosed else { return }
        let files = rows.compactMap(\.file)
        guard !files.isEmpty else {
            return try await postDocMutation(Self.closeBody, in: doc, group: group, atLeast: GroupRole.admin.rawValue)
        }
        guard let host = doc.docKind.flatMap({ docHosts[$0] }) else { throw SharedRoomError.failed("Reader isn’t ready right now.") }
        for post in try host.payloads(removing: files, room: doc.room, replay: state.replay) {
            try await postDocMutation(post, in: doc, group: group, atLeast: GroupRole.admin.rawValue)
        }
    }

    /// Every kind of doc closes the same way: `GroupDocReplay` takes it from an admin or above.
    static let closeBody = #"{"kind":"close","v":1}"#

    /// Who took this doc, or one file of it, out of the group. Nil when it's still there or can't be told.
    func remover(of doc: GroupDoc, file: UUID?, in group: Group) async -> String? {
        struct Post: Decodable {
            struct Block: Decodable { var id: UUID; var deleted: Bool? }
            var kind: String
            var blocks: [Block]?
        }
        guard let state = try? await readDoc(doc, in: group) else { return nil }
        for case .post(_, let sender, _, let body) in state.replay.sanitizedHistory.events.reversed() {
            guard let post = try? JSONDecoder().decode(Post.self, from: Data(body.utf8)) else { continue }
            if state.isClosed, post.kind == "close" { return sender }
            if let file, post.kind == "blocks", post.blocks?.contains(where: { $0.id == file && $0.deleted == true }) == true { return sender }
        }
        return nil
    }
}
