import Foundation
import Testing
@testable import TotalityCore

private final class WidgetKeys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    var locked = false
    func load(_ name: String) throws -> Data? {
        if locked { throw KeyStoreError.unexpectedStatus(errSecInteractionNotAllowed) }
        return lock.withLock { items[name] }
    }
    func save(_ data: Data, as name: String) throws { lock.withLock { items[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { items.removeValue(forKey: name) } }
}

@Suite struct WidgetStoreTests {
    func snapshot(_ account: String = "a1") -> WidgetSnapshot {
        WidgetSnapshot(
            account: account, updatedAt: Date(), tasksToday: 2, unreadMessages: 5,
            lists: [.init(id: "p1", name: "Packing list", left: 3, items: [.init(title: "Pack traction cleats", detail: "Friday · 6:00 PM")])],
            groups: [.init(id: "!g:x", name: "Boulder crew", channels: [.init(name: "chat", unread: 2)])]
        )
    }

    @Test("The snapshot is sealed: the App Group file holds no titles or names")
    func sealed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widgets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WidgetStore(folder: folder, keys: WidgetKeys())
        try store.write(snapshot())
        let raw = String(decoding: try Data(contentsOf: folder.appendingPathComponent("snapshot")), as: UTF8.self)
        for secret in ["Packing", "cleats", "Boulder", "chat"] { #expect(!raw.contains(secret)) }
        guard case .ready(let read) = store.read(account: "a1") else { Issue.record("not ready"); return }
        #expect(read.sameContent(as: snapshot()))
    }

    @Test("Signed out, another account, nothing yet, and locked after a restart each read as such")
    func states() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widgets-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = WidgetKeys()
        let store = WidgetStore(folder: folder, keys: keys)
        #expect(store.read(account: nil) == .signedOut)
        #expect(store.read(account: "a1") == .updating)
        try store.write(snapshot())
        #expect(store.read(account: "a2") == .signedOut)
        keys.locked = true
        #expect(store.read(account: "a1") == .lockedAfterRestart)
        keys.locked = false
        store.clear()
        #expect(store.read(account: "a1") == .updating)
    }

    @Test("Group unread is the sum of its channels; the same content ignores the time")
    func sums() {
        let a = snapshot()
        #expect(a.groups.first?.unread == 2)
        let b = WidgetSnapshot(account: a.account, updatedAt: a.updatedAt.addingTimeInterval(60), tasksToday: 2, unreadMessages: 5,
                               lists: a.lists, groups: a.groups)
        #expect(a.sameContent(as: b))
    }
}

