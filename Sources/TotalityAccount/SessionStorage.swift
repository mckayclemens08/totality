import Auth
import Foundation
import TotalityCore

/// Keeps the login session in the Keychain, so tokens never sit in plain files.
final class SessionStorage: AuthLocalStorage, @unchecked Sendable {
    private let store: any KeyStore
    private let lock = NSLock()
    private var removed = false

    init(store: any KeyStore) { self.store = store }

    /// Whether the session was taken out since the app opened, as when the account server says it's over. A
    /// Keychain that can't be read leaves this false.
    var wasRemoved: Bool { lock.withLock { removed } }

    func store(key: String, value: Data) throws {
        try store.save(value, as: key)
        lock.withLock { removed = false }
    }

    func retrieve(key: String) throws -> Data? {
        try store.load(key)
    }

    func remove(key: String) throws {
        try store.delete(key)
        lock.withLock { removed = true }
    }
}

/// Keeps a session in memory only: a password sign-in that still needs its code, or a password being checked.
final class MemorySessionStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    func store(key: String, value: Data) throws { lock.withLock { values[key] = value } }
    func retrieve(key: String) throws -> Data? { lock.withLock { values[key] } }
    func remove(key: String) throws { lock.withLock { values[key] = nil } }
}
