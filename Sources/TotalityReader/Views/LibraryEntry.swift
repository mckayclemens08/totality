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

    var id: UUID {
        switch self {
        case .item(let item): item.id
        case .driveFolder(let link): UUID(derivedFrom: "totality.reader.drive.link.\(link.id)")
        case .driveFile(let file): DriveModel.readerID(account: file.account, fileID: file.entry.id)
        }
    }

    var title: String {
        switch self {
        case .item(let item): item.displayTitle
        case .driveFolder(let link): link.name
        case .driveFile(let file): DriveModel.title(of: file.entry.name)
        }
    }

    var typeName: String {
        switch self {
        case .item(let item): item.typeName
        case .driveFolder: "Folder"
        case .driveFile(let file): file.entry.typeName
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
        return sorted(contents.folders.map(LibraryEntry.item) + linked.map(LibraryEntry.driveFolder), by: sort)
            + contents.items.map(LibraryEntry.item)
    }

    /// Everything of one kind, from the whole library and the linked Drive folders.
    func entries(matching filter: ReaderFilter, sortedBy sort: ReaderSort) -> [LibraryEntry] {
        let own = library.matching(filter, sortedBy: sort).map(LibraryEntry.item)
        let files = (drive?.files ?? []).filter { LibraryEntry.filter(for: $0.entry) == filter }
        guard !files.isEmpty else { return own }
        return sorted(own + files.map(LibraryEntry.driveFile), by: sort)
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
        case .driveFile(let file): return "\(file.entry.detail) · Google Drive"
        }
    }

    func route(for entry: LibraryEntry) -> ReaderRoute {
        switch entry {
        case .item(let item): return item.kind == .folder ? .folder(item.id) : .item(item)
        case .driveFolder(let link): return .drive(DriveLocation(account: link.account, folderID: link.folderID, name: link.name))
        case .driveFile(let file):
            let name = drive?.links.first { $0.account == file.account && $0.folderID == file.folderID }?.name ?? "Google Drive"
            return .driveFile(DriveFileRoute(location: DriveLocation(account: file.account, folderID: file.folderID, name: name), entry: file.entry))
        }
    }
}
