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
        lock.withLock { self.client = client }
        return client
    }

    private func room(_ id: String) async throws -> Room {
        let client = try await restored()
        guard let room = try? client.getRoom(roomId: id), room.membership() == .joined else { throw ShareRoomError.notJoined }
        return room
    }

    func canPost(in room: String) async throws -> Bool {
        do {
            let found = try await self.room(room)
            guard await found.isEncrypted() else { return false }
            let levels = try await found.getPowerLevels()
            return levels.canOwnUserSendMessage(message: .roomMessage)
        } catch ShareRoomError.notJoined {
            return false
        }
    }

    func post(note: String, link: URL, in room: String) async throws {
        let found = try await self.room(room)
        guard await found.isEncrypted() else { throw MessagesError.notEncrypted }
        let client = try await restored()
        await client.encryption().waitForE2eeInitializationTasks()
        for body in [note, link.absoluteString] where !body.isEmpty {
            let content: [String: String] = ["msgtype": "m.text", "body": body]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
            _ = try await found.sendRaw(eventType: "m.room.message", content: json)
        }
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
