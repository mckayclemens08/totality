import Foundation
import Testing
import TotalityCore
@testable import TotalityWeb

/// Web two-user device case (docs/two-user-test-plan.md §§1–2; complements `WebTwoUserTests` in `WebVaultTests.swift:179`).
/// §2 cases:
/// 1. Cross-key: B's key fails with `CryptoError.authenticationFailed` on A's history identifier and `store` refuses A's sealed bookmark.
/// 2. Forged ID swap: relabeling B's sealed bookmark with A's ID fails with `CryptoError.authenticationFailed` without changing A's bookmarks.
/// 3. Same-phone switch: second key sees empty `history(for:)` and empty `bookmarks()`.
/// 4-5. Page link sharing / blocking: shared links travel as ordinary chat URLs; blocking settings stay sealed per account in `WebVault`.
@Suite struct WebAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let store = MemoryBlobStore()
        let a = WebVault(store: store, rootKey: try .generate())
        let b = WebVault(store: store, rootKey: try .generate())
        let url = try #require(URL(string: "https://example.org/trail"))
        try await a.saveHistory([WebVisit(title: "Trail", url: url, date: Date())], for: "alice")
        try await a.save(WebBookmark(title: "Marigold ref", url: url))
        #expect(try await b.history(for: "sam").isEmpty)
        #expect(try await b.bookmarks().isEmpty)
        await #expect(throws: CryptoError.authenticationFailed) { try await b.history(for: "alice") }
        #expect(try await a.history(for: "alice").count == 1)
    }

    @Test func anotherPersonCantReadOrSwapBookmarks() async throws {
        let a = WebVault(store: MemoryBlobStore(), rootKey: try .generate())
        let b = WebVault(store: MemoryBlobStore(), rootKey: try .generate())

        let bookmarkA = WebBookmark(title: "Marigold ref", url: try #require(URL(string: "https://example.com/marigold")))
        try await a.save(bookmarkA)
        let sealedA = try #require(try await a.sealedObject(bookmarkA.id))

        await #expect(throws: CryptoError.authenticationFailed) { try await b.store(sealedA, ifLocalHash: nil) }
        #expect(try await b.bookmarks().isEmpty)

        let bookmarkB = WebBookmark(title: "Juniper ref", url: try #require(URL(string: "https://example.com/juniper")))
        try await b.save(bookmarkB)
        let sealedB = try #require(try await b.sealedObject(bookmarkB.id))
        let swapped = SealedObject(id: bookmarkA.id, kind: sealedA.kind, meta: sealedB.meta, body: sealedB.body)
        await #expect(throws: CryptoError.authenticationFailed) { try await a.store(swapped, ifLocalHash: sealedA.hash) }
        #expect(try await a.bookmarks().map(\.title) == ["Marigold ref"])
    }
}
