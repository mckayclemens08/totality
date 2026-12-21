import Foundation

/// Something on the Reader's home tile: an item in the library, or a linked Drive folder or a file opened
/// from one (issue 102). Each goes by when it was last opened, whichever it is.
public enum ShelfEntry: Identifiable, Equatable {
    case item(ReaderItem)
    /// `needsConnecting` for a folder linked on another device, with an account not connected here.
    case drive(DriveRecent, needsConnecting: Bool = false)

    /// A linked Drive folder rather than something to read.
    public var isFolder: Bool {
        if case .drive(let recent, _) = self { return recent.isFolder }
        return false
    }

    /// What a tap asks the Reader for. A Drive file's is the ID it opens under, so Listen matches it.
    public var id: UUID {
        switch self {
        case .item(let item): item.id
        case .drive(let recent, _): DriveModel.shelfID(recent)
        }
    }

    public var title: String {
        switch self {
        case .item(let item): item.displayTitle
        case .drive(let recent, _): recent.isFolder ? recent.title : DriveModel.title(of: recent.title)
        }
    }

    /// What the cover is drawn from: the library item, or for a Drive file an item under the ID it
    /// opens with, so its kept copy can be found. Folders have none.
    var coverItem: ReaderItem? {
        switch self {
        case .item(let item): return item
        case .drive(let recent, let needsConnecting):
            guard !recent.isFolder, !needsConnecting else { return nil }
            return ReaderItem(id: DriveModel.shelfID(recent), kind: .file, title: recent.title, collection: nil,
                              mime: recent.mime, byteCount: 0, createdAt: recent.openedAt, updatedAt: recent.openedAt,
                              listenPosition: 0)
        }
    }

    /// A Drive entry of an account not connected on this device.
    var needsConnecting: Bool {
        if case .drive(_, true) = self { return true }
        return false
    }

    var localItem: ReaderItem? {
        if case .item(let item) = self { return item }
        return nil
    }

    var systemImage: String {
        switch self {
        case .item(let item): item.systemImage
        case .drive(let recent, _): recent.isFolder ? "folder" : Self.entry(recent).systemImage
        }
    }

    var typeName: String {
        switch self {
        case .item(let item): item.typeName
        case .drive(_, true): "Connect to see"
        case .drive(let recent, false): recent.isFolder ? "Google Drive folder" : "\(Self.entry(recent).typeName) in Google Drive"
        }
    }

    private static func entry(_ recent: DriveRecent) -> DriveEntry {
        DriveEntry(id: recent.id, name: recent.title, mime: recent.mime)
    }
}

extension ReaderModel {
    /// How many entries a shelf ever needs: the tile's front book and its row, or the glance's lines.
    private static let shelfDepth = 6

    /// Reading files and Drive locations occupy distinct sections of the shelf.
    var readingShelf: [ShelfEntry] {
        let items = library.lastOpened.filter { !$0.isUntouchedArticleDraft }.prefix(Self.shelfDepth).map {
            (entry: ShelfEntry.item($0), at: library.date(of: $0, sortedBy: .opened))
        }
        let files = driveShelf(folders: false)
        return (items + files).sorted { $0.at > $1.at }.prefix(Self.shelfDepth).map(\.entry)
    }

    /// The large tile's list: files, notes and Drive folders together, most recent first, deep enough
    /// to reach the tile's bottom edge.
    func homeList(depth: Int) -> [ShelfEntry] {
        let items = library.lastOpened.filter { !$0.isUntouchedArticleDraft }.prefix(depth).map {
            (entry: ShelfEntry.item($0), at: library.date(of: $0, sortedBy: .opened))
        }
        let drive = drive?.recent.prefix(depth).map { recent in
            (entry: ShelfEntry.drive(recent, needsConnecting: self.drive?.needsConnecting(recent.account) ?? false),
             at: recent.openedAt)
        } ?? []
        return (items + drive).sorted { $0.at > $1.at }.prefix(depth).map(\.entry)
    }

    /// The in-Reader shelf only shows files that were actually opened.
    var recentlyOpenedShelf: [ShelfEntry] {
        let items = library.items.compactMap { item -> (entry: ShelfEntry, at: Date)? in
            library.openingDate(of: item).map { (.item(item), $0) }
        }
        let recent = items + driveShelf(folders: false)
        return recent.sorted {
            $0.at == $1.at ? $0.entry.id.uuidString < $1.entry.id.uuidString : $0.at > $1.at
        }
        .prefix(Self.shelfDepth)
        .map(\.entry)
    }

    /// Up to `shelfDepth` recently opened local items, unaffected by how many Drive files were opened.
    var localRecentlyOpenedShelf: [ShelfEntry] {
        localRecentlyOpenedShelf(in: nil)
    }

    /// Up to `shelfDepth` recently opened local items across the library or inside one folder,
    /// sorted strictly by opening timestamp with deterministic tie-breaking.
    func localRecentlyOpenedShelf(in folder: UUID?) -> [ShelfEntry] {
        let candidates = folder.map { library.contents(of: $0).items } ?? library.items
        return candidates.compactMap { item -> (entry: ShelfEntry, at: Date)? in
            library.openingDate(of: item).map { (.item(item), $0) }
        }
        .sorted {
            $0.at == $1.at ? $0.entry.id.uuidString < $1.entry.id.uuidString : $0.at > $1.at
        }
        .prefix(Self.shelfDepth)
        .map(\.entry)
    }

    var driveFolderShelf: [ShelfEntry] {
        driveShelf(folders: true).map(\.entry)
    }

    public var shelf: [ShelfEntry] { readingShelf + driveFolderShelf }

    private func driveShelf(folders: Bool) -> [(entry: ShelfEntry, at: Date)] {
        guard let drive else { return [] }
        return drive.recent.filter { $0.isFolder == folders }.prefix(Self.shelfDepth).map { recent in
            (.drive(recent, needsConnecting: drive.needsConnecting(recent.account)), recent.openedAt)
        }
    }

    /// Where a Drive entry on the tile opens. Nil when `id` isn't a Drive entry; an inner nil when it is,
    /// but its folder no longer lists it.
    func openDriveShelfEntry(_ id: UUID) async -> ReaderRoute?? {
        guard let drive, let recent = drive.recent.first(where: { DriveModel.shelfID($0) == id }) else { return nil }
        switch await drive.target(of: recent) {
        case .folder(let account, let folderID, let name):
            return .some(.drive(DriveLocation(account: account, folderID: folderID, name: name)))
        case .file(let account, let folderID, let entry):
            let name = drive.links.first { $0.account == account && $0.folderID == folderID }?.name ?? ""
            return .some(.driveFile(DriveFileRoute(location: DriveLocation(account: account, folderID: folderID, name: name), entry: entry)))
        case nil:
            return .some(nil)
        }
    }
}

extension ReaderModel {
    /// Where a Drive file from home search opens: its folders are read down to it first. Nil when it
    /// can't be reached any more, such as after its folder was unlinked or the account disconnected.
    func openDriveSearchHit(_ itemID: String) async -> ReaderRoute? {
        guard let drive, let found = DriveSearcher.parse(itemID), !drive.needsConnecting(found.account),
              let entry = try? await drive.drive.prepareFound(found.fileID, folders: found.folders, account: found.account)
        else { return nil }
        let name = drive.links.first { $0.account == found.account && $0.folderID == found.folders[0] }?.name ?? ""
        return .driveFile(DriveFileRoute(location: DriveLocation(account: found.account, folderID: found.folders[0], name: name), entry: entry))
    }
}
