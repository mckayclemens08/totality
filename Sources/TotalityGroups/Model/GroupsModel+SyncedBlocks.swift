import Foundation
import TotalityCore

/// Synced blocks for group docs. A block's source is a Reader doc in the same group, so reading or
/// editing it goes through that doc's own access checks, the same ones that open a doc.
extension GroupsModel: SyncedBlockProviding {
    private func groupHolding(_ docRoom: String) -> Group? {
        groups.first { $0.docs.contains { $0.room == docRoom } }
    }

    private func readerDocs(of group: Group) -> [GroupDoc] {
        docs(of: group).filter { $0.docKind == .reader }
    }

    public func syncedBlocks(near docRoom: String) async -> [SyncedBlockInfo] {
        guard let group = groupHolding(docRoom), let host = docHosts[.reader] else { return [] }
        var found: [SyncedBlockInfo] = []
        var uses: [String: [SyncedBlockInfo.Use]] = [:]
        for doc in readerDocs(of: group) {
            // Live access, as opening the doc checks it: closed docs and docs you aren't in are left out.
            guard let opened = try? await openDocState(doc, in: group) else { continue }
            if let content = host.syncedBlock(room: doc.room, replay: opened.state.replay) {
                if !content.deleted {
                    found.append(SyncedBlockInfo(room: doc.room, name: content.name, text: content.text, state: .ready,
                                                 canEdit: opened.accessLevel >= 50, usedIn: []))
                }
                continue
            }
            let title = host.preview(room: doc.room, replay: opened.state.replay).title
            for room in host.referencedSyncedBlocks(room: doc.room, replay: opened.state.replay) {
                uses[room, default: []].append(SyncedBlockInfo.Use(room: doc.room, title: title, audience: audience(doc, in: group)))
            }
        }
        return found.map {
            SyncedBlockInfo(room: $0.room, name: $0.name, text: $0.text, state: .ready, canEdit: $0.canEdit, usedIn: uses[$0.room] ?? [])
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func syncedBlock(_ room: String, near docRoom: String) async -> SyncedBlockInfo {
        guard let group = groupHolding(docRoom), let host = docHosts[.reader],
              let source = readerDocs(of: group).first(where: { $0.room == room }),
              let opened = try? await openDocState(source, in: group),
              let content = host.syncedBlock(room: room, replay: opened.state.replay) else { return .unavailable(room) }
        if content.deleted {
            return SyncedBlockInfo(room: room, name: content.name, text: "", state: .deleted, canEdit: false, usedIn: [])
        }
        return SyncedBlockInfo(room: room, name: content.name, text: content.text, state: .ready,
                               canEdit: opened.accessLevel >= 50, usedIn: [])
    }

    public func syncedBlockUses(_ room: String, near docRoom: String) async -> [SyncedBlockInfo.Use] {
        guard let group = groupHolding(docRoom), let host = docHosts[.reader] else { return [] }
        var uses: [SyncedBlockInfo.Use] = []
        for doc in readerDocs(of: group) where doc.room != room {
            guard let opened = try? await openDocState(doc, in: group),
                  host.referencedSyncedBlocks(room: doc.room, replay: opened.state.replay).contains(room) else { continue }
            uses.append(SyncedBlockInfo.Use(room: doc.room, title: host.preview(room: doc.room, replay: opened.state.replay).title,
                                            audience: audience(doc, in: group)))
        }
        return uses
    }

    public func makeSyncedBlock(name: String, text: String, near docRoom: String) async throws -> String {
        guard let group = groupHolding(docRoom), let host = docHosts[.reader] else { throw SharedRoomError.notAllowed }
        guard canCreateDocs(in: group) else { throw SharedRoomError.failed("Only admins and the owner can make synced blocks.") }
        guard hasAvailablePoolRoom(in: group) else { throw SharedRoomError.failed(Self.poolEmptyMessage) }
        let initial = try host.initialPayloads(syncedBlock: name, text: text)
        guard let room = await createDocImpl(kind: .reader, docID: initial.docID, restricted: false, grants: nil,
                                             initialPayloads: { _ in initial.payloads }, in: group) else {
            throw SharedRoomError.failed(notice ?? "Couldn’t make the block. Try again.")
        }
        scheduleOwnedDocPoolTopUps()
        return room
    }

    public func editSyncedBlock(_ room: String, text: String, near docRoom: String) async throws {
        try await changeSource(room, near: docRoom, text: text, deleted: false)
    }

    public func deleteSyncedBlock(_ room: String, near docRoom: String) async throws {
        try await changeSource(room, near: docRoom, text: nil, deleted: true)
    }

    private func changeSource(_ room: String, near docRoom: String, text: String?, deleted: Bool) async throws {
        guard let group = groupHolding(docRoom), let host = docHosts[.reader],
              let source = readerDocs(of: group).first(where: { $0.room == room }) else { throw SharedRoomError.notAllowed }
        let opened = try await openDocState(source, in: group)
        for payload in try host.syncedBlockEdit(room: room, replay: opened.state.replay, text: text, deleted: deleted) {
            try await postDocMutation(payload, in: source, group: group)
        }
    }

    private func audience(_ doc: GroupDoc, in group: Group) -> String {
        doc.restricted ? "Chosen people" : "\(group.name) members"
    }
}
