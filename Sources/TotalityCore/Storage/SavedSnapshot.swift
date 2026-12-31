import CryptoKit
import Foundation

/// Encrypted on-device snapshot store so every module opens instantly on what it last showed, even offline,
/// and never writes plaintext to disk (Ruling A1, GAP-68, GAP-69, GAP-70).
/// Uses `ContentRootKey` + `ContentCipher` (XChaCha20-Poly1305) with `KeyPurpose.moduleSnapshot`.
/// Reads and writes run inside this actor, off the main thread. Signing out wipes the account's folder.
public actor SavedSnapshotStore {
    private let directory: URL
    private let sealer: @Sendable (Data, UUID) throws -> Data
    private let opener: @Sendable (Data, UUID) throws -> Data
    private let idForKey: @Sendable (String) -> UUID

    public init(
        directory: URL,
        sealer: @escaping @Sendable (Data, UUID) throws -> Data,
        opener: @escaping @Sendable (Data, UUID) throws -> Data,
        idForKey: @escaping @Sendable (String) -> UUID
    ) {
        self.directory = directory
        self.sealer = sealer
        self.opener = opener
        self.idForKey = idForKey
    }

    /// Creates a store sealed with the account's `ContentRootKey` via XChaCha20-Poly1305.
    public static func encrypted(rootKey: ContentRootKey, account: String, baseDirectory: URL = defaultBaseDirectory) -> SavedSnapshotStore {
        let dir = accountDirectory(for: account, in: baseDirectory)
        return SavedSnapshotStore(
            directory: dir,
            sealer: { plain, id in
                let key = rootKey.objectKey(for: id, purpose: .moduleSnapshot)
                return try ContentCipher.seal(plain, key: key, objectID: id)
            },
            opener: { cipher, id in
                let key = rootKey.objectKey(for: id, purpose: .moduleSnapshot)
                return try ContentCipher.open(cipher, key: key, objectID: id)
            },
            idForKey: { name in
                rootKey.derivedID(from: "snapshot:\(name)")
            }
        )
    }

    public static var defaultBaseDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Snapshots", directoryHint: .isDirectory)
    }

    /// Hashed folder name so the filesystem never carries the raw account ID.
    public static func accountDirectory(for account: String, in base: URL = defaultBaseDirectory) -> URL {
        let digest = SHA256.hash(data: Data(("snapshot-account:" + account).utf8))
            .map { String(format: "%02x", $0) }.joined()
        return base.appending(path: String(digest.prefix(32)), directoryHint: .isDirectory)
    }

    /// Saves a Codable value sealed on disk. Runs off the main thread.
    public func save<T: Codable & Sendable>(_ value: T, key: String, whileLocked: Bool = false) throws {
        let plain = try JSONEncoder().encode(value)
        let id = idForKey(key)
        let cipher = try sealer(plain, id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = directory
        try? excluded.setResourceValues(values)
        let url = fileURL(for: key)
        #if os(iOS)
        try cipher.write(to: url, options: [.atomic, whileLocked ? .completeFileProtectionUntilFirstUserAuthentication : .completeFileProtection])
        #else
        try cipher.write(to: url, options: .atomic)
        #endif
    }

    /// Loads and unseals a saved snapshot off the main thread. Returns nil when absent, corrupted, or sealed under another key.
    public func load<T: Codable & Sendable>(_ type: T.Type, key: String) -> T? {
        let url = fileURL(for: key)
        let id = idForKey(key)
        guard let cipher = try? Data(contentsOf: url),
              let plain = try? opener(cipher, id) else { return nil }
        return try? JSONDecoder().decode(type, from: plain)
    }

    /// A read-modify-write must never turn a temporarily locked or unreadable file into an empty queue.
    func existingValue<T: Codable & Sendable>(_ type: T.Type, key: String) throws -> T? {
        let url = fileURL(for: key)
        do {
            let cipher = try Data(contentsOf: url)
            return try JSONDecoder().decode(type, from: opener(cipher, idForKey(key)))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    /// Removes one saved snapshot (for example, when a role takes access away).
    public func remove(key: String) {
        try? FileManager.default.removeItem(at: fileURL(for: key))
    }

    /// Wipes every snapshot for this account (sign-out or role revocation).
    public func wipeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Wipes an account's snapshot folder without needing its key (sign-out).
    public static func erase(account: String, in base: URL = defaultBaseDirectory) {
        try? FileManager.default.removeItem(at: accountDirectory(for: account, in: base))
    }

    private func fileURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(("snapshot-file:" + key).utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: String(digest.prefix(32)) + ".sealed")
    }
}
