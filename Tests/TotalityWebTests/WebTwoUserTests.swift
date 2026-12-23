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

    @MainActor @Test func aClosedModelHoldsNothing() async throws {
        let vault = WebVault(store: MemoryBlobStore(), rootKey: try .generate())
        let url = try #require(URL(string: "https://example.org/trail"))
        try await vault.saveHistory([WebVisit(title: "Trail", url: url, date: Date())], for: "alice")
        try await vault.save(WebBookmark(title: "Marigold ref", url: url))
        let model = WebModel(client: nil, vault: vault)
        await model.use(account: "alice")
        #expect(model.history.count == 1 && model.bookmarks.count == 1)
        await model.stopForKeyChange()
        #expect(model.history.isEmpty && model.bookmarks.isEmpty && model.downloads.isEmpty && model.tabs.count == 1)
    }

    /// Leaving empties what's on screen, never what the account kept, and a page of theirs that reports in
    /// late adds nothing to the next account's history.
    @MainActor @Test func leavingKeepsTheSavedTabsAndNothingReachesTheNextAccount() async throws {
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let url = try #require(URL(string: "https://example.org/trail"))
        let tab = WebSavedTabs.Tab(id: UUID(), url: url, title: "Trail")
        let vault = WebVault(store: store, rootKey: key)
        try await vault.saveTabs(WebSavedTabs(tabs: [tab], current: tab.id), for: "alice")
        let model = WebModel(client: nil, vault: vault)
        await model.use(account: "alice")
        model.newTab()
        let left = model.tabs[0]
        model.select(left)
        let page = try #require(left.page)
        await model.use(account: "bob")
        page.onVisit?(url, "Trail")
        #expect(model.history.isEmpty && model.tabs.count == 1 && model.tabs[0].address == nil)
        await model.stopForKeyChange()
        // Longer than the pause before tabs are saved.
        try await Task.sleep(for: .seconds(1))
        let again = WebVault(store: store, rootKey: key)
        #expect(try await again.savedTabs(for: "alice").tabs.map(\.url) == [url])
        #expect(try await again.savedTabs(for: "bob").tabs.isEmpty)
        #expect(try await again.history(for: "bob").isEmpty)
    }
}
