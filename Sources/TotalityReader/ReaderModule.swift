import Foundation
import TotalityCore
import UniformTypeIdentifiers

/// The Reader's entry in the registry.
public struct ReaderModule: ContentProvider {
    public let module = ModuleID.reader
    public let kinds: Set<ContentKind> = [.note, .file]
    private let vault: ReaderVault?
    private let drive: DriveModel?
    private let refresh: @Sendable () async -> Void

    /// `refresh` brings the library up to date, quietly.
    public init(vault: ReaderVault? = nil, drive: DriveModel? = nil, refresh: @escaping @Sendable () async -> Void = {}) {
        self.vault = vault
        self.drive = drive
        self.refresh = refresh
    }

    public func attachable() async throws -> [ContentRef] {
        try await vault?.list().items.compactMap(Self.attachment) ?? []
    }

    public func current(_ ref: ContentRef) async throws -> ContentRef? {
        // .doc is reserved. Writer documents are persisted and referenced as .note.
        guard ref.module == module, kinds.contains(ref.kind), ref.keyRef == .crk(objectID: ref.id) else { return nil }
        guard let vault else { throw ReaderError.closed }
        do {
            let item = try await vault.attachedItem(ref.id)
            guard item.id == ref.id, let current = Self.attachment(item), current.kind == ref.kind else { return nil }
            return current
        } catch ReaderError.notFound {
            return nil
        }
    }

    private static func attachment(_ item: ReaderItem) -> ContentRef? {
        guard item.kind == .note || item.kind == .file else { return nil }
        return ref(item)
    }

    private static func ref(_ item: ReaderItem) -> ContentRef {
        ContentRef(
            module: .reader, kind: item.kind == .note ? .note : .file, id: item.id,
            keyRef: .crk(objectID: item.id), preview: .init(title: item.displayTitle)
        )
    }
}

extension ReaderModule: ContentReceiver {
    public func receive(noteTitled title: String, body: String) async throws -> ContentRef {
        guard let vault else { throw ReaderError.notFound }
        let note = try await vault.createNote(title: title, body: body)
        return Self.ref(note)
    }

    public func receive(file data: Data, named filename: String) async throws -> ContentRef {
        guard let vault else { throw ReaderError.notFound }
        if let kept = try await vault.sameFile(as: data, named: filename) { return Self.ref(kept) }
        return Self.ref(try await vault.importFile(data, filename: filename))
    }
}

extension ReaderModule: ReaderAttachmentSource {
    public func mailAttachments() async throws -> [ReaderAttachment] {
        guard let vault else { throw ReaderError.closed }
        return try await vault.mailAttachments() + driveFiles()
    }

    /// Newest first, as the library's own come. A sign-in that can't be read just means none.
    private func driveFiles() async -> [ReaderAttachment] {
        ((try? await drive?.drive.files()) ?? [])
            .sorted { ($0.entry.modifiedAt ?? .distantPast) > ($1.entry.modifiedAt ?? .distantPast) }
            .compactMap(Self.mailAttachment(for:))
    }

    public func page(in folder: ReaderPlace?) async throws -> ReaderPage {
        guard let vault else { throw ReaderError.closed }
        if let folder, folder.origin != nil {
            guard let drive else { throw ReaderAttachmentError.missing }
            return Self.page(of: try await drive.drive.contents(of: folder), anywhere: folder.origin?.hasPrefix(GoogleDrive.anywhere) == true)
        }
        let listing = try await vault.list()
        let library = ReaderLibrary(items: listing.items, folders: listing.folders, opened: listing.opened)
        let (folders, items) = library.contents(of: folder?.id)
        var places = folders.map { ReaderPlace(id: $0.id, title: $0.displayTitle) }
        if folder == nil {
            let links = (try? await drive?.drive.links()) ?? []
            places += links.filter { $0.file == nil }.map {
                Self.place(of: DriveEntry(id: $0.folderID, name: $0.name, mime: DriveEntry.folderMime), account: $0.account)
            }
            places.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            let accounts = (try? await drive?.drive.openAccounts()) ?? []
            places += accounts.map {
                Self.place(anywhere: GoogleDrive.mine, title: DrivePlace.myDrive.title, detail: accounts.count > 1 ? $0 : "Google Drive", account: $0)
            }
        }
        var attachments = items.compactMap(Self.mailAttachment(for:))
        if folder == nil, let drive, let links = try? await drive.drive.links(), links.contains(where: { $0.file != nil }) {
            let ids = Set(links.filter { $0.file != nil }.map(\.id))
            attachments += ((try? await drive.drive.files()) ?? []).filter { ids.contains(GoogleDrive.key($0.account, $0.entry.id)) }
                .compactMap(Self.mailAttachment(for:))
        }
        return ReaderPage(folders: places, files: attachments)
    }

    public func wholePage(in folder: ReaderPlace) async throws -> ReaderPage {
        guard folder.origin != nil else { return try await page(in: folder) }
        guard let drive else { throw ReaderAttachmentError.missing }
        let listing = try await drive.drive.contents(of: folder, asItIsNow: true)
        return Self.page(of: listing, anywhere: folder.origin?.hasPrefix(GoogleDrive.anywhere) == true, whole: true)
    }

    public func find(_ query: String, askingDrive: Bool) async throws -> ReaderPage {
        var files = try await mailAttachments().filter { $0.ref.preview.title.localizedCaseInsensitiveContains(query) }
        if askingDrive, let drive {
            // Google looks inside its files too, and everywhere in the person's Drive.
            let here = Set(files.map(\.id))
            files += try await drive.drive.findAnywhere(query).compactMap(Self.mailAttachment(for:)).filter { !here.contains($0.id) }
        }
        let canAsk = ((try? await drive?.drive.openAccounts()) ?? []).isEmpty == false
        return ReaderPage(files: files, canAskDrive: canAsk && !askingDrive)
    }

    /// A Drive file as Google lists it now, or nil when it's the library's own. A copy kept here may be of one
    /// that has since changed, or that its owner no longer lets anyone copy.
    private func listed(_ item: ReaderAttachment) async throws -> DriveListedFile? {
        guard let file = try await drive?.drive.current(item.id) else { return nil }
        guard Self.mailAttachment(for: file) == item else { throw ReaderAttachmentError.changed }
        return file
    }

    private func contents(of file: DriveListedFile) async throws -> ReaderFile {
        guard let drive else { throw ReaderAttachmentError.missing }
        let whole = try await drive.drive.shared(file, limit: drive.effectiveLimit)
        // Someone else may have changed it while it was coming, so it's asked about again.
        if let item = Self.mailAttachment(for: file) { _ = try await listed(item) }
        return whole
    }

    public func writing(_ item: ReaderAttachment) async throws -> GroupDocText? {
        guard let vault, item.makesPDF else { return nil }
        do {
            let opened = try await vault.writingNote(item.ref.id)
            // The Journal never leaves.
            guard opened.item.journal == nil else { throw ReaderAttachmentError.missing }
            return GroupDocText.ofWriting(
                title: opened.item.displayTitle, text: opened.text, photos: opened.photos, source: opened.item.id)
        } catch ReaderError.notFound {
            throw ReaderAttachmentError.missing
        }
    }

    public func copy(_ item: ReaderAttachment) async throws -> URL {
        guard let vault else { throw ReaderError.closed }
        let place = try ReaderCopies.place(named: item.filename)
        do {
            if let file = try await listed(item) {
                if file.folderID == GoogleDrive.anywhere, item.byteCount > GoogleDrive.inMemoryBytes, let drive {
                    try await drive.drive.write(file, to: place)
                    _ = try await listed(item)
                    return place
                }
                let whole = try await contents(of: file)
                try await Task.detached { try whole.write(to: place) }.value
            } else if item.makesPDF {
                #if os(iOS)
                try await mailAttachment(item, maxBytes: ReaderAttachment.largest).write(to: place, options: .completeFileProtectionUnlessOpen)
                #else
                try await mailAttachment(item, maxBytes: ReaderAttachment.largest).write(to: place)
                #endif
            } else {
                let file = try await vault.attachmentFile(item)
                try await Task.detached { try file.write(to: place) }.value
            }
            return place
        } catch {
            ReaderCopies.remove(place)
            // Said the way other modules know it, so a folder on its way to a group waits instead of leaving the file out.
            if let problem = error as? DriveProblem, problem == .offline || problem == .unreachable { throw URLError(.notConnectedToInternet) }
            throw error as? ReaderError == .notFound ? ReaderAttachmentError.missing : error
        }
    }

    /// A Drive file is asked about as it is now.
    public func original(_ id: UUID) async throws -> ReaderAttachment? {
        if let file = try await drive?.drive.current(id) { return Self.mailAttachment(for: file) }
        guard let vault else { throw ReaderError.closed }
        return try await vault.mailAttachments().first { $0.id == id }
    }

    /// One listing of the library, however many are asked about.
    public func stamps(of items: [ReaderAttachment]) async throws -> [UUID: String] {
        guard let vault else { throw ReaderError.closed }
        let edited = Dictionary(try await vault.list().items.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: { first, _ in first })
        return Dictionary(items.map {
            ($0.id, "\($0.byteCount)/\($0.revision ?? "")/\(edited[$0.id].map { String(Int($0.timeIntervalSince1970 * 1000)) } ?? "")")
        }, uniquingKeysWith: { first, _ in first })
    }

    public func mailAttachment(_ item: ReaderAttachment, maxBytes: Int) async throws -> Data {
        guard let vault else { throw ReaderError.closed }
        if let file = try await listed(item) {
            guard item.fits(in: maxBytes) else { throw ReaderAttachmentError.tooLarge }
            let whole = try await contents(of: file)
            guard whole.count <= min(maxBytes, ReaderFile.wholeLimit) else { throw ReaderAttachmentError.tooLarge }
            return try whole.whole(limit: maxBytes)
        }
        do {
            let (original, data) = try await vault.mailAttachmentContents(item, maxBytes: maxBytes)
            guard item.makesPDF else { return data }
            let markdown = ReaderVault.markdownForExport(data, mime: original.mime)
            guard markdown.utf8.count <= maxBytes else { throw ReaderAttachmentError.tooLarge }
            let references = markdown.contains("@") ? try await vault.referenceLibrary(maxBytes: maxBytes) : Data("[]".utf8)
            let document = try await WritingEditorController.exportDocument(markdown, title: original.displayTitle, references: references)
            try Task.checkCancellation()
            let images = try await vault.exportImages(for: document, near: original.folderID, maxBytes: maxBytes)
            guard let pdf = PDFExporter.pdf(document, template: .doc, paper: .local, images: images, palette: .light, maxBytes: maxBytes)
            else { throw ReaderAttachmentError.tooLarge }
            try Task.checkCancellation()
            guard try await vault.mailAttachmentItem(item) == original else { throw ReaderAttachmentError.changed }
            return pdf
        } catch ReaderError.notFound {
            throw ReaderAttachmentError.missing
        }
    }

    static func mailAttachment(for item: ReaderItem) -> ReaderAttachment? {
        guard let ref = attachment(item), item.journal == nil else { return nil }
        let note = ref.kind == .note
        return ReaderAttachment(
            ref: ref, filename: note ? "\(ExportSheet.filename(item.displayTitle)).pdf" : filename(of: item),
            mimeType: note ? "application/pdf" : item.mime ?? "application/octet-stream",
            detail: note ? "Writing note" : item.typeName, byteCount: item.byteCount
        )
    }
}

extension ReaderModule {
    /// The Reader shows a book by its title, but whoever gets the file needs to know what it is.
    static func filename(of item: ReaderItem) -> String {
        let title = item.displayTitle
        guard let mime = item.mime, let type = UTType(mimeType: mime), let ending = type.preferredFilenameExtension else { return title }
        let written = (title as NSString).pathExtension.lowercased()
        return !written.isEmpty && UTType(filenameExtension: written) == type ? title : "\(title).\(ending)"
    }
}

extension ReaderModule: ModuleSearcher {
    public func search(_ query: String) async throws -> [SearchHit] {
        try await vault?.homeSearch(query).map { hit in
            SearchHit(
                module: .reader, itemID: hit.item.id.uuidString, title: hit.item.displayTitle,
                detail: hit.item.detail, snippet: hit.snippet, date: hit.item.updatedAt
            )
        } ?? []
    }
}

/// The app keeps this module fresh before it's opened, through `AppRefresh`, without showing it.
extension ReaderModule: ModuleRefresher {
    public func refreshAhead() async {
        await refresh()
    }
}
