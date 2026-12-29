import CryptoKit
import Foundation
import TotalityCore

/// Recovery keys kept for the person, in the one Keychain store that iCloud Keychain may carry to their other
/// devices (owner, 2026-12-25; docs/simpler-setup.md). They never go to Totality's servers. Each is kept under
/// its account and a hash of itself, so two devices that both made one can't overwrite each other's.
public struct SavedRecoveryKeys: Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let key: Data
        let username: String?
        /// Nil for a key the person typed in.
        let madeAt: Date?

        var recovery: RecoveryKey? { try? RecoveryKey(bytes: key) }
    }

    /// The Keychain said yes but the key can't be read back, or it said no.
    struct NotKept: Error {}

    private let store: any ListableKeyStore

    public init(store: any ListableKeyStore) {
        self.store = store
    }

    static func name(_ account: String, _ recovery: RecoveryKey) -> String {
        "\(account)/" + SHA256.hash(data: recovery.bytes).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func entries(where matches: (String) -> Bool = { _ in true }) -> [(name: String, entry: Entry)] {
        ((try? store.names()) ?? []).filter(matches).compactMap { name in
            guard let data = try? store.load(name), let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
            return (name, entry)
        }
    }

    private func newest(_ entries: [(name: String, entry: Entry)]) -> RecoveryKey? {
        entries.max { ($0.entry.madeAt ?? .distantPast) < ($1.entry.madeAt ?? .distantPast) }?.entry.recovery
    }

    /// The one kept here that opens this account's backup.
    func opening(_ backup: KeyBackup, account: String) -> RecoveryKey? {
        entries { $0.hasPrefix(account + "/") }.lazy.compactMap(\.entry.recovery).first { backup.opens(with: $0) }
    }

    func hasAny(account: String) -> Bool {
        !entries { $0.hasPrefix(account + "/") }.isEmpty
    }

    /// The very one this device used before, which is never picked by its date: another device's failed try could
    /// have a later one.
    func named(_ name: String, account: String) -> RecoveryKey? {
        guard name.hasPrefix(account + "/") else { return nil }
        return entries { $0 == name }.first?.entry.recovery
    }

    /// For someone who isn't signed in and forgot their password: the one this device used, then the newest.
    func newest(username: String, preferring used: String?) -> RecoveryKey? {
        let theirs = entries().filter { $0.entry.username == username }
        return theirs.first { $0.name == used }?.entry.recovery ?? newest(theirs)
    }

    /// Reads it back, because a key that wasn't really kept would lock its backup for good.
    func save(_ recovery: RecoveryKey, account: String, username: String?, madeAt: Date?) throws {
        let name = Self.name(account, recovery)
        let kept = (try? store.load(name)).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
        let entry = Entry(key: recovery.bytes, username: username ?? kept?.username, madeAt: madeAt ?? kept?.madeAt)
        guard entry != kept else { return }
        do { try store.save(try JSONEncoder().encode(entry), as: name) } catch { throw NotKept() }
        guard let read = try? store.load(name), let back = try? JSONDecoder().decode(Entry.self, from: read), back.key == recovery.bytes else {
            throw NotKept()
        }
    }

    /// Removes one saved recovery key for this account without touching any others.
    func remove(_ recovery: RecoveryKey, account: String) {
        try? store.delete(Self.name(account, recovery))
    }

    /// An account only ever has one backup. Once this device has joined it, keys from tries that never landed open nothing.
    func removeOthers(account: String, than recovery: RecoveryKey) {
        for name in (try? store.names()) ?? [] where name.hasPrefix(account + "/") && name != Self.name(account, recovery) {
            try? store.delete(name)
        }
    }
}
