import Foundation
import TotalityCore

/// A Drive file listed in a linked folder, and where it is.
public struct DriveListedFile: Equatable, Hashable, Sendable {
    public let account: String
    public let folderID: String
    public let entry: DriveEntry
}

/// A row of the Library, wherever it's kept: the Reader's own things and linked Google Drive ones sit together.
enum LibraryEntry: Identifiable, Equatable {
    case item(ReaderItem)
    case driveFolder(DriveLink)
    case driveFile(DriveListedFile)
    /// A Drive file opened lately that no linked folder lists at its top, so it's only known by that opening.
    case driveRecent(DriveRecent, needsConnecting: Bool)

    var id: UUID {
        switch self {
        case .item(let item): item.id
        case .driveFolder(let link): UUID(derivedFrom: "totality.reader.drive.link.\(link.id)")
        case .driveFile(let file): DriveModel.readerID(account: file.account, fileID: file.entry.id)
        case .driveRecent(let recent, _): DriveModel.shelfID(recent)
        }
    }

    var title: String {
        switch self {
        case .item(let item): item.displayTitle
        case .driveFolder(let link): link.name
        case .driveFile(let file): DriveModel.title(of: file.entry.name)
        case .driveRecent(let recent, _): DriveModel.title(of: recent.title)
        }
    }

    var typeName: String {
        switch self {
        case .item(let item): item.typeName
        case .driveFolder: "Folder"
        case .driveFile(let file): file.entry.typeName
        case .driveRecent(let recent, _): DriveEntry(id: recent.id, name: recent.title, mime: recent.mime).typeName
        }
    }

    /// What the row is drawn from. A Drive one goes by the ID it opens under, so its cover is found.
    var rowItem: ReaderItem {
        switch self {
        case .item(let item): item
        case .driveFolder(let link):
            ReaderItem(id: id, kind: .folder, title: link.name, collection: nil, mime: nil, byteCount: 0,
                       createdAt: link.linkedAt, updatedAt: link.linkedAt, listenPosition: 0)
        case .driveFile(let file):
            ReaderItem(id: id, kind: .file, title: title, collection: nil, mime: GoogleDrive.readerMime(for: file.entry)?.opensAs ?? file.entry.mime,
                       byteCount: file.entry.size ?? 0, createdAt: file.entry.modifiedAt ?? .distantPast,
                       updatedAt: file.entry.modifiedAt ?? .distantPast, listenPosition: 0)
        case .driveRecent(let recent, _):
            ReaderItem(id: id, kind: .file, title: title, collection: nil, mime: recent.mime, byteCount: 0,
                       createdAt: recent.openedAt, updatedAt: recent.openedAt, listenPosition: 0)
        }
    }

    /// Which pill a Drive file belongs under, by what it is rather than where it's kept.
    static func filter(for entry: DriveEntry) -> ReaderFilter? {
        guard !entry.isFolder, let opens = GoogleDrive.readerMime(for: entry)?.opensAs else { return nil }
        if entry.mime == "application/pdf" || entry.mime == ReadableText.epubMime { return .books }
        if HTMLText.mimes.contains(opens) { return .articles }
        return opens.hasPrefix("image/") || opens.hasPrefix("video/") || opens.hasPrefix("audio/") ? nil : .docs
    }
}

extension ReaderModel {
    /// One level of the library. Linked Drive folders sit with the folders at the top.
    func entries(in folder: UUID?, sortedBy sort: ReaderSort) -> [LibraryEntry] {
        let contents = library.contents(of: folder, sortedBy: sort)
        let linked = folder == nil ? (drive?.links ?? []) + (drive?.elsewhere ?? []) : []
        guard !linked.isEmpty else { return (contents.folders + contents.items).map(LibraryEntry.item) }
        return sorted(contents.folders.map(LibraryEntry.item) + linked.map { link in
            if let file = link.file { return LibraryEntry.driveFile(DriveListedFile(account: link.account, folderID: file.id, entry: file)) }
            return .driveFolder(link)
        }, by: sort)
            + contents.items.map(LibraryEntry.item)
    }

    /// Everything of one kind, from the whole library and the linked Drive folders.
    func entries(matching filter: ReaderFilter, sortedBy sort: ReaderSort) -> [LibraryEntry] {
        let own = library.matching(filter, sortedBy: sort).map(LibraryEntry.item)
        let files = (drive?.files ?? []).filter { LibraryEntry.filter(for: $0.entry) == filter }
        guard !files.isEmpty else { return own }
        return sorted(own + files.map(LibraryEntry.driveFile), by: sort)
    }

    /// The front page's list: the top of the library, the linked Drive folders and the Drive files opened
    /// lately, mixed together in the chosen order.
    func frontEntries(sortedBy sort: ReaderSort) -> [LibraryEntry] {
        let contents = library.contents(of: nil, sortedBy: sort)
        var rows = (contents.folders + contents.items).map(LibraryEntry.item)
        rows += ((drive?.links ?? []) + (drive?.elsewhere ?? [])).filter { $0.file == nil }.map(LibraryEntry.driveFolder)
        for recent in drive?.recent ?? [] where !recent.isFolder {
            if let file = drive?.files.first(where: { $0.account == recent.account && $0.entry.id == recent.id }) {
                rows.append(.driveFile(file))
            } else {
                rows.append(.driveRecent(recent, needsConnecting: drive?.needsConnecting(recent.account) ?? false))
            }
        }
        return sorted(rows, by: sort)
    }

    private func sorted(_ entries: [LibraryEntry], by sort: ReaderSort) -> [LibraryEntry] {
        let byName = { (a: LibraryEntry, b: LibraryEntry) in
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.id.uuidString < b.id.uuidString : order == .orderedAscending
        }
        switch sort {
        case .name: return entries.sorted(by: byName)
        case .type: return entries.sorted { $0.typeName == $1.typeName ? byName($0, $1) : $0.typeName < $1.typeName }
        case .opened, .added, .edited:
            let opened = Dictionary((drive?.recent ?? []).map { ($0.key, $0.openedAt) }, uniquingKeysWith: max)
            let dated = entries.map { entry -> (LibraryEntry, Date) in
                switch entry {
                case .item(let item): return (entry, library.date(of: item, sortedBy: sort))
                case .driveFolder(let link):
                    return (entry, sort == .opened ? opened[GoogleDrive.key(link.account, link.folderID)] ?? link.linkedAt : link.linkedAt)
                case .driveFile(let file):
                    let changed = file.entry.modifiedAt ?? .distantPast
                    return (entry, sort == .opened ? opened[GoogleDrive.key(file.account, file.entry.id)] ?? changed : changed)
                case .driveRecent(let recent, _): return (entry, recent.openedAt)
                }
            }
            return dated.sorted { $0.1 == $1.1 ? byName($0.0, $1.0) : $0.1 > $1.1 }.map(\.0)
        }
    }

    /// The quiet line under a Drive row. Its folder says who can read what's in it.
    func driveDetail(of entry: LibraryEntry) -> String? {
        switch entry {
        case .item: return nil
        case .driveFolder(let link):
            guard let drive else { return nil }
            if drive.needsConnecting(link.account) { return "Google Drive · Connect to see" }
            if let problem = drive.problem(link.folderID, account: link.account), !problem.isPassing { return problem.message }
            if drive.needsAllowing.contains(link.account) { return DriveProblem.notAllowed.message }
            return "Google Drive · Not end-to-end encrypted"
        case .driveFile(let file): return "Google Drive · Not end-to-end encrypted · \(file.entry.detail)"
        case .driveRecent(_, let needsConnecting):
            return needsConnecting ? "Google Drive · Connect to see" : "Google Drive · Not end-to-end encrypted"
        }
    }

    func route(for entry: LibraryEntry) -> ReaderRoute {
        switch entry {
        // Never pushed: its row asks for it by ID instead.
        case .driveRecent: return .find(nil)
        case .item(let item): return item.kind == .folder ? .folder(item.id) : .item(item)
        case .driveFolder(let link): return .drive(DriveLocation(account: link.account, folderID: link.folderID, name: link.name))
        case .driveFile(let file):
            let name = drive?.links.first { $0.account == file.account && $0.folderID == file.folderID }?.name ?? "Google Drive"
            return .driveFile(DriveFileRoute(location: DriveLocation(account: file.account, folderID: file.folderID, name: name), entry: file.entry))
        }
    }
}
