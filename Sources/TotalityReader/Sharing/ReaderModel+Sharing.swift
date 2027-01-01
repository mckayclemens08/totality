import Foundation
import TotalityCore

extension ReaderModel {
    /// Shares a doc (issue 228): puts it into a new end-to-end encrypted room so everyone collaborates
    /// live in one shared doc, and moves the solo note to Recently Deleted. Returns the room.
    /// `sharingMarks` is only true once the person has said their highlights and notes go too.
    public func share(_ item: ReaderItem, with people: [String: SharedRole], sharingMarks: Bool = false) async -> String? {
        guard let shared, item.kind == .note else { return nil }
        let opened: (item: ReaderItem, text: String, photos: [NotePhoto])
        do {
            opened = try await loadWritingNote(item.id)
        } catch {
            notice = "\(item.displayTitle) couldn't be opened to share."
            return nil
        }
        guard let room = await shared.share(title: opened.item.title, text: opened.text, photos: opened.photos, with: people) else {
            if let message = shared.notice {
                notice = message
                shared.notice = nil
            }
            return nil
        }
        if let docID = shared.doc(room)?.docID {
            var staying = await movingMarks(of: item.id)
            if sharingMarks {
                var failed: [ReaderMark] = []
                for mark in staying {
                    let post = try? RoomMarkPost.adding(mark, to: docID)
                    if let post, await shared.comment(post, in: room) { continue }
                    failed.append(mark)
                }
                staying = failed
                if !failed.isEmpty { notice = "Some marks weren’t shared. They’re still yours on the shared doc." }
            }
            await keepPrivately(staying, on: docID)
        }
        SharedFrom.remember(opened.item.id, for: room, in: sharedFrom)
        await delete(opened.item)
        return room
    }

    /// The private copy a shared doc was made from, while it's still in Recently Deleted. Found by what this
    /// device noted when it shared, or else the doc moved there closest to when the room's first post went,
    /// within ten minutes after it.
    public func privateCopy(of doc: SharedDocState) -> TrashedItem? {
        let notes = trash.filter { $0.item.kind == .note }
        if let id = SharedFrom.item(for: doc.room, in: sharedFrom), let found = notes.first(where: { $0.item.id == id }) {
            return found
        }
        guard let started = doc.started else { return nil }
        return notes
            .filter { $0.deletedAt >= started.addingTimeInterval(-60) && $0.deletedAt <= started.addingTimeInterval(600) }
            .min { abs($0.deletedAt.timeIntervalSince(started)) < abs($1.deletedAt.timeIntervalSince(started)) }
    }

    /// Saves a shared doc's text as a private doc at the top of the Reader.
    @discardableResult
    public func keepPrivateCopy(title: String, text: String) async -> ReaderItem? {
        guard let item = await newNote() else { return nil }
        guard await saveNote(item.id, title: title, body: text) else { return nil }
        return item
    }

    /// The same, with the photos the words show, for a doc still open to this person. Photos that can't be
    /// fetched never stop the words from being kept: the notice says how many are missing.
    @discardableResult
    func keepPrivateCopy(of room: String, title: String, text: String) async -> ReaderItem? {
        let (photos, missing) = await shared?.photos(in: room, shownBy: text) ?? ([], 0)
        guard let item = await keepPrivateCopy(title: title, text: text) else { return nil }
        var lost = missing
        if !photos.isEmpty {
            let kept = await saveNote(item.id, title: title, body: text, mime: nil, basedOn: item.updatedAt, baseBody: text, photos: photos)
            if kept == nil { lost += photos.count }
        }
        if lost > 0 { shared?.notice = "\(lost) \(lost == 1 ? "photo" : "photos") couldn’t be saved with it." }
        return item
    }

    /// Keeps a doc before this person leaves it or stops sharing it. The first time a photo can't be fetched
    /// it says so and returns false. Asked again, it goes ahead with what there is, so one bad photo can't
    /// keep a doc shared for ever.
    func keepBeforeLeaving(_ doc: SharedDocState) async -> Bool {
        guard let shared else { return false }
        if !shared.toldOfMissingPhotos.contains(doc.room) {
            let missing = await shared.photos(in: doc.room, shownBy: doc.text).missing
            if missing > 0 {
                shared.toldOfMissingPhotos.insert(doc.room)
                shared.notice = "\(missing) \(missing == 1 ? "photo" : "photos") couldn’t be fetched to save, so nothing changed. Do it again to go ahead without \(missing == 1 ? "it" : "them")."
                return false
            }
        }
        return await keepPrivateCopy(of: doc.room, title: doc.title, text: doc.text) != nil
    }
}

/// Which private doc each shared room was made from, so a copy that went to Recently Deleted can be found
/// again. Only IDs are kept: a room's ID and a doc's random UUID, never a title or any text.
enum SharedFrom {
    static let key = "reader.sharedFrom"

    static func remember(_ item: UUID, for room: String, in defaults: UserDefaults) {
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        all[room] = item.uuidString
        defaults.set(all, forKey: key)
    }

    static func item(for room: String, in defaults: UserDefaults) -> UUID? {
        (defaults.dictionary(forKey: key) as? [String: String])?[room].flatMap(UUID.init(uuidString:))
    }
}
