import Foundation
@preconcurrency import MatrixRustSDK
import TotalityCore
import TotalityMessages
import UserNotifications

/// Writes a Messages alert's words on this phone (issue 232). The push says only "New message", with the
/// Matrix room and event IDs; this opens the app's own encrypted store, fetches and decrypts that one
/// message, and words the alert with the Notifications page's choices (quiet hours, private text). iOS
/// shows the push at once, so alerts no longer wait for a background wake and arrive in bunches.
/// If anything fails or time runs out, the push's own "New message" shows. Nothing here logs.
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = NSLock()
    private var deliver: ((UNNotificationContent) -> Void)?
    private var fallback = UNMutableNotificationContent()
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
        let fallback = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        let info = request.content.userInfo
        let room = info["room_id"] as? String
        let event = info["event_id"] as? String
        lock.withLock {
            self.fallback = fallback
            deliver = handler
        }
        let box = ContentBox(fallback)
        work = Task {
            let filled = await Self.fill(room: room, event: event, fallback: box.content)
            self.finish(filled ?? box.content)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        work?.cancel()
        finish(lock.withLock { fallback })
    }

    private func finish(_ content: UNNotificationContent) {
        let handler = lock.withLock { () -> ((UNNotificationContent) -> Void)? in
            defer { deliver = nil }
            return deliver
        }
        handler?(content)
    }

    // MARK: Words

    private static func fill(room: String?, event: String?, fallback: UNMutableNotificationContent) async -> UNNotificationContent? {
        guard let room, let event, let account = SharedContainer.account,
              let item = await fetch(room: room, event: event, account: account) else { return nil }
        let note = MessagesPushWords.note(
            item.message, sender: item.sender, senderName: item.senderName, roomID: room, roomName: item.roomName,
            isDirect: item.isDirect, ownUserID: item.ownUserID, date: item.date
        )
        let preferences = NotificationSettingsStore.shared.current
        guard let alert = PlannedAlert.plan(note, preferences: preferences, now: Date(), owner: account) else {
            // Turned off since the push was sent: the app stops the pushes, but this one still shows,
            // quietly and with nothing in it.
            fallback.sound = nil
            fallback.interruptionLevel = .passive
            return fallback
        }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.subtitle = alert.subtitle
        content.body = alert.body
        content.threadIdentifier = alert.thread
        content.categoryIdentifier = alert.category
        content.userInfo = alert.userInfo
        if alert.isQuiet {
            content.interruptionLevel = .passive
        } else {
            content.sound = .default
        }
        return content
    }

    private struct Found {
        let message: PushedMessage
        let sender: String
        let senderName: String?
        let roomName: String
        let isDirect: Bool
        let ownUserID: String?
        let date: Date
    }

    /// Opens the store the app made, without creating, moving or wiping anything, and fetches one event.
    private static func fetch(room: String, event: String, account: String) async -> Found? {
        guard let paths = MessagesStorePaths.existing(account: account) else { return nil }
        let keys = KeychainKeyStore(service: "app.totality.messages", afterFirstUnlock: true)
        let secrets = MessagesSecrets(keys: keys, account: account)
        guard let storeKey = try? keys.load(secrets.storeKeyName),
              let saved = try? keys.load(secrets.sessionName),
              let session = try? JSONDecoder().decode(StoredSession.self, from: saved) else { return nil }
        do {
            let client = try await ClientBuilder()
                .homeserverUrl(url: session.homeserverUrl)
                .sqliteStore(config: SqliteStoreBuilder(dataPath: paths.data.path, cachePath: paths.cache.path).key(key: storeKey))
                .slidingSyncVersionBuilder(versionBuilder: .native)
                .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: "nse"))
                .setSessionDelegate(sessionDelegate: SessionDelegate(keys: keys, name: secrets.sessionName))
                .build()
            try await client.restoreSession(session: session.sdk)
            let notifications = try await client.notificationClient(processSetup: .multipleProcesses)
            guard case .event(let item) = try await notifications.getNotification(roomId: room, eventId: event) else { return nil }
            let own = try? client.userId()
            let roomName = item.roomInfo.displayName
            let isDirect = item.roomInfo.isDm || item.roomInfo.isDirect
            switch item.event {
            case .invite(let sender):
                return Found(message: .invite, sender: sender, senderName: item.senderInfo.displayName, roomName: roomName,
                             isDirect: isDirect, ownUserID: own, date: Date())
            case .timeline(let timeline):
                let date = Date(timeIntervalSince1970: TimeInterval(timeline.timestamp()) / 1000)
                return Found(message: message(try? timeline.content()), sender: timeline.senderId(),
                             senderName: item.senderInfo.displayName, roomName: roomName, isDirect: isDirect,
                             ownUserID: own, date: date)
            }
        } catch {
            return nil
        }
    }

    private static func message(_ content: TimelineEventContent?) -> PushedMessage {
        guard case .messageLike(let like) = content else { return .unknown }
        switch like {
        case .roomMessage(let type, _):
            switch type {
            case .text(let text): return .text(text.body)
            case .emote(let emote): return .text(emote.body)
            case .notice(let notice): return .text(notice.body)
            case .image(let image): return .image(filename: image.filename, caption: image.caption)
            case .video(let video): return .video(filename: video.filename, caption: video.caption)
            case .audio: return .audio
            case .file: return .file
            case .location: return .location
            case .gallery: return .image(filename: "", caption: nil)
            case .other(let type, let body): return type == OnceEvent.messageType ? .onceStatus(body) : .unknown
            }
        case .poll(let question): return .poll(question)
        case .reactionContent: return .reaction
        case .sticker: return .sticker
        default: return .unknown
        }
    }
}

/// The push's own content, handed to the task that fills it in. Only that task touches it until it's
/// delivered, once.
private final class ContentBox: @unchecked Sendable {
    let content: UNMutableNotificationContent
    init(_ content: UNMutableNotificationContent) { self.content = content }
}

/// Reads and saves the session in the Keychain item the app also uses. Keep in step with
/// `KeychainSessionDelegate` in MatrixMessagesService.swift.
private final class SessionDelegate: ClientSessionDelegate, @unchecked Sendable {
    private let keys: KeychainKeyStore
    private let name: String

    init(keys: KeychainKeyStore, name: String) {
        self.keys = keys
        self.name = name
    }

    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        guard let data = try keys.load(name), let stored = try? JSONDecoder().decode(StoredSession.self, from: data),
              stored.userId == userId else { throw ClientError.Generic(msg: "No saved session", details: nil) }
        return stored.sdk
    }

    func saveSessionInKeychain(session: Session) {
        guard let data = try? JSONEncoder().encode(StoredSession(session)) else { return }
        try? keys.save(data, as: name)
    }
}

/// The SDK session as the app saves it in the Keychain. Keep in step with `StoredSession` in
/// MatrixMessagesService.swift: the extension reads what the app wrote.
private struct StoredSession: Codable {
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
