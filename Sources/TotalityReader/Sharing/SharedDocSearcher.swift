import Foundation
import TotalityCore

/// Shared docs in the home search, in the Reader's group. It reads what's already open on this device.
public struct SharedDocSearcher: ModuleSearcher {
    public let module = ModuleID.reader
    public let kinds: Set<ContentKind> = []
    private static let prefix = "shared:"
    private let find: @Sendable (String) async -> [SearchHit]

    @MainActor public init(model: SharedDocsModel) {
        find = { [weak model] query in await model?.searchHits(query) ?? [] }
    }

    public func search(_ query: String) async throws -> [SearchHit] { await find(query) }

    static func itemID(room: String) -> String { prefix + room }

    /// The room a result came from, or nil for one that isn't a shared doc.
    public static func room(from itemID: String) -> String? {
        itemID.hasPrefix(prefix) ? String(itemID.dropFirst(prefix.count)) : nil
    }
}

extension SharedDocsModel {
    /// Every word must appear in the title or the text, as in the Reader's own search.
    func searchHits(_ query: String) -> [SearchHit] {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return [] }
        return docs.compactMap { doc in
            guard isStillIn(doc.room) else { return nil }
            let text = doc.text
            guard terms.allSatisfy({ SearchText.find($0, in: doc.displayTitle) != nil || SearchText.find($0, in: text) != nil })
            else { return nil }
            let first = terms.lazy.compactMap { SearchText.find($0, in: text) }.first
            return SearchHit(
                module: .reader, itemID: SharedDocSearcher.itemID(room: doc.room), title: doc.displayTitle,
                detail: "Shared", snippet: first.map { SearchText.excerpt(of: text, around: $0) }
            )
        }
    }
}
