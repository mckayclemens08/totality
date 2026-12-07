import Foundation
import TotalityCore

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
