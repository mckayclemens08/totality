import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

struct GroupSearchTests {
    private let proofs = GroupChannel(room: "!proofs", name: "proofs", order: 0)
    private var sample: SearchRow {
        SearchRow(.messages, channel: proofs, event: "$sample", author: "ana", date: .now,
                  text: "Café menus — try linen paper", parent: "$menus")
    }

    @Test func documentTitleAndBodyAreSearchableOnlyInTheLiveSession() async throws {
        let worker = SearchSession()
        let history = SharedRoomHistory(events: [.post(id: "$draft", sender: "ana", date: .now, body: "Draft")],
                                        members: [], isEncrypted: true)
        let export = GroupDocExport(title: "Paper stock", fileExtension: "md", text: "Linen finish", attachments: [])
        await worker.addDocument(room: "!guide", export: export, history: history)
        let result = await worker.results("stock linen", limits: [:])
        #expect(result.hits[.documents]?.first?.id.room == "!guide")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GroupSearchStore(directory: root, storeKey: Data(repeating: 4, count: 32))
        try await worker.commit(to: store, group: "!studio")
        #expect(try await store.load("!studio").rows.isEmpty)
    }

    @Test func partialTermsIgnoreCaseAccentsAndPunctuation() {
        #expect(SearchRow.tokens(" CAFÉ, linen! ") == ["cafe", "linen"])
        #expect(sample.matches(SearchRow.tokens("pap cafe")))
        #expect(!sample.matches(SearchRow.tokens("paper cotton")))
        #expect(!sample.matches(SearchRow.tokens("…")))
    }

    @Test func transcriptRevalidatesEditsAndRoomBeforeReusingWords() async throws {
        let original = sample
        let builder = TranscriptIndex(channel: proofs, previous: [original.id: original])
        let lines = [proofs.room, "!private"].map {
            TranscriptLine(room: $0, event: original.id.event, text: "Cotton paper", sender: original.author,
                           date: original.date, thread: original.parent)
        }
        let rows = await builder.rows(for: lines)
        #expect(rows.count == 1)
        let updated = try #require(rows.first)
        #expect(updated.matches(["cotton"]))
        #expect(!updated.matches(["linen"]))
        let empty = await builder.rows(for: [])
        #expect(empty.isEmpty)
    }

    @Test func fiveMostRecentDistinctQueries() {
        var index = SearchIndex()
        for term in ["proofs", "menus", "ink", "linen", "paper", "stock", "  INK ", " "] {
            index.remember(term)
        }
        #expect(index.recent == ["INK", "stock", "paper", "linen", "menus"])
    }

    @Test func sealedAndScopedToGroupAndAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = Data(repeating: 7, count: 32)
        let ana = root.appendingPathComponent("ana")
        let store = GroupSearchStore(directory: ana, storeKey: key)
        var index = SearchIndex()
        index.remember("linen finish")
        index.replace(proofs.room, with: [sample])
        try await store.save(index, in: "!studio")
        let file = try #require(FileManager.default.contentsOfDirectory(at: ana, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).first)
        let bytes = try Data(contentsOf: file)
        #expect(bytes.range(of: Data("linen finish".utf8)) == nil)
        #expect(bytes.range(of: Data("try linen paper".utf8)) == nil)
        let reopened = GroupSearchStore(directory: ana, storeKey: key)
        #expect(try await reopened.load("!studio").rows[sample.id]?.parent == "$menus")
        #expect(try await reopened.load("!studio").recent == ["linen finish"])
        await #expect(throws: (any Error).self) {
            try await GroupSearchStore(directory: ana, storeKey: Data(repeating: 8, count: 32)).load("!studio")
        }
        let other = GroupSearchStore(directory: root.appendingPathComponent("jordan"), storeKey: key)
        #expect(try await other.load("!studio").recent.isEmpty)
        #expect(try await store.load("!press").recent.isEmpty)
        try await store.save(index, in: "!press")
        await store.leave("!studio")
        #expect(try await reopened.load("!studio").recent.isEmpty)
        #expect(try await reopened.load("!studio").rows.isEmpty)
        #expect(try await store.load("!press").recent.count == 1)
        var cleared = try await store.load("!press")
        cleared.recent.removeAll()
        try await store.save(cleared, in: "!press")
        #expect(try await reopened.load("!press").recent.isEmpty)
        #expect(try await reopened.load("!press").rows.count == 1)
        store.signOut()
        #expect(!FileManager.default.fileExists(atPath: ana.path))
        await #expect(throws: CancellationError.self) { try await store.save(index, in: "!press") }
    }

    @Test func redactionWinsOverDelayedPage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GroupSearchStore(directory: root, storeKey: Data(repeating: 9, count: 32))
        var page = SearchIndex()
        page.replace(proofs.room, with: [sample])
        page.remember("menus")
        try await store.save(page, in: "!studio")
        await store.redact(room: "!other", event: sample.id.event)
        #expect(try await store.load("!studio").rows.count == 1)
        await store.redact(room: proofs.room, event: sample.id.event)
        #expect(try await store.load("!studio").rows.isEmpty)
        try await store.save(page, in: "!studio")
        #expect(try await store.load("!studio").rows.isEmpty)
        #expect(try await store.load("!studio").recent == ["menus"])
    }

    @MainActor @Test func switchingAccountsClosesOldStoreAndWipesRecents() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = UUID()
        let model = GroupsModel(rooms: FakeRooms(), accountID: owner, cacheRoot: root)
        let key = Data(repeating: 5, count: 32)
        let store = GroupSearchStore(directory: root, storeKey: key)
        model.searchStorage = { store }
        var index = SearchIndex()
        index.replace(proofs.room, with: [sample])
        index.remember("linen")
        try await store.save(index, in: "!studio")
        model.clearSearch(account: UUID().uuidString)
        #expect(try await store.load("!studio").recent == ["linen"])
        model.clearSearch(account: owner.uuidString)
        #expect(model.searchStorage == nil)
        let reopened = GroupSearchStore(directory: root, storeKey: key)
        let cleared = try await reopened.load("!studio")
        #expect(cleared.rows.isEmpty && cleared.recent.isEmpty)
        await #expect(throws: CancellationError.self) { try await store.save(index, in: "!studio") }
    }

    @Test func moduleRowsAreRemovedByUUIDOrCarrierIncludingTopicReplies() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = Data(repeating: 2, count: 32)
        let store = GroupSearchStore(directory: root, storeKey: key)
        for kind in [SearchRow.Kind.wiki, .calendar, .forum] {
            let id = UUID()
            let row = SearchRow(kind, channel: proofs, event: id.uuidString, author: "ana", date: .now,
                                text: "Studio hours", events: ["$original", "$edit"])
            var rows = [row]
            if kind == .forum {
                rows.append(SearchRow(kind, channel: proofs, event: UUID().uuidString, author: "sam",
                                      date: .now, text: "Friday", parent: id.uuidString))
            }
            for carrier in [true, false] {
                var index = try await store.load("!studio")
                index.replace(proofs.room, with: rows)
                try await store.save(index, in: "!studio")
                if carrier { await store.redact(room: proofs.room, event: "$edit") }
                else { await store.removeItem(id, channel: proofs.room, group: "!studio") }
                #expect(try await store.load("!studio").rows.isEmpty)
            }
        }
    }

    @Test func unrelatedGroupIsNeverOpenedDuringRedactionAfterRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = Data(repeating: 3, count: 32)
        let store = GroupSearchStore(directory: root, storeKey: key)
        var index = SearchIndex()
        index.replace(proofs.room, with: [sample])
        try await store.save(index, in: "!studio")
        let original = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let other = GroupChannel(room: "!print", name: "print", order: 0)
        let row = SearchRow(.messages, channel: other, event: sample.id.event, author: "sam", date: .now, text: "Paper")
        var separate = SearchIndex()
        separate.replace(other.room, with: [row])
        try await store.save(separate, in: "!press")
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let name = try #require(files.first { !original.contains($0) })
        let unrelated = root.appendingPathComponent(name)
        let sentinel = Data([1, 2, 3])
        try sentinel.write(to: unrelated)
        let reopened = GroupSearchStore(directory: root, storeKey: key)
        await reopened.redact(room: proofs.room, event: sample.id.event)
        #expect(try await reopened.load("!studio").rows.isEmpty)
        #expect(try Data(contentsOf: unrelated) == sentinel)
    }

    @MainActor @Test func fetchAndLockedFailuresContinueAndRetry() async throws {
        let forum = GroupChannel(room: "!forum", name: "forum", order: 0, kind: .forum)
        let locked = GroupChannel(room: "!locked", name: "locked", order: 1)
        let channels = [forum, locked, proofs]
        var failures = SearchFailures()
        var visited: [String] = []
        try await SearchFailures.scan(channels) { channel in
            visited.append(channel.room)
            if channel == forum { throw SharedRoomError.notAllowed }
            return channel == locked
        } failed: { failures.record($0.name) }
        #expect(visited == channels.map(\.room))
        #expect(failures.sources == ["forum", "locked"])
        failures = SearchFailures()
        try await SearchFailures.scan(channels) { _ in false } failed: { failures.record($0.name) }
        #expect(failures.sources.isEmpty)
    }

    @Test func timedRowsExpireAndAreNeverSealed() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GroupSearchStore(directory: root, storeKey: Data(repeating: 4, count: 32))
        let worker = SearchSession()
        let expiry = Date.now.addingTimeInterval(3600)
        let timed = SearchRow(.messages, channel: proofs, event: "$timed", author: "ana", date: .now,
                              text: "Linen", expires: expiry)
        await worker.append([timed])
        await worker.append([sample])
        let first = await worker.results("linen", limits: [.messages: 1])
        #expect(first.count == 2 && first.more.contains(.messages))
        try await worker.commit(to: store, group: "!studio")
        #expect(try await store.load("!studio").rows[timed.id] == nil)
        let later = await worker.results("linen", limits: [:], now: expiry)
        #expect(later.hits[.messages]?.map(\.id) == [sample.id])
    }
}
