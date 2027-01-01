import Foundation
import Testing
@testable import TotalityCore

@MainActor
@Suite(ScratchFolder())
struct SearchRecentsTests {
    let folder = ScratchFolder.root.appending(path: "recents-\(UUID().uuidString)")

    private func hit(_ id: String, _ module: ModuleID = .tasks) -> SearchHit {
        SearchHit(module: module, itemID: id, title: "Item " + id, snippet: "private words", date: nil)
    }

    @Test func keepsNewestFirstPerAccountWithoutSnippets() throws {
        let recents = SearchRecents(folder: folder)
        recents.record(hit("signed-out"))
        #expect(recents.items.isEmpty)
        recents.open(owner: "acct-1")
        recents.record(hit("a"))
        recents.record(hit("b", .reader))
        recents.record(hit("a"))
        #expect(recents.items.map(\.hit.itemID) == ["a", "b"])
        #expect(recents.items.allSatisfy { $0.hit.snippet == nil })
        for index in 0..<12 { recents.record(hit("n\(index)")) }
        #expect(recents.items.count == SearchRecents.limit)
        #expect(recents.items.first?.hit.itemID == "n11")

        let again = SearchRecents(folder: folder)
        again.open(owner: "acct-1")
        #expect(again.items.map(\.id) == recents.items.map(\.id))
        let other = SearchRecents(folder: folder)
        other.open(owner: "acct-2")
        #expect(other.items.isEmpty)
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let stored = try String(decoding: Data(contentsOf: folder.appending(path: "acct-1.json")), as: UTF8.self)
        #expect(!stored.contains("private words"))
    }

    @Test func signOutRemoveAndErase() {
        let recents = SearchRecents(folder: folder)
        recents.open(owner: "acct-1")
        recents.record(hit("a"))
        recents.record(hit("b"))
        recents.remove(recents.items[0].id)
        #expect(recents.items.map(\.hit.itemID) == ["a"])
        recents.close()
        #expect(recents.items.isEmpty)
        recents.record(hit("c"))
        recents.open(owner: "acct-1")
        #expect(recents.items.map(\.hit.itemID) == ["a"])
        recents.erase(owner: "acct-1")
        recents.open(owner: "acct-1")
        #expect(recents.items.isEmpty)
    }
}
