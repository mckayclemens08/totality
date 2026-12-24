import Auth
import Foundation
import TotalityCore

/// Keeps the login session in the Keychain, so tokens never sit in plain files.
struct SessionStorage: AuthLocalStorage {
    let store: any KeyStore

    func store(key: String, value: Data) throws {
        try store.save(value, as: key)
    }

    func retrieve(key: String) throws -> Data? {
        try store.load(key)
    }

    func remove(key: String) throws {
        try store.delete(key)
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
