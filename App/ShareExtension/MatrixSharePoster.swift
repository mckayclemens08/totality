import Foundation
@preconcurrency import MatrixRustSDK
import TotalityCore
import TotalityMessages

/// Posts from the share sheet with the session the app saved, through the store the app made. It never
/// creates, moves or wipes anything, and holds the store's lock as "share" while it works.
final class MatrixSharePoster: SharePosting, @unchecked Sendable {
    private let account: String
    private let lock = NSLock()
    private var client: Client?
    private var session: ShareStoredSession?

    init(account: String) {
        self.account = account
    }

    private func restored() async throws -> Client {
        if let client = lock.withLock({ client }) { return client }
        guard SharedContainer.account == account, let paths = MessagesStorePaths.existing(account: account) else {
            throw MessagesError.notSignedIn
        }
        let keys = KeychainKeyStore(service: "app.totality.messages", afterFirstUnlock: true)
        let secrets = MessagesSecrets(keys: keys, account: account)
        guard let storeKey = try keys.load(secrets.storeKeyName), let saved = try keys.load(secrets.sessionName),
              let session = try? JSONDecoder().decode(ShareStoredSession.self, from: saved) else { throw MessagesError.notSignedIn }
        let client = try await ClientBuilder()
            .homeserverUrl(url: session.homeserverUrl)
            .sqliteStore(config: SqliteStoreBuilder(dataPath: paths.data.path, cachePath: paths.cache.path).key(key: storeKey))
            .slidingSyncVersionBuilder(versionBuilder: .native)
            .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: "share"))
            .setSessionDelegate(sessionDelegate: ShareSessionDelegate(keys: keys, name: secrets.sessionName))
            .build()
        try await client.restoreSession(session: session.sdk)
        lock.withLock {
            self.client = client
            self.session = session
        }
        return client
    }

    /// Reads one room state event straight from the server, so the check never rests on the app's last sync.
    private func state(_ room: String, _ type: String, key: String = "") async throws -> [String: Any]? {
        guard let session = lock.withLock({ session }), var components = URLComponents(string: session.homeserverUrl) else {
            throw MessagesError.notSignedIn
        }
        components.percentEncodedPath = "/_matrix/client/v3/rooms/\(Self.escaped(room))/state/\(Self.escaped(type))/\(Self.escaped(key))"
        guard let url = components.url else { throw MessagesError.offline }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw status == 403 ? ShareRoomError.notJoined : MessagesError.offline }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func joinedOnServer(_ room: String) async throws -> Set<String> {
        guard let session = lock.withLock({ session }), var components = URLComponents(string: session.homeserverUrl) else {
            throw MessagesError.notSignedIn
        }
        components.percentEncodedPath = "/_matrix/client/v3/rooms/\(Self.escaped(room))/joined_members"
        guard let url = components.url else { throw MessagesError.offline }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let joined = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["joined"] as? [String: Any] else {
            throw MessagesError.offline
        }
        return Set(joined.keys)
    }

    private static func escaped(_ part: String) -> String {
        part.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? part
    }

    /// Who this iPhone's copy says is in the room. It must match the server, or the message's key could go
    /// to someone who has left, or miss someone who has joined.
    private func joinedHere(_ room: Room) async throws -> Set<String> {
        let members = try await room.membersNoSync()
        var joined = Set<String>()
        while let chunk = members.nextChunk(chunkSize: 200) {
            for member in chunk where member.membership == .join { joined.insert(member.userId) }
        }
        return joined
    }

    /// Checked on the server each time: you're joined, the room is encrypted, you may post, and this
    /// iPhone's member list is current.
    private func check(_ id: String) async throws -> Room? {
        let client = try await restored()
        let own = try client.userId()
        guard let member = try await state(id, "m.room.member", key: own), member["membership"] as? String == "join",
              try await state(id, "m.room.encryption") != nil,
              let room = try? client.getRoom(roomId: id), await room.isEncrypted() else { return nil }
        let levels = try await state(id, "m.room.power_levels") ?? [:]
        let users = levels["users"] as? [String: Any] ?? [:]
        let mine = (users[own] as? Int) ?? (levels["users_default"] as? Int) ?? 0
        let events = levels["events"] as? [String: Any] ?? [:]
        let needed = (events["m.room.message"] as? Int) ?? (levels["events_default"] as? Int) ?? 0
        guard mine >= needed else { return nil }
        guard try await joinedOnServer(id) == joinedHere(room) else { throw SharePostingError.outOfDate }
        return room
    }

    func canPost(in room: String) async throws -> Bool {
        do {
            return try await check(room) != nil
        } catch ShareRoomError.notJoined {
            return false
        }
    }

    /// One message, so a retry after a failure never sends the note twice.
    func post(note: String, link: URL, in room: String) async throws {
        let checked: Room?
        do { checked = try await check(room) } catch ShareRoomError.notJoined { checked = nil }
        guard let found = checked else { throw SharePostingError.noAccess }
        let client = try await restored()
        await client.encryption().waitForE2eeInitializationTasks()
        let body = note.isEmpty ? link.absoluteString : note + "\n\n" + link.absoluteString
        let content: [String: String] = ["msgtype": "m.text", "body": body]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
        _ = try await found.sendRaw(eventType: "m.room.message", content: json)
    }
}

private enum ShareRoomError: Error { case notJoined }

/// Reads and saves the session in the Keychain item the app also uses. Keep in step with
/// `KeychainSessionDelegate` in MatrixMessagesService.swift and the notification extension's copy.
private final class ShareSessionDelegate: ClientSessionDelegate, @unchecked Sendable {
    private let keys: KeychainKeyStore
    private let name: String

    init(keys: KeychainKeyStore, name: String) {
        self.keys = keys
        self.name = name
    }

    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard let data = try keys.load(name), let stored = try? JSONDecoder().decode(ShareStoredSession.self, from: data),
              stored.userId == userId else { throw ClientError.Generic(msg: "No saved session", details: nil) }
        return stored.sdk
    }

    func saveSessionInKeychain(session: Session) {
        guard let data = try? JSONEncoder().encode(ShareStoredSession(session)) else { return }
        try? keys.save(data, as: name)
    }
}

/// The SDK session as the app saves it. Keep in step with `StoredSession` in MatrixMessagesService.swift.
private struct ShareStoredSession: Codable {
    let accessToken: String
    let refreshToken: String?
    let userId: String
    let deviceId: String
    let homeserverUrl: String
    let nativeSlidingSync: Bool

    init(_ session: Session) {
        accessToken = session.accessToken
        refreshToken = session.refreshToken
        userId = session.userId
        deviceId = session.deviceId
        homeserverUrl = session.homeserverUrl
        nativeSlidingSync = session.slidingSyncVersion == .native
    }

    var sdk: Session {
        Session(
            accessToken: accessToken, refreshToken: refreshToken, userId: userId, deviceId: deviceId,
            homeserverUrl: homeserverUrl, oauthData: nil, slidingSyncVersion: nativeSlidingSync ? .native : .none
        )
    }
}
