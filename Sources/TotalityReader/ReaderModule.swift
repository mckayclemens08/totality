import Foundation
import TotalityCore
import UniformTypeIdentifiers

/// The Reader's entry in the registry.
public struct ReaderModule: ContentProvider {
    public let module = ModuleID.reader
    public let kinds: Set<ContentKind> = [.note, .file]
    private let vault: ReaderVault?
    private let refresh: @Sendable () async -> Void

    /// `refresh` brings the library up to date, quietly.
    public init(vault: ReaderVault? = nil, refresh: @escaping @Sendable () async -> Void = {}) {
        self.vault = vault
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
        return Self.ref(try await vault.importFile(data, filename: filename))
    }
}

extension ReaderModule: ReaderAttachmentSource {
    public func mailAttachments() async throws -> [ReaderAttachment] {
        guard let vault else { throw ReaderError.closed }
        return try await vault.mailAttachments()
    }

    public func copy(_ item: ReaderAttachment) async throws -> URL {
        guard let vault else { throw ReaderError.closed }
        let place = try ReaderCopies.place(named: item.filename)
        do {
            if item.makesPDF {
                try await mailAttachment(item, maxBytes: ReaderAttachment.largest).write(to: place, options: .completeFileProtectionUnlessOpen)
            } else {
                let file = try await vault.attachmentFile(item)
                try await Task.detached { try file.write(to: place) }.value
            }
            return place
        } catch {
            ReaderCopies.remove(place)
            throw error as? ReaderError == .notFound ? ReaderAttachmentError.missing : error
        }
    }

    public func mailAttachment(_ item: ReaderAttachment, maxBytes: Int) async throws -> Data {
        guard let vault else { throw ReaderError.closed }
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
        try await vault?.search(query).map { hit in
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
