import Foundation
import Security

public enum KeyStoreError: Error, Equatable {
    case unexpectedStatus(OSStatus)
    case keyMissing
}

/// Where a device keeps secrets. Key backup over Matrix SSSS will sit behind this same protocol.
public protocol KeyStore: Sendable {
    func load(_ name: String) throws -> Data?
    func save(_ data: Data, as name: String) throws
    func delete(_ name: String) throws
}

/// A store that can say what it holds, by name only, so its items can be moved to an account.
public protocol ListableKeyStore: KeyStore {
    func names() throws -> [String]
}

/// One account's corner of a shared store: every name is prefixed with the account, so two accounts on
/// one device never read, overwrite or delete each other's secrets.
public struct AccountKeyStore: KeyStore {
    /// No name from before accounts had their own corners starts this way. Google's own items are named
    /// "account." plus an address, so a prefix like that would mistake them for moved ones.
    public static let marker = "totality-user:"
    public static func prefix(for account: String) -> String { marker + account + "/" }
    /// Where an item from before goes when the account already has a different one by that name.
    /// Kept, never deleted, and never read as the account's own.
    public static let quarantine = "totality-conflict:"

    /// What an account forgets when it gives up its outside sign-ins: its own items, its quarantined ones,
    /// and any from before accounts had corners. Never another account's.
    public static func toForget(in names: [String], account: String) -> [String] {
        names.filter { name in
            name.hasPrefix(prefix(for: account)) || name.hasPrefix(quarantine + account + "/")
                || (!name.hasPrefix(marker) && !name.hasPrefix(quarantine))
        }
    }

    private let base: any KeyStore
    private let prefix: String

    public init(_ base: any KeyStore, account: String) {
        self.base = base
        prefix = Self.prefix(for: account)
    }

    public func load(_ name: String) throws -> Data? { try base.load(prefix + name) }
    public func save(_ data: Data, as name: String) throws { try base.save(data, as: prefix + name) }
    public func delete(_ name: String) throws { try base.delete(prefix + name) }
}

extension AccountKeyStore: ListableKeyStore {
    /// This account's own names, without the prefix. Only a store over one that can list can say.
    public func names() throws -> [String] {
        guard let listable = base as? any ListableKeyStore else { throw KeyStoreError.unexpectedStatus(errSecUnimplemented) }
        return try listable.names().filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }
}

extension ContentRootKey {
    static let keyStoreName = "content-root-key"

    /// Reads an already-saved root key without creating one. Used for early snapshot reads alongside `followAccount`.
    public static func loadExisting(in store: any KeyStore) throws -> ContentRootKey? {
        guard let stored = try store.load(keyStoreName) else { return nil }
        return try ContentRootKey(bytes: stored)
    }

    /// Only creates a key on a true first run. A read error, or sealed data with no key to open it,
    /// stops here: a new root would sit beside the old data and split the person's content in two.
    /// Every module's storage has to be counted. A key is only safe to create when nothing anywhere
    /// is sealed under the one that's missing.
    public static func loadOrCreate(in store: any KeyStore, sealedIn stores: [any BlobStore]) throws -> ContentRootKey {
        try loadOrCreate(in: store, hasSealedData: stores.contains { try !$0.names().isEmpty })
    }

    static func loadOrCreate(in store: any KeyStore, hasSealedData: @autoclosure () throws -> Bool) throws -> ContentRootKey {
        if let stored = try store.load(keyStoreName) {
            return try ContentRootKey(bytes: stored)
        }
        guard try !hasSealedData() else { throw KeyStoreError.keyMissing }
        let key = try generate()
        try store.save(key.bytes, as: keyStoreName)
        return key
    }
}

/// Secrets stay on this device: they are excluded from iCloud Keychain and device backups, and
/// need the device to be unlocked (or, for Messages, to have been unlocked once since it started). The one
/// exception is a store made with `synced`, which only the recovery key uses.
public struct KeychainKeyStore: KeyStore {
    private let service: String
    private let afterFirstUnlock: Bool
    private let synced: Bool

    /// `afterFirstUnlock` lets items be read while the phone is locked, once it has been unlocked since it
    /// started. Only Messages asks for it, so its notification extension can open a new message on the
    /// lock screen. Items still never leave this device or its backups.
    public init(service: String = "app.totality.keys", afterFirstUnlock: Bool = false) {
        self.service = service
        self.afterFirstUnlock = afterFirstUnlock
        synced = false
    }

    /// Items that iCloud Keychain carries to the person's other devices, when they have it on. Apple encrypts it
    /// end to end. When it's off they stay on this device. The app can't tell which, so it never says they synced.
    public init(syncedService service: String) {
        self.service = service
        afterFirstUnlock = false
        synced = true
    }

    private var accessible: CFString {
        if synced { return kSecAttrAccessibleWhenUnlocked }
        return afterFirstUnlock ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    }

    /// Gives an item saved before this store's accessibility changed the new one. Only that attribute is
    /// changed, never the value, so a session another process just refreshed isn't written back stale.
    public func reprotect(_ name: String) throws {
        let status = SecItemUpdate(query(name) as CFDictionary, [kSecAttrAccessible as String: accessible] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeyStoreError.unexpectedStatus(status) }
    }

    private func query(_ name: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: synced,
        ]
    }

    public func load(_ name: String) throws -> Data? {
        var request = query(name)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyStoreError.unexpectedStatus(status) }
        return item as? Data
    }

    /// Replaces the item in place, or adds it when there's none. Never deletes first: a crash or a lock
    /// between a delete and an add would lose the only copy of a key or a sign-in.
    public func save(_ data: Data, as name: String) throws {
        try Self.upsert(
            update: {
                let changes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: accessible]
                return SecItemUpdate(query(name) as CFDictionary, changes as CFDictionary)
            },
            add: {
                var request = query(name)
                request[kSecValueData as String] = data
                request[kSecAttrAccessible as String] = accessible
                return SecItemAdd(request as CFDictionary, nil)
            }
        )
    }

    /// Update first; add only when there's nothing to update. If another save added the item in between,
    /// the add finds a duplicate and the update runs once more. Nothing here ever deletes, so a failure at
    /// any step leaves the item that was there.
    static func upsert(update: () -> OSStatus, add: () -> OSStatus) throws {
        var status = update()
        if status == errSecItemNotFound {
            status = add()
            if status == errSecDuplicateItem { status = update() }
        }
        guard status == errSecSuccess else { throw KeyStoreError.unexpectedStatus(status) }
    }

    public func delete(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyStoreError.unexpectedStatus(status)
        }
    }
}

extension KeychainKeyStore: ListableKeyStore {
    /// The names of this service's items. Never their contents.
    public func names() throws -> [String] {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrSynchronizable as String: synced,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &items)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw KeyStoreError.unexpectedStatus(status) }
        return (items as? [[String: Any]] ?? []).compactMap { $0[kSecAttrAccount as String] as? String }
    }
}
