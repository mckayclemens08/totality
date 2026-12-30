import CryptoKit
import Foundation

/// Account-local decrypted relations. Only authenticated ciphertext reaches disk.
/// Tombstones prevent delayed sync or a stale SDK snapshot from restoring purged text.
public final class MatrixEditStore: @unchecked Sendable {
    public struct Target: Codable, Hashable, Sendable {
        public let room: String
        public let event: String
        public init(_ room: String, _ event: String) { self.room = room; self.event = event }
    }

    private struct Revision: Codable { let json: String; let own: Bool }

    private struct State: Codable {
        var revisions: [Target: [String: Revision]] = [:]
        var removed: Set<Target> = []
        var pending: [Target: Set<String>] = [:]
        /// Every event known to have been an edit. Deleting a message deletes its edits too, and a deleted
        /// event no longer says what it was. Optional, because stores from before it was kept have none.
        var editEvents: Set<Target>?
    }

    private let lock = NSLock()
    private let file: URL
    private let onRemoval: @Sendable (Target) -> Void
    private let key: SymmetricKey
    private var state: State
    private var needsSave = false

    public init(file: URL, storeKey: Data, onRemoval: @escaping @Sendable (Target) -> Void = { _ in }) throws {
        self.onRemoval = onRemoval
        self.file = file
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: storeKey),
                                     info: Data("totality.matrix.edits.v1".utf8), outputByteCount: 32)
        if FileManager.default.fileExists(atPath: file.path) {
            let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
            state = try JSONDecoder().decode(State.self, from: AES.GCM.open(box, using: key))
        } else {
            state = State()
        }
    }

    private func save() {
        do {
            let box = try AES.GCM.seal(JSONEncoder().encode(state), using: key)
            guard let data = box.combined else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: file, options: .atomic)
            needsSave = false
        } catch {
            needsSave = true
            // A failed purge must never leave a readable older snapshot on restart.
            try? FileManager.default.removeItem(at: file)
        }
    }

    @discardableResult
    public func record(_ json: String, room: String, own: Bool) -> Bool {
        guard let event = MatrixTextEdit.target(json),
              let raw = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let id = raw["event_id"] as? String, id != event,
              raw["room_id"] == nil || raw["room_id"] as? String == room else { return false }
        let target = Target(room, event)
        return lock.withLock {
            if state.editEvents?.contains(Target(room, id)) != true {
                state.editEvents = (state.editEvents ?? []).union([Target(room, id)])
                needsSave = true
            }
            guard !state.removed.contains(Target(room, id)) else { return false }
            if state.removed.contains(target) {
                if own, state.pending[target, default: []].insert(id).inserted { save() }
                return false
            }
            guard state.revisions[target]?[id]?.json != json else { return false }
            state.revisions[target, default: [:]][id] = Revision(json: json, own: own)
            save()
            return true
        }
    }

    /// Whether this event was an edit of another message, which has no row of its own.
    public func wasEdit(_ target: Target) -> Bool {
        lock.withLock { state.editEvents?.contains(target) == true }
    }

    public func isRemoved(_ target: Target) -> Bool {
        lock.withLock { state.removed.contains(target) }
    }

    public func resolve(_ target: Target, original: String, sender: String) -> (text: String, edited: Bool)? {
        lock.withLock {
            guard !state.removed.contains(target) else { return nil }
            return MatrixTextEdit.body(original: original, replacements: state.revisions[target].map { $0.values.map(\.json) } ?? [],
                                       room: target.room, event: target.event, sender: sender)
        }
    }

    /// The words of a message found by the search kept on this iPhone, when no timeline has the event, as offline.
    /// The same rules hold: a deleted message or an edit's own event has no words, and only an edit that was seen
    /// arriving here is believed.
    public func resolveSaved(_ target: Target, body: String, sender: String, isEdited: Bool) -> String? {
        guard !wasEdit(target) else { return nil }
        let original: [String: Any] = [
            "type": "m.room.message", "event_id": target.event, "sender": sender, "content": ["msgtype": "m.text", "body": body],
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: original),
              let found = resolve(target, original: String(decoding: json, as: UTF8.self), sender: sender),
              found.edited || !isEdited else { return nil }
        return found.text
    }

    public func remove(_ target: Target, own: Bool, expired: Bool = false) {
        let inserted = lock.withLock {
            guard state.removed.insert(target).inserted else { return false }
            let revisions = state.revisions.removeValue(forKey: target) ?? [:]
            // Your own revisions are cleaned up whoever deleted the message, a moderator included.
            var mine = Set(revisions.filter { $0.value.own }.keys)
            if own && expired { mine.insert(target.event) }
            if !mine.isEmpty { state.pending[target] = mine }
            for key in state.revisions.keys where key.room == target.room {
                state.revisions[key]?.removeValue(forKey: target.event)
            }
            save()
            return true
        }
        if inserted { onRemoval(target) }
    }

    public var pending: [Target: Set<String>] {
        lock.withLock {
            if needsSave { save() }
            return state.pending
        }
    }

    /// Keep failed IDs even when a later history fetch no longer returns them.
    public func finish(_ target: Target, attempted: Set<String>, failed: Set<String>, fetched: Bool) {
        lock.withLock {
            var remaining = state.pending[target] ?? []
            remaining.subtract(attempted)
            remaining.formUnion(failed)
            for id in attempted.subtracting(failed) {
                state.removed.insert(Target(target.room, id))
                if id != target.event { state.editEvents = (state.editEvents ?? []).union([Target(target.room, id)]) }
            }
            state.pending[target] = fetched && remaining.isEmpty ? nil : remaining
            save()
        }
    }
}
