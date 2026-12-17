import Foundation
import TotalityCore

/// Where the Matrix SDK keeps an account's session and crypto stores, inside the app's own container.
/// Each Totality account gets its own folder, so a second account on the device starts from nothing.
public struct MessagesStorePaths: Sendable {
    public let data: URL
    public let cache: URL

    /// Before any account connects, clean up interrupted exports, including signed-out accounts.
    public static func sweepVideoStaging() {
        VideoFiles.emptyFolder()
        let files = FileManager.default
        let support = SharedContainer.url?.appendingPathComponent("Library/Application Support")
            ?? files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let root = support?.appendingPathComponent("Messages"),
              let accounts = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for account in accounts where UUID(uuidString: account.lastPathComponent) != nil {
            try? files.removeItem(at: account.appendingPathComponent("drafts/staging"))
        }
    }

    /// In the app group's folder, so the notification extension can open the same store to read a new
    /// message. A store from before is moved there once, whole, before anything opens it.
    public init(account: String, fileManager: FileManager = .default) throws {
        let support = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let caches = try fileManager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        guard let group = SharedContainer.url else {
            #if os(iOS)
            // Never fall back to the app's own folder on the phone: after the move it's empty, and an
            // empty store would be started afresh under a new key.
            throw MessagesError.failed("Messages couldn't reach its folder. Restart Totality and try again.")
            #else
            try self.init(account: account, support: support, caches: caches, fileManager: fileManager)
            return
            #endif
        }
        let sharedSupport = group.appendingPathComponent("Library/Application Support", isDirectory: true)
        let sharedCaches = group.appendingPathComponent("Library/Caches", isDirectory: true)
        try Self.move(account: account, from: support, to: sharedSupport, fileManager: fileManager)
        try Self.move(account: account, from: caches, to: sharedCaches, fileManager: fileManager)
        try self.init(account: account, support: sharedSupport, caches: sharedCaches, fileManager: fileManager)
    }

    /// The extension's way in: the same folders, but nothing is created, moved or wiped. Nil when the
    /// app hasn't made a store here yet.
    public static func existing(account: String, fileManager: FileManager = .default) -> MessagesStorePaths? {
        guard account.wholeMatch(of: /[0-9a-f-]{36}/) != nil, let group = SharedContainer.url else { return nil }
        let paths = MessagesStorePaths(
            data: group.appendingPathComponent("Library/Application Support/Messages/\(account)", isDirectory: true),
            cache: group.appendingPathComponent("Library/Caches/Messages/\(account)", isDirectory: true)
        )
        // Only a store the app has fully made: both databases are there.
        let made = ["matrix-sdk-crypto.sqlite3", "matrix-sdk-state.sqlite3"].allSatisfy {
            FileManager.default.fileExists(atPath: paths.data.appendingPathComponent($0).path)
        }
        return made ? paths : nil
    }

    private init(data: URL, cache: URL) {
        self.data = data
        self.cache = cache
    }

    /// Moves `Messages/<account>` from the app's folder to the group's when only the app's has it. A
    /// move within the phone's one volume is a rename: the store and its keys arrive whole or not at all.
    /// Nothing is ever deleted here; if both exist, the old one is left alone.
    static func move(account: String, from old: URL, to new: URL, fileManager: FileManager) throws {
        guard account.wholeMatch(of: /[0-9a-f-]{36}/) != nil else { throw MessagesError.notSignedIn }
        let source = old.appendingPathComponent("Messages/\(account)", isDirectory: true)
        let target = new.appendingPathComponent("Messages/\(account)", isDirectory: true)
        // A folder that's there but can't be read is an error, never "nothing to move".
        guard fileManager.fileExists(atPath: source.path) else { return }
        guard try !fileManager.contentsOfDirectory(atPath: source.path).isEmpty else { return }
        if fileManager.fileExists(atPath: target.path) {
            guard try fileManager.contentsOfDirectory(atPath: target.path).isEmpty else { return }
            try fileManager.removeItem(at: target)
        }
        try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.moveItem(at: source, to: target)
    }

    init(account: String, support: URL, caches: URL, fileManager: FileManager = .default) throws {
        // The account ID goes into a path, so only the shape Supabase gives it is allowed.
        guard account.wholeMatch(of: /[0-9a-f-]{36}/) != nil else { throw MessagesError.notSignedIn }
        data = support.appendingPathComponent("Messages/\(account)", isDirectory: true)
        cache = caches.appendingPathComponent("Messages/\(account)", isDirectory: true)
        for folder in [data, cache] {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // The stores are encrypted with a key that stays in this device's Keychain, so a backup of
        // the folder alone is useless. It's left out of backups anyway.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var marked = data
        try? marked.setResourceValues(values)
    }

    public var isEmpty: Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: data.path).isEmpty) ?? true
    }

    /// Whether the store is empty, where a folder that can't be read is an error rather than empty.
    func checkEmpty(_ fileManager: FileManager = .default) throws -> Bool {
        guard fileManager.fileExists(atPath: data.path) else { return true }
        return try fileManager.contentsOfDirectory(atPath: data.path).isEmpty
    }
}

/// The Keychain names for an account's store key and Matrix session.
public struct MessagesSecrets: Sendable {
    let keys: any KeyStore
    let account: String

    public init(keys: any KeyStore, account: String) {
        self.keys = keys
        self.account = account
    }

    public var sessionName: String { "\(account).session" }
    public var storeKeyName: String { "\(account).store-key" }

    /// A reinstall empties the container but keeps the Keychain, and a restored backup can bring a
    /// store back without its key. Either way the store and session can't be used together, so both
    /// start again and this device signs in as a new Matrix device.
    public func storeKey(for paths: MessagesStorePaths, fileManager: FileManager = .default) throws -> Data {
        let saved = try keys.load(storeKeyName)
        if let saved, try !paths.checkEmpty(fileManager) { return saved }
        // The old key is kept aside, never overwritten: if its store turns up again it can still be opened.
        if let saved { try keys.save(saved, as: storeKeyName + ".replaced") }
        try keys.delete(sessionName)
        for folder in [paths.data, paths.cache] {
            for item in (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                try fileManager.removeItem(at: item)
            }
        }
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw MessagesError.failed("This device couldn't make a key for Messages.") }
        try keys.save(bytes, as: storeKeyName)
        return bytes
    }
}
