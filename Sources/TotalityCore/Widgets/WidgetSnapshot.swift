import Foundation
import Security

/// What Totality's widgets show, written by the app whenever it changes.
public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Hashable {
        public let title: String
        /// When it's due or planned, like "Friday · 6:00 PM".
        public let detail: String

        public init(title: String, detail: String) {
            self.title = title
            self.detail = detail
        }
    }

    /// A task list: Today, the Inbox, or a project.
    public struct List: Codable, Sendable, Equatable, Identifiable, Hashable {
        public let id: String
        public let name: String
        public let left: Int
        /// The first few open tasks, soonest first.
        public let items: [Item]

        public init(id: String, name: String, left: Int, items: [Item]) {
            self.id = id
            self.name = name
            self.left = left
            self.items = items
        }
    }

    public struct Channel: Codable, Sendable, Equatable, Hashable {
        public let name: String
        public let unread: Int

        public init(name: String, unread: Int) {
            self.name = name
            self.unread = unread
        }
    }

    public struct Group: Codable, Sendable, Equatable, Identifiable, Hashable {
        public let id: String
        public let name: String
        public let channels: [Channel]

        public var unread: Int { channels.reduce(0) { $0 + $1.unread } }

        public init(id: String, name: String, channels: [Channel]) {
            self.id = id
            self.name = name
            self.channels = channels
        }
    }

    public let account: String
    public let updatedAt: Date
    public let tasksToday: Int
    public let unreadMessages: Int
    public let lists: [List]
    public let groups: [Group]

    public static let itemsPerList = 6
    public static let todayID = "today"
    public static let inboxID = "inbox"

    public init(account: String, updatedAt: Date, tasksToday: Int, unreadMessages: Int, lists: [List], groups: [Group]) {
        self.account = account
        self.updatedAt = updatedAt
        self.tasksToday = tasksToday
        self.unreadMessages = unreadMessages
        self.lists = lists
        self.groups = groups
    }

    /// The same content, ignoring when it was written, so an unchanged snapshot isn't written again.
    public func sameContent(as other: WidgetSnapshot) -> Bool {
        account == other.account && tasksToday == other.tasksToday && unreadMessages == other.unreadMessages
            && lists == other.lists && groups == other.groups
    }
}

/// Where the widgets stand when they read.
public enum WidgetRead: Sendable, Equatable {
    case ready(WidgetSnapshot)
    case signedOut
    /// The iPhone restarted and hasn't been unlocked since, so the sealed copy can't be opened yet.
    case lockedAfterRestart
    /// Signed in, with nothing written yet.
    case updating
    case failed
}

/// The widgets' copy, sealed in the App Group with a random key kept in this iPhone's Keychain. The key can
/// be read once the iPhone has been unlocked after a restart, so widgets update while it's locked, and it
/// never leaves this device or its backups.
public struct WidgetStore: Sendable {
    let folder: URL
    let keys: any KeyStore
    static let keyName = "widgets.snapshot"
    static let objectID = UUID(uuidString: "5A1E0000-0000-4000-8000-000000000002")!

    public init(folder: URL, keys: any KeyStore) {
        self.folder = folder
        self.keys = keys
    }

    public static var shared: WidgetStore? {
        SharedContainer.url.map {
            WidgetStore(folder: $0.appendingPathComponent("widgets", isDirectory: true),
                        keys: KeychainKeyStore(service: "app.totality.widgets", afterFirstUnlock: true))
        }
    }

    private var file: URL { folder.appendingPathComponent("snapshot") }

    public func write(_ snapshot: WidgetSnapshot) throws {
        let key: ObjectKey
        if let data = try keys.load(Self.keyName) {
            key = try ObjectKey(bytes: data)
        } else {
            key = try ObjectKey.generate()
            try keys.save(key.bytes, as: Self.keyName)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sealed = try ContentCipher.seal(JSONEncoder().encode(snapshot), key: key, objectID: Self.objectID)
        #if os(iOS)
        try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try sealed.write(to: file, options: .atomic)
        #endif
    }

    /// The snapshot for the signed-in account, or why there isn't one.
    public func read(account: String?) -> WidgetRead {
        guard let account else { return .signedOut }
        guard FileManager.default.fileExists(atPath: file.path) else { return .updating }
        let sealed: Data
        do {
            sealed = try Data(contentsOf: file)
        } catch {
            // A file that exists but can't be read is still protected: the iPhone hasn't been unlocked.
            return .lockedAfterRestart
        }
        let keyData: Data?
        do {
            keyData = try keys.load(Self.keyName)
        } catch KeyStoreError.unexpectedStatus(let status) where status == errSecInteractionNotAllowed {
            return .lockedAfterRestart
        } catch {
            return .failed
        }
        guard let keyData, let key = try? ObjectKey(bytes: keyData),
              let plain = try? ContentCipher.open(sealed, key: key, objectID: Self.objectID),
              let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from: plain) else { return .failed }
        return snapshot.account == account ? .ready(snapshot) : .signedOut
    }

    /// On sign-out: the copy and its key go.
    public func clear() {
        try? FileManager.default.removeItem(at: folder)
        try? keys.delete(Self.keyName)
    }
}
