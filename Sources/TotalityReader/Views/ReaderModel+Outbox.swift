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

    /// Whether choosing the copy's version is offered: the original has to be here still, and the same kind of thing.
    public func canKeepCopy(_ copy: ReaderItem) -> Bool {
        (copy.kind == .note || copy.kind == .file) && items.contains { $0.id == copy.conflict?.original && $0.kind == copy.kind }
    }

    /// Settles a conflict. Keeping one version moves the other to Trash, where it can still be restored.
    /// Failure leaves both versions as they were, and the sheet says so.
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
                return false
            }
        case .keepOriginal:
            do {
                _ = try await vault.delete(copy.id)
                await load()
                return true
            } catch {
                return false
            }
        case .keepCopy:
            guard canKeepCopy(copy), items.contains(where: { $0.id == conflict.original }) else { return false }
            do {
                try await vault.useConflictCopy(copy.id)
                await load()
                await search()
                return true
            } catch {
                await load()
                return false
            }
        }
    }
}
