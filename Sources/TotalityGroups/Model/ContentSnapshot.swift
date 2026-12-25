import Foundation

/// Late-joiner snapshots and history gaps for one tab room's replay.
/// A snapshot is accepted once, from one admin, only after every part arrives. A complete, valid snapshot
/// covers the gaps (undecryptable events) before its first part, never gaps after it.
struct ContentSnapshot: Sendable {
    struct Parts {
        let sender: String
        let count: Int
        let start: Int
        var events: [String] = []
        var chunks: [Int: Data] = [:]
    }
    private(set) var pending: [UUID: Parts] = [:]
    private(set) var completedEvents: [String] = []
    private var finished = Set<UUID>()
    private var position = 0
    private var lastUnreadable: Int?
    private var covered = -1
    private var bad = false

    /// Call once per history event, before handling it.
    mutating func step() { position += 1 }

    /// The current event couldn't be read on this device.
    mutating func unreadable() { lastUnreadable = position }

    /// A completed snapshot whose contents didn't validate.
    mutating func rejected() { bad = true }

    /// Whether anything this device should have read is still missing.
    var hasGap: Bool { bad || !pending.isEmpty || (lastUnreadable.map { $0 > covered } ?? false) }

    /// Adds one part. When the last part arrives, returns the whole snapshot and marks earlier gaps covered,
    /// so a caller that then finds the contents invalid must call `rejected()`.
    mutating func add(id: UUID?, part: Int?, parts: Int?, chunk: Data?, sender: String, event: String? = nil) -> Data? {
        guard let id, !finished.contains(id), let part,
              let count = parts, let bytes = chunk else { return nil }
        if pending[id] == nil { pending[id] = Parts(sender: sender, count: count, start: position) }
        guard pending[id]?.sender == sender, pending[id]?.count == count,
              pending[id]?.chunks[part] == nil else { return nil }
        if let event { pending[id]?.events.append(event) }
        pending[id]?.chunks[part] = bytes
        guard pending[id]?.chunks.count == count, let parts = pending.removeValue(forKey: id) else { return nil }
        completedEvents = parts.events
        finished.insert(id)
        var data = Data()
        for index in 1...count {
            guard let bytes = parts.chunks[index] else { bad = true; return nil }
            data.append(bytes)
        }
        covered = max(covered, parts.start)
        return data
    }

    /// 17,700 bytes become 23,600 base64 characters, leaving room for the JSON envelope.
    static func parts(_ entries: some Encodable, following links: HandoverLinks? = nil) throws -> [String] {
        let encoded = try JSONEncoder().encode(entries)
        let data = links?.apply(encoded) ?? encoded
        let id = UUID()
        let size = 17_700
        let parts = (data.count + size - 1) / size
        return try (0..<parts).map { index in
            let start = index * size
            let bytes = data[start..<min(start + size, data.count)]
            return try ForumPost(kind: .contentSnapshot, id: id, part: index + 1, parts: parts, chunk: bytes).encoded()
        }
    }
}
