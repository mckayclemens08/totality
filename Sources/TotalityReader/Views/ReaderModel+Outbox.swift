import Foundation
import TotalityCore

extension ReaderModel: OutboxSource {
    /// Conflict copies still waiting for a choice. Journal copies stay in the journal.
    public var conflictCopies: [ReaderItem] {
        items.filter { $0.conflict != nil && $0.journal == nil }
    }

    public func conflictTitle(_ copy: ReaderItem) -> String {
        if let original = items.first(where: { $0.id == copy.conflict?.original }) { return original.displayTitle }
        let suffix = " (conflict copy)"
        let title = copy.displayTitle
        return title.hasSuffix(suffix) ? String(title.dropLast(suffix.count)) : title
    }

    public var outboxItems: [OutboxItem] {
        conflictCopies.map { copy in
            OutboxItem(id: copy.id.uuidString, module: .reader, title: conflictTitle(copy), detail: "Reader · Two versions", state: .needsReview)
        }
    }

    public func retryOutbox(_ id: String) async {}
    public func cancelOutbox(_ id: String) async {}

    public func reviewOutbox(_ id: String) -> Bool {
        guard let uuid = UUID(uuidString: id), conflictCopies.contains(where: { $0.id == uuid }) else { return false }
        requestedConflict = uuid
        return true
    }

    public enum ConflictChoice: Sendable { case keepBoth, keepCopy, keepOriginal }

    /// Whether choosing the copy's version is offered: only a note's words can move into the original.
    public func canKeepCopy(_ copy: ReaderItem) -> Bool {
        copy.kind == .note && items.contains { $0.id == copy.conflict?.original && $0.kind == .note }
    }

    /// Settles a conflict. Keeping one version moves the other to Trash, where it can still be restored.
    @discardableResult
    public func resolve(_ copy: ReaderItem, choosing choice: ConflictChoice) async -> Bool {
        guard let conflict = copy.conflict else { return false }
        switch choice {
        case .keepBoth:
            do {
                try await vault.settleConflict(copy.id)
                await load()
                return true
            } catch {
                notice = "That choice couldn't be saved. Try again."
                return false
            }
        case .keepOriginal:
            await delete(copy)
            return !items.contains { $0.id == copy.id }
        case .keepCopy:
            guard canKeepCopy(copy), let original = items.first(where: { $0.id == conflict.original }) else { return false }
            do {
                let words = try await loadNote(copy.id)
                guard await saveNote(original.id, title: original.title, body: words) else { return false }
                await delete(copy)
                return true
            } catch {
                notice = "That version couldn't be opened. Try again."
                return false
            }
        }
    }
}
