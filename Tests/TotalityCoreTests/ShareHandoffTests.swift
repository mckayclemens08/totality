import Foundation
import Testing
@testable import TotalityCore

private final class Keys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    func load(_ name: String) throws -> Data? { lock.withLock { items[name] } }
    func save(_ data: Data, as name: String) throws { lock.withLock { items[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { items.removeValue(forKey: name) } }
}

@Suite struct ShareHandoffTests {
    func handoff() -> (ShareHandoff, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
        return (ShareHandoff(folder: folder, keys: Keys()), folder)
    }

    @Test("Channels and links are sealed: the shared folder holds no names, links or words")
    func sealed() throws {
        let (handoff, folder) = handoff()
        defer { try? FileManager.default.removeItem(at: folder) }
        try handoff.writeDirectory(ShareDirectory(account: "a1", channels: [ShareChannel(room: "!r:x", group: "Boulder crew", name: "chat", members: 8)]))
        try handoff.enqueue(SharedLink(account: "a1", url: URL(string: "https://fieldnotes.example/flatirons"), title: "A winter walk", selection: "Start at Chautauqua"))
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let text = String(decoding: try Data(contentsOf: folder.appendingPathComponent(name)), as: UTF8.self)
            for secret in ["Boulder", "fieldnotes", "winter", "Chautauqua", "!r:x"] { #expect(!text.contains(secret)) }
        }
        #expect(handoff.directory(account: "a1")?.channels.map(\.name) == ["chat"])
        #expect(handoff.pendingLinks(account: "a1").map(\.title) == ["A winter walk"])
    }

    @Test("Another account sees neither the channels nor the links")
    func perAccount() throws {
        let (handoff, folder) = handoff()
        defer { try? FileManager.default.removeItem(at: folder) }
        try handoff.writeDirectory(ShareDirectory(account: "a1", channels: []))
        try handoff.enqueue(SharedLink(account: "a1", url: nil, title: "Note", selection: "words"))
        #expect(handoff.directory(account: "a2") == nil)
        #expect(handoff.pendingLinks(account: "a2").isEmpty)
    }

    @Test("Removing a link drops it; clearing the directory leaves other accounts' saved links")
    func removeAndClear() throws {
        let (handoff, folder) = handoff()
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = SharedLink(account: "a1", url: URL(string: "https://example.com"), title: "One", selection: nil)
        try handoff.enqueue(link)
        handoff.remove(link.id)
        #expect(handoff.pendingLinks(account: "a1").isEmpty)
        try handoff.enqueue(SharedLink(account: "a1", url: nil, title: "Kept", selection: "words"))
        try handoff.writeDirectory(ShareDirectory(account: "a1", channels: []))
        handoff.clearDirectory()
        #expect(handoff.directory(account: "a1") == nil)
        #expect(handoff.pendingLinks(account: "a1").map(\.title) == ["Kept"])
    }

    @Test("A saved page's note holds the link and the selected words as a quote")
    func noteBody() {
        let link = SharedLink(account: "a1", url: URL(string: "https://fieldnotes.example/flatirons"), title: "A winter walk",
                              selection: "Start early.\nBring cleats.")
        #expect(link.noteBody == "https://fieldnotes.example/flatirons\n\n> Start early.\n> Bring cleats.")
    }
}
