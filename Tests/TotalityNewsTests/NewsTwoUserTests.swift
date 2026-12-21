import Foundation
import Testing
import TotalityCore
@testable import TotalityNews

/// News two-user device case (docs/two-user-test-plan.md §§1–2; complements `NewsTwoUserTests` in NewsTests.swift).
/// §2 cases:
/// 1. Cross-key: B's key fails with `CryptoError.authenticationFailed` when reading A's sealed sources/saved articles.
/// 2. Forged swap: `NewsLibrary` seals one fixed library record per account (no multi-record swap table).
/// 3. Same-phone switch: second key cannot read A's saved articles or sources on the same directory store.
/// 4-5. Sharing / block: N/A (News subscriptions and saved articles are private per account).
@Suite struct NewsAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try FileBlobStore(directory: dir)
        let a = NewsLibrary(store: store, rootKey: try .generate())
        let b = NewsLibrary(store: store, rootKey: try .generate())
        let url = try #require(URL(string: "https://example.com/marigold"))
        let article = NewsArticle(title: "Marigold dispatch", summary: "Private saved article", source: "Example News", url: url, date: Date())
        _ = try await a.update { record in
            record.sources = []
            record.saved.append(article)
        }
        await #expect(throws: CryptoError.authenticationFailed) { try await b.read() }
        let readBack = try await a.read()
        #expect(readBack.sources.isEmpty)
        #expect(readBack.saved.map(\.title) == ["Marigold dispatch"])
    }
}
