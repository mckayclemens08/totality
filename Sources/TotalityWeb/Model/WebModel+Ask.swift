import Foundation

extension WebModel {
    /// One search the person approved in Ask Totality, with their safe-search setting. Nothing is saved
    /// to history and no tab opens.
    public func searchForAsk(_ query: String) async throws -> [WebResult] {
        guard let client = askClient else { throw WebSearchError.signedOut }
        return try await client.search(query, category: .web, page: 1, safety: safety).results
    }
}
