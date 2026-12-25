import Foundation
import TotalityCore

/// Linked Drive files go to chats, groups and Mail like anything else in the Library (owner, 2026-12-23:
/// "Anything in the reader should be accessible to share thru groups"), and so does any other file in the
/// person's Drive, linked or not.
extension ReaderModule {
    static func mailAttachment(for file: DriveListedFile) -> ReaderAttachment? {
        guard file.entry.canDownload != false, let kind = GoogleDrive.readerMime(for: file.entry) else { return nil }
        let id = DriveModel.readerID(account: file.account, fileID: file.entry.id)
        // Google's own formats have no file, so they go as the PDF Google makes of them, whose size isn't known yet.
        let isPDF = kind.export != nil
        let name = file.entry.name
        return ReaderAttachment(
            ref: ContentRef(module: .reader, kind: .file, id: id, keyRef: .crk(objectID: id), preview: .init(title: DriveModel.title(of: name))),
            filename: isPDF && !name.lowercased().hasSuffix(".pdf") ? "\(name).pdf" : name,
            mimeType: isPDF ? "application/pdf" : file.entry.mime,
            detail: "\(file.entry.typeName) · Google Drive", byteCount: isPDF ? 0 : file.entry.size ?? 0,
            revision: file.entry.modifiedAt.map { String($0.timeIntervalSince1970) }
        )
    }

    /// A folder inside a linked one goes by where it is, since only Drive knows it.
    static func place(of folder: DriveEntry, account: String) -> ReaderPlace {
        ReaderPlace(
            id: UUID(derivedFrom: "totality.reader.drive.folder.\(GoogleDrive.key(account, folder.id))"),
            title: folder.name, detail: "Google Drive", origin: GoogleDrive.key(account, folder.id)
        )
    }

    /// Somewhere in all of a person's Drive, not only a linked folder.
    static func place(anywhere folder: String, title: String, detail: String = "Google Drive", account: String) -> ReaderPlace {
        let origin = GoogleDrive.anywhere + GoogleDrive.key(account, folder)
        return ReaderPlace(id: UUID(derivedFrom: "totality.reader.drive.folder.\(origin)"), title: title, detail: detail, origin: origin)
    }

    /// What others shared is reached from My Drive but isn't in it, so taking all of My Drive (`whole`) leaves it out.
    static func page(of listing: DriveListing, anywhere: Bool = false, whole: Bool = false) -> ReaderPage {
        let byName = { (a: DriveEntry, b: DriveEntry) in a.name.localizedStandardCompare(b.name) == .orderedAscending }
        let top = anywhere && !whole && listing.folderID == GoogleDrive.mine
            ? [place(anywhere: GoogleDrive.withMe, title: DrivePlace.sharedWithMe.title, account: listing.account)] : []
        return ReaderPage(
            folders: top + listing.entries.filter(\.isFolder).sorted(by: byName).map {
                anywhere ? place(anywhere: $0.id, title: $0.name, account: listing.account) : place(of: $0, account: listing.account)
            },
            files: listing.entries.filter { !$0.isFolder }.sorted(by: byName).compactMap {
                mailAttachment(for: DriveListedFile(account: listing.account, folderID: listing.folderID, entry: $0))
            }
        )
    }
}

extension GoogleDrive {
    /// Marks a place as being anywhere in a person's Drive. An address never starts with it.
    static let anywhere = "*"
    static let mine = "root", withMe = "shared"

    func listedFile(_ id: UUID) throws -> DriveListedFile? {
        try files().first { DriveModel.readerID(account: $0.account, fileID: $0.entry.id) == id }
    }

    /// The accounts that can be looked through whole.
    func openAccounts() throws -> [String] { try connections().filter(\.allowsDrive).map(\.address) }

    /// Remembered only until the app closes, so what's picked can be found again. Nothing's kept.
    private func seeing(_ entries: [DriveEntry], account: String) {
        for entry in entries where !entry.isFolder {
            seen[DriveModel.readerID(account: account, fileID: entry.id)] = DriveListedFile(account: account, folderID: Self.anywhere, entry: entry)
        }
    }

    /// Every file in the person's Drive that Google finds for these words.
    func findAnywhere(_ query: String) async throws -> [DriveListedFile] {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return [] }
        var found: [DriveListedFile] = []
        for account in try openAccounts() {
            let (api, token) = try await reader(account)
            let entries = try await api.search(terms, accessToken: token).map(\.entry)
            seeing(entries, account: account)
            found += entries.map { DriveListedFile(account: account, folderID: Self.anywhere, entry: $0) }
        }
        return found
    }

    /// The same file, asked of Google again. Nil when Drive never listed it, and an error when it's gone or
    /// can't be checked.
    func current(_ id: UUID) async throws -> DriveListedFile? {
        if let file = seen[id] {
            do {
                let (api, token) = try await reader(file.account)
                return DriveListedFile(account: file.account, folderID: Self.anywhere, entry: try await api.entry(file.entry.id, accessToken: token))
            } catch DriveProblem.notFound {
                throw ReaderAttachmentError.missing
            }
        }
        guard let file = try listedFile(id) else { return nil }
        do {
            let listing = try await refresh(file.folderID, account: file.account)
            guard let entry = listing.entries.first(where: { $0.id == file.entry.id }) else { throw ReaderAttachmentError.missing }
            return DriveListedFile(account: file.account, folderID: file.folderID, entry: entry)
        } catch DriveProblem.notFound {
            throw ReaderAttachmentError.missing
        }
    }

    /// What's in a folder inside a linked one: what's kept, or from Google when it was never read here.
    func contents(of place: ReaderPlace, asItIsNow: Bool = false) async throws -> DriveListing {
        // Drive's IDs never hold a "/", so the last one ends the account.
        guard let origin = place.origin, let slash = origin.lastIndex(of: "/") else { throw DriveProblem.notFound }
        let account = String(origin[..<slash]), folder = String(origin[origin.index(after: slash)...])
        if account.hasPrefix(Self.anywhere) {
            let account = String(account.dropFirst(Self.anywhere.count))
            let (api, token) = try await reader(account)
            let place: DrivePlace = folder == Self.mine ? .myDrive : folder == Self.withMe ? .sharedWithMe : .folder(id: folder, name: "")
            let entries = try await api.list(place, foldersOnly: false, accessToken: token)
            seeing(entries, account: account)
            return DriveListing(account: account, folderID: folder, entries: entries, readAt: now())
        }
        if !asItIsNow, let kept = try kept(folder, account: account) { return kept }
        let listing = try await refresh(folder, account: account)
        // Each file is then checked by itself as it's taken, rather than by reading its whole folder again.
        if asItIsNow { seeing(listing.entries, account: account) }
        return listing
    }

    /// The whole file, as it leaves the Reader.
    func shared(_ file: DriveListedFile, limit: Int) async throws -> ReaderFile {
        do {
            // A Google Doc opens here as its words. Whoever it's sent to gets its pages.
            guard file.entry.isGoogleDoc || file.folderID == Self.anywhere else {
                return try await self.file(file.entry.id, in: file.folderID, account: file.account, limit: limit).file
            }
            if !file.entry.isGoogleFormat, let size = file.entry.size, size > ReaderFile.wholeLimit { throw ReaderAttachmentError.tooLarge }
            let (api, token) = try await reader(file.account)
            let data = try await api.download(file.entry, exportingAs: file.entry.isGoogleFormat ? "application/pdf" : nil, accessToken: token)
            guard data.count <= ReaderFile.wholeLimit else { throw ReaderAttachmentError.tooLarge }
            return ReaderFile(data: data)
        } catch DriveProblem.notFound {
            throw ReaderAttachmentError.missing
        } catch DriveProblem.tooLarge {
            throw ReaderAttachmentError.tooLarge
        }
    }

    /// A big file from outside the linked folders, written out as it arrives so it's never held whole.
    func write(_ file: DriveListedFile, to copy: URL) async throws {
        guard let size = file.entry.size, size <= Self.mostFileBytes else { throw ReaderAttachmentError.tooLarge }
        try ReaderVault.checkRoom(for: size, near: copy)
        let (api, token) = try await reader(file.account)
        #if os(iOS)
        try Data().write(to: copy, options: .completeFileProtectionUnlessOpen)
        #else
        try Data().write(to: copy)
        #endif
        let out = try FileHandle(forWritingTo: copy)
        defer { try? out.close() }
        try await api.download(file.entry, into: { try out.write(contentsOf: $0) }, accessToken: token)
        // Short of the size Drive listed, or more than it, and it's refused.
        guard try out.offset() == UInt64(size) else { throw DriveProblem.unexpected }
    }
}

extension ReaderModel {
    /// Anything in the Library as something to send, wherever it's kept. Nil for a folder or the journal.
    func attachment(for id: UUID) -> ReaderAttachment? {
        if let item = items.first(where: { $0.id == id }) { return ReaderModule.mailAttachment(for: item) }
        return drive?.files.first { DriveModel.readerID(account: $0.account, fileID: $0.entry.id) == id }.flatMap(ReaderModule.mailAttachment(for:))
    }

    /// Something of the Reader's own goes to a chat as its vault says; a Drive file goes whole.
    func chatShare(of id: UUID) async throws -> ShareRequest {
        if items.contains(where: { $0.id == id }) { return try await vault.messageShare(of: id) }
        guard let file = attachment(for: id) else { throw ReaderAttachmentError.missing }
        guard file.fits(in: ReaderAttachment.largest) else { throw ReaderAttachmentError.tooLarge }
        return ShareRequest(file: file)
    }
}
