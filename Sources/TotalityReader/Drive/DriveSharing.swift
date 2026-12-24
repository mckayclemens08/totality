import Foundation
import TotalityCore

/// Linked Drive files go to chats, groups and Mail like anything else in the Library (owner, 2026-12-23:
/// "Anything in the reader should be accessible to share thru groups").
extension ReaderModule {
    static func mailAttachment(for file: DriveListedFile) -> ReaderAttachment? {
        guard file.entry.canDownload != false, let kind = GoogleDrive.readerMime(for: file.entry) else { return nil }
        let id = DriveModel.readerID(account: file.account, fileID: file.entry.id)
        // Google's own formats have no file, so they go as the PDF Google makes of them.
        let isPDF = kind.export != nil
        let name = file.entry.name
        return ReaderAttachment(
            ref: ContentRef(module: .reader, kind: .file, id: id, keyRef: .crk(objectID: id), preview: .init(title: DriveModel.title(of: name))),
            filename: isPDF && !name.lowercased().hasSuffix(".pdf") ? "\(name).pdf" : name,
            mimeType: isPDF ? "application/pdf" : file.entry.mime,
            detail: "\(file.entry.typeName) · Google Drive", byteCount: file.entry.size ?? 0,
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

    static func page(of listing: DriveListing) -> ReaderPage {
        let byName = { (a: DriveEntry, b: DriveEntry) in a.name.localizedStandardCompare(b.name) == .orderedAscending }
        return ReaderPage(
            folders: listing.entries.filter(\.isFolder).sorted(by: byName).map { place(of: $0, account: listing.account) },
            files: listing.entries.filter { !$0.isFolder }.sorted(by: byName).compactMap {
                mailAttachment(for: DriveListedFile(account: listing.account, folderID: listing.folderID, entry: $0))
            }
        )
    }
}

extension GoogleDrive {
    func listedFile(_ id: UUID) throws -> DriveListedFile? {
        try files().first { DriveModel.readerID(account: $0.account, fileID: $0.entry.id) == id }
    }

    /// The same file, asked of Google again. Nil when Drive never listed it, and an error when it's gone or
    /// can't be checked.
    func current(_ id: UUID) async throws -> DriveListedFile? {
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
    func contents(of place: ReaderPlace) async throws -> DriveListing {
        // Drive's IDs never hold a "/", so the last one ends the account.
        guard let origin = place.origin, let slash = origin.lastIndex(of: "/") else { throw DriveProblem.notFound }
        let account = String(origin[..<slash]), folder = String(origin[origin.index(after: slash)...])
        if let kept = try kept(folder, account: account) { return kept }
        return try await refresh(folder, account: account)
    }

    /// The whole file, as it leaves the Reader.
    func shared(_ file: DriveListedFile, limit: Int) async throws -> ReaderFile {
        do {
            // A Google Doc opens here as its words. Whoever it's sent to gets its pages.
            guard file.entry.isGoogleDoc else {
                return try await self.file(file.entry.id, in: file.folderID, account: file.account, limit: limit).file
            }
            let (api, token) = try await reader(file.account)
            let pdf = try await api.download(file.entry, exportingAs: "application/pdf", accessToken: token)
            guard pdf.count <= ReaderFile.wholeLimit else { throw ReaderAttachmentError.tooLarge }
            return ReaderFile(data: pdf)
        } catch DriveProblem.notFound {
            throw ReaderAttachmentError.missing
        } catch DriveProblem.tooLarge {
            throw ReaderAttachmentError.tooLarge
        }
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
