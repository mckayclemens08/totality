import CryptoKit
import Foundation
import TotalityCore

/// What the person's originals have that a group doc doesn't. Only they ever see it.
public struct GroupRefresh: Equatable, Sendable {
    public struct Changed: Equatable, Sendable {
        public let place: UUID
        public let item: ReaderAttachment
        public let name: String
        public let folder: [String]
        /// The file there now.
        public let expected: UUID
        /// Who put it there, when that wasn't this person.
        public let newerBy: String?
    }
    public struct New: Equatable, Sendable {
        public let item: ReaderAttachment
        public let folder: [String]
    }
    public struct Gone: Equatable, Sendable {
        public let place: UUID
        public let name: String
    }

    public let room: String
    public let folder: ReaderPlace?
    public let isDrive: Bool
    public var changed: [Changed] = []
    public var new: [New] = []
    public var gone: [Gone] = []

    /// The same, about one file.
    func only(_ place: UUID?) -> GroupRefresh {
        var plan = self
        plan.changed = changed.filter { $0.place == place }
        plan.gone = gone.filter { $0.place == place }
        plan.new = []
        return plan
    }

    public var isUpToDate: Bool { changed.isEmpty && new.isEmpty && gone.isEmpty }
    public var from: String { isDrive ? "Google Drive" : "your Reader" }
    public var counts: String {
        [(changed.count, "changed"), (new.count, "new"), (gone.count, "gone")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }
}

extension GroupsModel {
    /// Read a piece at a time and off the main thread.
    nonisolated static func contentHash(of file: URL) async -> String? {
        await Task.detached(priority: .utility) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            var hash = SHA256()
            do {
                while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty { hash.update(data: piece) }
            } catch { return nil }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    nonisolated static func words(_ result: GroupFileReplaced) -> String {
        switch result {
        case .replaced: "updated"
        case .newer(let by): "@\(by) put in a newer one"
        case .notAllowed: "you can’t edit it now"
        case .gone: "it’s no longer in the doc"
        case .failed(let why): why
        }
    }

    // MARK: Remembering

    /// Where these came from, kept for this person only. Failing to keep it never fails the upload.
    func recordOrigins(_ files: [(GroupFolder.File, GroupDocAttachment)], room: String, for id: UUID, in group: Group) async {
        guard let origins, let upload = folderUploads[group.room], upload.id == id else { return }
        var origin = GroupOrigin(doc: room, folder: upload.source)
        for (file, attachment) in files {
            guard let item = file.item, let mark = upload.marks[file.id] else { continue }
            origin.files[file.replaces?.place ?? attachment.id] = .init(
                item: item.id, stamp: mark.stamp, hash: mark.hash, sent: [attachment.id], isDrive: item.revision != nil, at: Date()
            )
        }
        if !origin.files.isEmpty { try? await origins.keepGroupOrigin(origin) }
    }

    func recordOrigin(_ item: ReaderAttachment, mark: GroupFolder.Mark, room: String, in shown: Group) async {
        guard let origins, let doc = group(shown.room)?.docs.first(where: { $0.room == room }),
              let now = await currentFile(nil, in: doc, group: group(shown.room) ?? shown) else { return }
        try? await origins.keepGroupOrigin(GroupOrigin(doc: room, files: [now.place: .init(
            item: item.id, stamp: mark.stamp, hash: mark.hash, sent: [now.attachment.id], isDrive: item.revision != nil, at: Date()
        )]))
    }

    /// The person says which file this is, for one added before that was remembered.
    public func pickOriginal(_ item: ReaderAttachment, for doc: GroupDoc, place: UUID?, group: Group) async {
        guard let origins, let now = await currentFile(place, in: doc, group: group) else { return }
        let author = await fileVersions(now.place, in: doc, group: group).last?.author
        let mine = author?.lowercased() == ownUsername?.lowercased()
        try? await origins.keepGroupOrigin(GroupOrigin(doc: doc.room, files: [now.place: .init(
            item: item.id, stamp: "", hash: nil, sent: mine ? [now.attachment.id] : [], isDrive: item.revision != nil, at: Date()
        )]))
    }

    /// The same for a whole folder: files are matched by name and the folders they're in.
    public func pickOriginalFolder(_ folder: ReaderPlace, for doc: GroupDoc, group: Group) async {
        guard let origins, let source = readerAttachments, let host = docHosts[.reader],
              let state = try? await readDoc(doc, in: group),
              let found = try? await GroupFolder.reading(folder, from: source) else { return }
        var origin = GroupOrigin(doc: doc.room, folder: folder)
        var byName: [[String]: ReaderAttachment] = [:]
        for file in found.files {
            byName[GroupDocAttachment.shownFolder(file.folder) + [file.name.replacingOccurrences(of: "/", with: "-")]] = file.item
        }
        for file in host.files(room: doc.room, replay: state.replay) ?? [] {
            guard let item = byName[GroupDocAttachment.shownFolder(file.attachment.folder) + [file.attachment.filename]] else { continue }
            let author = host.versions(of: file.id, room: doc.room, replay: state.replay).last?.author
            let mine = author?.lowercased() == ownUsername?.lowercased()
            origin.files[file.id] = .init(
                item: item.id, stamp: "", hash: nil, sent: mine ? [file.attachment.id] : [], isDrive: item.revision != nil, at: Date()
            )
        }
        if !origin.files.isEmpty { try? await origins.keepGroupOrigin(origin) }
    }

    // MARK: Looking

    /// Nil when nothing is remembered for this doc, or the originals can't be reached just now. No file is read unless
    /// its date or size differs.
    public func originalChanges(_ room: String, in shown: Group) async -> GroupRefresh? {
        let live = group(shown.room) ?? shown
        guard let origins, let source = readerAttachments, let host = docHosts[.reader],
              let origin = await origins.groupOrigin(room), !origin.files.isEmpty,
              let doc = live.docs.first(where: { $0.room == room }), let state = try? await readDoc(doc, in: live) else { return nil }
        var inDoc: [UUID: GroupDocAttachment] = [:]
        if origin.folder == nil {
            for place in origin.files.keys {
                inDoc[place] = host.currentFile(place, room: room, replay: state.replay)?.attachment
            }
        } else {
            for file in host.files(room: room, replay: state.replay) ?? [] { inDoc[file.id] = file.attachment }
        }

        var originals: [UUID: (item: ReaderAttachment, folder: [String])] = [:], order: [UUID] = []
        do {
            if let folder = origin.folder {
                do {
                    for file in try await GroupFolder.reading(folder, from: source).files {
                        guard let item = file.item else { continue }
                        originals[item.id] = (item, file.folder)
                        order.append(item.id)
                    }
                } catch GroupFolder.Problem.empty {}
            } else {
                for from in origin.files.values {
                    guard let item = try await source.original(from.item) else { continue }
                    originals[item.id] = (item, [])
                    order.append(item.id)
                }
            }
            let stamps = try await source.stamps(of: order.compactMap { originals[$0]?.item })
            let plan = GroupUpdatePlan(origin: origin, inDoc: Set(inDoc.keys), originals: order.map { .init(item: $0, stamp: stamps[$0] ?? "") })
            var result = GroupRefresh(room: room, folder: origin.folder, isDrive: origin.files.values.contains { $0.isDrive })
            for place in plan.touched {
                guard var from = origin.files[place], let now = inDoc[place], let original = originals[from.item] else { continue }
                if let hash = from.hash, original.item.revision == nil, let copy = try? await source.copy(original.item) {
                    let same = await Self.contentHash(of: copy) == hash
                    ReaderCopies.remove(copy)
                    if same {
                        // Only touched: its new date is remembered, so it isn't read again.
                        from.stamp = stamps[from.item] ?? from.stamp
                        from.at = Date()
                        try? await origins.keepGroupOrigin(GroupOrigin(doc: room, folder: origin.folder, files: [place: from]))
                        continue
                    }
                }
                let newer = from.sent.contains(now.id) ? nil : host.versions(of: place, room: room, replay: state.replay).last?.author
                result.changed.append(.init(place: place, item: original.item, name: now.filename, folder: now.folder ?? [], expected: now.id, newerBy: newer))
            }
            if origin.folder != nil {
                result.new = plan.new.compactMap { originals[$0].map { .init(item: $0.item, folder: $0.folder) } }
            }
            result.gone = plan.gone.compactMap { place in inDoc[place].map { .init(place: place, name: $0.filename) } }
            return result
        } catch {
            return nil
        }
    }

    // MARK: Updating

    /// The rows that go with what's gone. In a folder only rows that name a gone file: one without a file is what
    /// someone wrote in it, and taking that out on its own would close the folder for everyone.
    static func rowsLeaving(_ plan: GroupRefresh, from rows: [GroupDocRowItem]) -> [GroupDocRowItem] {
        let gone = Set(plan.gone.map(\.place))
        guard !gone.isEmpty else { return [] }
        return rows.filter { row in
            guard row.doc.room == plan.room else { return false }
            guard let file = row.file else { return plan.folder == nil }
            return gone.contains(file)
        }
    }

    /// Sends the changed and new files through the folder upload, with its progress, pause, cancel and resume. Nil when
    /// it's on its way, else why not.
    public func startUpdate(
        _ plan: GroupRefresh, titled title: String, leaving: Set<UUID> = [], removingGone: Bool = false, in shown: Group
    ) async -> String? {
        let group = group(shown.room) ?? shown
        guard !closed, let source = readerAttachments, let doc = group.docs.first(where: { $0.room == plan.room }) else { return "Try again." }
        guard docUploadState[group.room] == nil, folderUploads[group.room] == nil else { return "Another upload is still going. Try again when it’s done." }
        guard let level = await freshDocLevel(doc, group: group), level >= 50 else { return "You can’t edit this doc." }
        var files = plan.changed.filter { !leaving.contains($0.item.id) }.map { change in
            GroupFolder.File(item: change.item, replaces: .init(place: change.place, expected: change.expected),
                             name: change.name, folder: change.folder) { try await source.copy(change.item) }
        }
        var last = 0.0
        if case .ready(let rows) = docsLoadState[group.room] { last = rows.filter { $0.doc.room == plan.room }.map(\.place).max() ?? 0 }
        for added in plan.new where !leaving.contains(added.item.id) {
            last += 1
            files.append(GroupFolder.File(item: added.item, place: last, name: added.item.filename, folder: added.folder) {
                try await source.copy(added.item)
            })
        }
        if removingGone, case .ready(let rows) = docsLoadState[group.room] {
            let leaving = Self.rowsLeaving(plan, from: rows)
            if let first = leaving.first, let why = removeDocs(leaving, titled: first.title, canUndo: true, in: group) { return why }
        }
        guard !files.isEmpty else { return nil }
        var upload = GroupFolderUpload(id: UUID(), name: title, total: files.count, left: files)
        upload.room = plan.room
        upload.isUpdate = true
        upload.source = plan.folder
        cancelledFolderIDs.remove(upload.id)
        folderUploads[group.room] = upload
        startFolder(upload.id, in: group)
        return nil
    }
}
