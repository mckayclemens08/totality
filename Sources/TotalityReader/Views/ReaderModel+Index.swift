import Foundation

/// Per-model incremental cache of `[[wikilinks]]` and `#tags` without modifying `ReaderModel.swift`.
@MainActor
private final class NoteLinkIndexBox {
    let index = NoteLinkIndex()
}

@MainActor
private let indexRegistry = NSMapTable<ReaderModel, NoteLinkIndexBox>.weakToStrongObjects()

extension ReaderModel {
    /// This model's incremental link and tag index.
    public var noteIndex: NoteLinkIndex {
        if let box = indexRegistry.object(forKey: self) {
            return box.index
        }
        let box = NoteLinkIndexBox()
        indexRegistry.setObject(box, forKey: self)
        return box.index
    }

    /// Synchronizes the incremental link & tag index with the current library, reading only new or changed docs.
    @discardableResult
    public func syncNoteIndex() async throws -> NoteLinkIndex.SyncStats {
        let vault = self.vault
        return try await noteIndex.sync(items: items) { id in
            guard let data = try? await vault.body(of: id) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Backlinks to `id` served from the incremental index (including duplicate-title disambiguation).
    public func indexedBacklinks(to id: UUID) async throws -> [WikiLinks.Backlink] {
        #if DEBUG
        if writingSample(id) != nil { return Self.writingSampleBacklinks() }
        #endif
        _ = try await syncNoteIndex()
        return await noteIndex.backlinks(to: id, in: items)
    }

    /// All `#tags` across Markdown docs, sorted by frequency then name.
    public func allTags() async throws -> [NoteLinkIndex.TagSummary] {
        _ = try await syncNoteIndex()
        return await noteIndex.tags(in: items)
    }

    /// All docs matching `tag` (`#` prefix optional).
    public func notes(withTag tag: String) async throws -> [ReaderItem] {
        _ = try await syncNoteIndex()
        return await noteIndex.notes(withTag: tag, in: items)
    }

    /// Immediately updates the incremental index entry for an open doc after saving.
    public func recordIndexedNote(_ item: ReaderItem, markdown: String) async {
        await noteIndex.update(item: item, markdown: markdown)
    }

    /// Other docs that share the same normalized title as `item`, for duplicate-title disambiguation.
    public func duplicateTitleSiblings(of item: ReaderItem) -> [ReaderItem] {
        guard item.kind == .note, !item.title.isEmpty else { return [] }
        return WikiLinks.candidates(for: item.title, in: items, near: item.folderID).filter { $0.id != item.id }
    }
}
