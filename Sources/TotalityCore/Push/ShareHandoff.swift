import Foundation

/// A channel the Safari share sheet can post to, as the app last saw it.
public struct ShareChannel: Codable, Hashable, Sendable, Identifiable {
    public let room: String
    public let group: String
    public let name: String
    public let members: Int

    public var id: String { room }

    public init(room: String, group: String, name: String, members: Int) {
        self.room = room
        self.group = group
        self.name = name
        self.members = members
    }
}

/// The channels the signed-in account can post to, written by the app for the share sheet.
public struct ShareDirectory: Codable, Sendable, Equatable {
    public let account: String
    public let channels: [ShareChannel]

    public init(account: String, channels: [ShareChannel]) {
        self.account = account
        self.channels = channels
    }
}

/// A page saved from the share sheet, waiting for the app to put it in Reader.
public struct SharedLink: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let account: String
    public let url: URL?
    public let title: String
    public let selection: String?
    public let savedAt: Date

    public init(id: UUID = UUID(), account: String, url: URL?, title: String, selection: String?, savedAt: Date = Date()) {
        self.id = id
        self.account = account
        self.url = url
        self.title = title
        self.selection = selection
        self.savedAt = savedAt
    }

    /// The Reader note: its title, the link, and any words selected on the page.
    public var noteBody: String {
        var parts: [String] = []
        if let url { parts.append(url.absoluteString) }
        if let selection = selection?.trimmingCharacters(in: .whitespacesAndNewlines), !selection.isEmpty {
            parts.append(selection.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }
}

/// What the app and its Safari share extension hand each other through the App Group. Everything is sealed
/// with a random key kept in this iPhone's Keychain, only while unlocked and never in backups, so the shared
/// folder alone holds no channel names, links or words.
public struct ShareHandoff: Sendable {
    let folder: URL
    let keys: any KeyStore
    static let keyName = "share.handoff"
    static let directoryID = UUID(uuidString: "5A1E0000-0000-4000-8000-000000000001")!
    static let linkSuffix = ".link"

    public init(folder: URL, keys: any KeyStore) {
        self.folder = folder
        self.keys = keys
    }

    /// The App Group's copy, or nil where there's no group (tests, the Mac).
    public static var shared: ShareHandoff? {
        SharedContainer.url.map {
            ShareHandoff(folder: $0.appendingPathComponent("share", isDirectory: true), keys: KeychainKeyStore(service: "app.totality.share"))
        }
    }

    private func key(creating: Bool) throws -> ObjectKey? {
        if let data = try keys.load(Self.keyName) { return try ObjectKey(bytes: data) }
        guard creating else { return nil }
        let key = try ObjectKey.generate()
        try keys.save(key.bytes, as: Self.keyName)
        return key
    }

    private func write(_ value: some Encodable, id: UUID, as name: String) throws {
        guard let key = try key(creating: true) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sealed = try ContentCipher.seal(JSONEncoder().encode(value), key: key, objectID: id)
        #if os(iOS)
        try sealed.write(to: folder.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
        #else
        try sealed.write(to: folder.appendingPathComponent(name), options: .atomic)
        #endif
    }

    private func read<T: Decodable>(_ type: T.Type, id: UUID, name: String) -> T? {
        guard let key = try? key(creating: false), let sealed = try? Data(contentsOf: folder.appendingPathComponent(name)),
              let plain = try? ContentCipher.open(sealed, key: key, objectID: id) else { return nil }
        return try? JSONDecoder().decode(T.self, from: plain)
    }

    // MARK: Channels, app → extension

    public func writeDirectory(_ directory: ShareDirectory) throws {
        try write(directory, id: Self.directoryID, as: "channels")
    }

    /// The channels, only when they were written for this account.
    public func directory(account: String) -> ShareDirectory? {
        guard let directory = read(ShareDirectory.self, id: Self.directoryID, name: "channels"), directory.account == account else { return nil }
        return directory
    }

    // MARK: Links, extension → app

    public func enqueue(_ link: SharedLink) throws {
        try write(link, id: link.id, as: link.id.uuidString.lowercased() + Self.linkSuffix)
    }

    /// Links waiting for this account, oldest first. Another account's are left alone.
    public func pendingLinks(account: String) -> [SharedLink] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name -> SharedLink? in
            guard name.hasSuffix(Self.linkSuffix), let id = UUID(uuidString: String(name.dropLast(Self.linkSuffix.count))) else { return nil }
            return read(SharedLink.self, id: id, name: name)
        }
        .filter { $0.account == account }
        .sorted { $0.savedAt < $1.savedAt }
    }

    /// Deletes link files that can no longer be opened (a lost key, a damaged file), so none lingers.
    public func pruneUnreadable() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasSuffix(Self.linkSuffix) {
            guard let id = UUID(uuidString: String(name.dropLast(Self.linkSuffix.count))),
                  read(SharedLink.self, id: id, name: name) != nil else {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
                continue
            }
        }
    }

    public func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id.uuidString.lowercased() + Self.linkSuffix))
    }

    /// On sign-out or an account switch: the channel list goes. Saved links stay sealed for their own account.
    public func clearDirectory() {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("channels"))
    }

}
