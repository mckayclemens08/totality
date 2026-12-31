import Foundation
import TotalityCore

/// What happened when one file's contents were to be replaced.
public enum GroupFileReplaced: Equatable, Sendable {
    case replaced(GroupDocAttachment)
    /// Someone put another one there since the one this was meant to replace. Nothing changed.
    case newer(by: String)
    /// This person may no longer edit the doc. Nothing changed.
    case notAllowed
    /// The file isn't in the doc any more. Nothing changed.
    case gone
    case failed(String)
}

/// A group doc's file kept up to date (GRP-32). A file is always the old one or the new one: the new one is sealed and
/// sent first, under a key of its own, and a single post then changes which of the two the doc names.
extension GroupsModel {
    /// The file at a place in a doc (nil for a doc that is one file), read now.
    public func currentFile(_ place: UUID?, in doc: GroupDoc, group: Group) async -> (place: UUID, attachment: GroupDocAttachment)? {
        guard let host = docHosts[.reader], let state = try? await readDoc(doc, in: group) else { return nil }
        return host.currentFile(place, room: doc.room, replay: state.replay)
    }

    /// Oldest first.
    public func fileVersions(_ place: UUID, in doc: GroupDoc, group: Group) async -> [GroupFileVersion] {
        guard let host = docHosts[.reader], let state = try? await readDoc(doc, in: group) else { return [] }
        return host.versions(of: place, room: doc.room, replay: state.replay)
    }

    /// Sends `source` and puts it where `place`'s file is. `expected` is the file there that the person saw; if it's
    /// another one by now, nothing changes and they're asked. `source` is left alone.
    public func replaceFile(
        _ place: UUID, in doc: GroupDoc, with source: URL, expected: UUID, group: Group,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async -> GroupFileReplaced {
        // Asked before anything is sent, and again before the post.
        if let refusal = await refusesReplacing(place, in: doc, expected: expected, group: group) { return refusal }
        do {
            let name = source.lastPathComponent
            let draft = try await Task.detached(priority: .userInitiated) {
                try GroupDocAttachmentCrypto.sealFile(source, filename: name)
            }.value
            defer { draft.cleanup() }
            let locations = try await GroupDocAttachmentCrypto.send(draft.sealedFile, progress: { progress?($0) }) {
                try await self.sendPiece($0, progress: $1)
            }
            return await point(draft.attachment(locations: locations), at: place, in: doc, expected: expected, group: group)
        } catch {
            return .failed(Self.describe(error))
        }
    }

    /// Puts an older version back, as a new version. The newer one stays in Versions.
    public func restore(
        _ version: GroupFileVersion, at place: UUID, in doc: GroupDoc, expected: UUID, group: Group
    ) async -> GroupFileReplaced {
        await point(version.attachment, at: place, in: doc, expected: expected, group: group)
    }

    private func refusesReplacing(_ place: UUID, in doc: GroupDoc, expected: UUID, group: Group) async -> GroupFileReplaced? {
        guard let level = await freshDocLevel(doc, group: group), level >= 50 else { return .notAllowed }
        guard let now = await currentFile(place, in: doc, group: group) else { return .gone }
        guard now.attachment.id != expected else { return nil }
        let newest = await fileVersions(place, in: doc, group: group).last
        return .newer(by: newest?.author ?? "")
    }

    /// The one post that changes which file the doc names.
    private func point(
        _ new: GroupDocAttachment, at place: UUID, in doc: GroupDoc, expected: UUID, group: Group
    ) async -> GroupFileReplaced {
        // Already there, when an answer was lost and this is another try.
        if let now = await currentFile(place, in: doc, group: group), now.attachment.keyData == new.keyData { return .replaced(now.attachment) }
        if let refusal = await refusesReplacing(place, in: doc, expected: expected, group: group) { return refusal }
        do {
            guard let host = docHosts[.reader] else { return .failed("Reader isn’t ready right now.") }
            let state = try await readDoc(doc, in: group)
            for post in try host.payloads(replacing: place, with: new, room: doc.room, replay: state.replay) {
                try await postDocMutation(post, in: doc, group: group)
            }
        } catch {
            if case .notAllowed = error as? SharedRoomError { return .notAllowed }
            return .failed(Self.describe(error))
        }
        await loadChangedDocs(added: nil, in: group)
        return .replaced(await currentFile(place, in: doc, group: group)?.attachment ?? new)
    }
}
