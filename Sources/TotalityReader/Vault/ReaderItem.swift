import Foundation
import TotalityCore

/// One doc, file, or folder. All of this is encrypted at rest, because titles and filenames are content.
public struct ReaderItem: Identifiable, Codable, Sendable, Equatable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// A day of the journal, or a note added under one (issue 128). Never listed with the library.
        case note, file, folder, journal
    }

    public let id: UUID
    public let kind: Kind
    public var title: String
    /// The old flat label. `adoptCollections` turns it into a folder.
    public var collection: String?
    public var mime: String?
    public var byteCount: Int
    public let createdAt: Date
    public var updatedAt: Date
    /// Where Listen stopped, as a UTF-16 offset into the item's readable text.
    public var listenPosition: Int
    public var folderID: UUID? = nil
    /// A doc converted for the writing editor keeps its old self here until the person says the new
    /// version looks right.
    public var keptOriginalID: UUID? = nil
    /// The length a doc is meant to reach, in words. It's sealed with the doc, so it follows it to every
    /// device, and only its owner can read it.
    public var wordTarget: Int? = nil
    /// Set on a journal entry: its day, its time zone, and when it locked.
    public var journal: JournalStamp? = nil
    public var article: ArticleDraft? = nil
    /// Names it had before, so a `[[link]]` written with one still finds it. An older app leaves this out.
    public var formerTitles: [String]? = nil
    /// When its name last changed, so the half-typed names on the way to a new one aren't kept.
    public var titledAt: Date? = nil
    /// Set on a conflict copy until the person chooses a version in the Outbox (app-wide screen 15).
    public var conflict: ReaderConflict? = nil

    static let formerTitleLimit = 20

    /// Gives it a new name and remembers the one it had, unless that one only just arrived by typing.
    mutating func retitle(_ new: String, at date: Date) {
        guard new != title else { return }
        let settled = titledAt.map { date.timeIntervalSince($0) > 60 } ?? true
        if settled, WikiLinks.linkable(title), WikiLinks.titleKey(title) != WikiLinks.titleKey(new) {
            var names = (formerTitles ?? []).filter { WikiLinks.titleKey($0) != WikiLinks.titleKey(title) }
            names.append(title)
            formerTitles = Array(names.suffix(Self.formerTitleLimit))
        }
        title = new
        titledAt = date
    }

    public var displayTitle: String {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Untitled" : clean
    }

    var isBook: Bool { kind == .file && (mime == "application/pdf" || mime == ReadableText.epubMime) }

    var isDoc: Bool { kind == .note || (kind == .file && mime == ReadableText.wordMime) }

    var isArticle: Bool { kind == .file && mime.map(HTMLText.mimes.contains) == true }

    /// What sorting by type groups on, and what the library shows.
    public var typeName: String {
        switch (kind, mime) {
        case (.folder, _): "Folder"
        case (.note, _) where article?.publicationID != nil: "Published article"
        case (.note, _) where article != nil: "Article draft"
        case (.note, _): "Doc"
        case (.journal, _): "Journal"
        case (_, "application/pdf"): "PDF"
        case (_, ReadableText.epubMime): "EPUB"
        case (_, ReadableText.wordMime): "Word"
        case (_, References.mime): "References"
        case (_, let mime) where mime.map(HTMLText.mimes.contains) == true: "Article"
        default: "File"
        }
    }
}

public enum ReaderError: Error, Equatable {
    case notFound
    case notANote
    /// Over the sealed store's 5 GB for one file.
    case tooLarge
    /// Kept, but too big for a viewer that needs the whole file in memory, like a huge image.
    case tooLargeToShow
    /// The account's storage on the Totality server hasn't room for it.
    case storageFull
    /// This device hasn't room for its sealed copy.
    case noRoomHere
    case passwordProtected
    case folderInsideItself
    case notReadable
    case closed
    /// A journal day that's over. It can be read, but never changed.
    case journalClosed
    /// The journal is private, so it's never shared or moved into the library.
    case journalIsPrivate
}

extension ReaderError {
    /// Written for the person using the app.
    public var message: String {
        switch self {
        case .notFound: "This item is no longer here."
        case .folderInsideItself: "A folder can't go inside itself."
        case .notANote: "Only notes can be edited."
        case .tooLarge: "Files can be up to 5 GB."
        case .tooLargeToShow: "This file is too big to show here. It's kept safely, and Listen and search still read it."
        case .storageFull: "Your Totality storage is full. Delete something from Recently deleted or the Reader, then try again."
        case .noRoomHere: "There isn't room on this device for this file. Free up some space, then try again."
        case .passwordProtected: "This PDF is password protected, so it can be stored but not read."
        case .notReadable: "Totality can keep this file, but it can't read this format yet."
        case .closed: "This wasn't saved because your encryption key was changing. Try again."
        case .journalClosed: "This day is over, so its entry is locked. You can add a note under it."
        case .journalIsPrivate: "Your journal is private, so it can't be shared or moved."
        }
    }
}

/// Which doc a conflict copy came from, and which side of the conflict it holds.
public struct ReaderConflict: Codable, Equatable, Hashable, Sendable {
    public let original: UUID
    /// True when the copy holds the edit made offline, on the device that found the conflict; false when
    /// it holds the version that synced in.
    public let copyIsOfflineEdit: Bool
    /// The device that found the conflict, whose own edit was the offline one. A random ID for this
    /// install, so another device can tell "this iPhone" from "another device".
    public let offlineDevice: UUID?
    /// When each version was last edited.
    public let copyEditedAt: Date
    public let originalEditedAt: Date

    public init(original: UUID, copyIsOfflineEdit: Bool, offlineDevice: UUID?, copyEditedAt: Date, originalEditedAt: Date) {
        self.original = original
        self.copyIsOfflineEdit = copyIsOfflineEdit
        self.offlineDevice = offlineDevice
        self.copyEditedAt = copyEditedAt
        self.originalEditedAt = originalEditedAt
    }

    /// This install's ID, kept in this app's settings on this device only.
    public static var thisDevice: UUID {
        let key = "reader.conflictDevice"
        if let text = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: text) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }

    /// How the offline side is named here.
    public var offlineLabel: String {
        offlineDevice == Self.thisDevice ? "Edited offline on this iPhone" : "Edited offline on another device"
    }
}
