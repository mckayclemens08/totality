import SwiftUI
import TotalityCore

/// Where a page's marks are kept, and what may be done with them.
struct MarkSource {
    /// Which doc.
    var key: String
    /// Changes when marks arrive from somewhere else.
    var arrived: [UUID] = []
    var load: @MainActor () async -> [ReaderMarks.Version]
    var change: @MainActor (@escaping MarkingSession.Change) async -> [ReaderMarks.Version]?
    var addToTasks: (@MainActor (String) -> Void)? = nil
    var cannot: @MainActor () -> Void
    /// Who made a mark. Nil for a private doc, where it's always the person reading.
    var who: (@MainActor (ReaderMarks.Version) -> String)? = nil
    var author: (@MainActor (ReaderMarks.Version) -> MarkAuthor)? = nil
    var mayRemove: @MainActor (ReaderMarks.Version) -> Bool = { _ in true }

    @MainActor static func own(_ item: ReaderItem, _ model: ReaderModel) -> MarkSource {
        let id: UUID = item.id
        var tasks: (@MainActor (String) -> Void)? = nil
        if model.taskMaker != nil {
            tasks = { (quote: String) in model.addToTasks(item, quote: quote) }
        }
        let load: @MainActor () async -> [ReaderMarks.Version] = { await model.marks(of: id) }
        let change: @MainActor (@escaping MarkingSession.Change) async -> [ReaderMarks.Version]? = { await model.changeMarks(of: id, $0) }
        let cannot: @MainActor () -> Void = { model.notice = "These words can’t be marked." }
        return MarkSource(key: id.uuidString, load: load, change: change, addToTasks: tasks, cannot: cannot)
    }
}

/// The marks on a doc other people have too: the room's, which everyone in it reads, and the person's own,
/// which only they do.
struct RoomMarkShelf {
    var docID: UUID
    var room: [RoomMark]
    var own: String?
    var level: Int
    /// Nil where this person can't post: their marks stay their own.
    var post: (@MainActor (String) async throws -> Void)?
    var privateMarks: @MainActor () async -> [ReaderMarks.Version]
    var changePrivate: @MainActor (@escaping MarkingSession.Change) async -> [ReaderMarks.Version]?
    var failed: @MainActor (String) -> Void

    func isMine(_ mark: RoomMark) -> Bool { mark.author.lowercased() == own?.lowercased() }

    func versions(_ private_: [ReaderMarks.Version]) -> [ReaderMarks.Version] {
        let there = Set(room.map(\.mark.id))
        let shared = room.map { ReaderMarks.Version(revision: $0.mark.id, mark: $0.mark, erased: false, replaced: []) }
        return (shared + private_.filter { !there.contains($0.mark.id) })
            .sorted { ($0.mark.made, $0.revision.uuidString) < ($1.mark.made, $1.revision.uuidString) }
    }

    func author(_ version: ReaderMarks.Version) -> MarkAuthor {
        guard let found = room.first(where: { $0.mark.id == version.mark.id }), !isMine(found) else { return .mine }
        return .person(found.author)
    }

    func who(_ version: ReaderMarks.Version) -> String {
        guard let found = room.first(where: { $0.mark.id == version.mark.id }) else { return "You · just me" }
        let name = isMine(found) ? "You" : found.author
        return found.isCopy ? "\(name) · copied by the owner" : name
    }

    func mayRemove(_ version: ReaderMarks.Version) -> Bool {
        guard let found = room.first(where: { $0.mark.id == version.mark.id }) else { return true }
        return post != nil && (isMine(found) || level >= RoomMarkList.removerLevel)
    }

    /// Makes one change, as a page of marks would make it, and says what's there afterwards.
    @MainActor
    mutating func apply(_ change: MarkingSession.Change) async -> [ReaderMarks.Version]? {
        let mine = await privateMarks()
        let before = versions(mine)
        var after = ReaderMarks(item: docID)
        for version in before { after.add(version.mark, as: version.revision) }
        change(&after)
        let now = after.shown
        let added = now.map(\.mark).filter { mark in !before.contains { $0.mark.id == mark.id } }
        let gone = before.filter { old in !now.contains { $0.mark.id == old.mark.id } }
        var kept = mine
        do {
            for mark in added {
                if level >= 25, let post, let own {
                    try await post(RoomMarkPost.adding(mark, to: docID))
                    room.append(RoomMark(mark: mark, author: own))
                } else {
                    guard let saved = await changePrivate({ _ = $0.add(mark, as: mark.id) }) else { return nil }
                    kept = saved
                }
            }
            for version in gone {
                if room.contains(where: { $0.mark.id == version.mark.id }) {
                    guard mayRemove(version), let post else { return nil }
                    try await post(RoomMarkPost.removing(version.mark.id, from: docID))
                    room.removeAll { $0.mark.id == version.mark.id }
                } else {
                    guard let saved = await changePrivate({ marks in
                        for old in marks.shown where old.mark.id == version.mark.id { _ = marks.replace(old.revision, erased: true) }
                    }) else { return nil }
                    kept = saved
                }
            }
        } catch {
            failed((error as? SharedRoomError)?.message ?? "That mark couldn’t be saved. Try again.")
            return nil
        }
        return versions(kept)
    }
}

extension ReaderModel {
    /// The marks a doc takes along when it's moved to where others read it.
    func movingMarks(of item: UUID) async -> [ReaderMark] {
        await marks(of: item).map(\.mark).filter { $0.anchor != nil && ($0.kind == .highlight || $0.kind == .comment) }
    }

    /// Keeps them to the person, under the doc's new name.
    func keepPrivately(_ marks: [ReaderMark], on doc: UUID) async {
        guard !marks.isEmpty else { return }
        _ = await changeMarks(of: doc) { kept in
            for mark in marks where !kept.shown.contains(where: { $0.mark.id == mark.id }) { kept.add(mark, as: mark.id) }
        }
    }
}
