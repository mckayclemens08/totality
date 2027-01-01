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
    // Everything below is touched only under `lock`.
    private let lock = NSLock()
    private var deliver: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent = UNNotificationContent()
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler handler: @escaping (UNNotificationContent) -> Void) {
        let info = request.content.userInfo
        let room = info["room_id"] as? String
        let event = info["event_id"] as? String
        let recipient = info["recipient"] as? String
        // Require a valid UUID recipient matching this phone's active registration BEFORE fetching
        // or attaching any destination. Missing, malformed, or mismatched pushes stay generic and quiet.
        guard let recipient,
              let pushID = UUID(uuidString: recipient),
              let account = SharedContainer.account,
              PushRegistration.current()?.isFor(pushID, account: account) == true else {
            let generic = UNMutableNotificationContent()
            generic.title = "Totality"
            generic.body = "New message"
            generic.interruptionLevel = .passive
            handler(generic)
            return
        }
        // The push itself is silent; the words and the sound are decided here, with the person's choices.
        let original = ContentBox(Self.fallback(from: request.content, room: room, event: event))
        // Something shows for this message whatever happens next, so the app leaves it alone.
        if let room { PushShownAlerts.shared.record(room: room, date: Date()) }
        lock.withLock {
            self.original = original.content
            deliver = handler
            work = Task {
                let filled = await Self.fill(room: room, event: event, recipient: recipient)
                self.finish(filled ?? original.content)
            }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        let (task, content) = lock.withLock { (work, original) }
        task?.cancel()
        finish(content)
    }

    private func finish(_ content: UNNotificationContent) {
        let handler = lock.withLock { () -> ((UNNotificationContent) -> Void)? in
            defer { deliver = nil }
            return deliver
        }
        handler?(content)
    }

    /// The push's own "New message", with a sound only if Messages alerts are on and it isn't quiet
    /// hours. Made once, before anything else runs, and never changed after.
    private static func fallback(from content: UNNotificationContent, room: String?, event: String?) -> UNNotificationContent {
        let copy = (content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        // Only attach a target when the push carries a matching random registration ID (or owner for local notes).
        // Unbound or mismatched raw pushes must never be stamped with whoever happens to be signed in now.
        if let room, let account = SharedContainer.account {
            let reg = PushRegistration.current()
            let activeReg = (reg?.account == account) ? reg?.id : nil
            if let target = NotificationTarget.fromRawPush(userInfo: content.userInfo, owner: account, registration: activeReg) {
                copy.userInfo.merge(target.userInfo) { _, new in new }
                copy.categoryIdentifier = PlannedAlert.category(for: [])
                copy.threadIdentifier = room
            }
        }
        let preferences = NotificationSettingsStore.shared.current
        if preferences.isOn(MessagesNotifications.message), !preferences.isQuiet(at: Date(), in: .autoupdatingCurrent) {
            copy.sound = .default
        } else {
            copy.sound = nil
            copy.interruptionLevel = .passive
        }
        return copy
    }

    // MARK: Words

    private static func fill(room: String?, event: String?, recipient: String) async -> UNNotificationContent? {
        guard let room, let event, let account = SharedContainer.account,
              let pushID = UUID(uuidString: recipient),
              PushRegistration.current()?.isFor(pushID, account: account) == true else { return nil }
        guard let item = await fetch(room: room, event: event, account: account),
              !Task.isCancelled,
              // Signed out or switched account while this was being fetched: show nothing of theirs.
              SharedContainer.account == account,
              PushRegistration.current()?.isFor(pushID, account: account) == true else { return nil }
        if item.replacement {
            // Never fall through to the audible fallback. iOS shows the push's own "New message" when it's handed
            // nothing to say, so this says what happened, without a sound, while preserving the target.
            let quiet = UNMutableNotificationContent()
            quiet.title = "Totality"
            quiet.body = item.isGroupUpdate ? "A group was updated" : "A chat was updated"
            quiet.threadIdentifier = room
            quiet.categoryIdentifier = PlannedAlert.category(for: [])
            quiet.userInfo = NotificationTarget(
                module: item.isGroupUpdate ? .groups : .messages,
                kind: item.isGroupUpdate ? "group" : "chat",
                item: room,
                owner: account,
                event: event
            ).userInfo
            quiet.interruptionLevel = .passive
            return quiet
        }
        PushShownAlerts.shared.record(room: room, date: item.date)
        let preferences = NotificationSettingsStore.shared.current
        let channel = ShareHandoff.shared?.directory(account: account)?.channels.first { $0.room == room }
        // A mention is a kind of message: with New messages off, it doesn't alert either.
        let note = MessagesPushWords.note(
            item.message, sender: item.sender, senderName: item.senderName, roomID: room, roomName: item.roomName,
            isDirect: item.isDirect, ownUserID: item.ownUserID, date: item.date,
            asMention: preferences.isOn(MessagesNotifications.message), channel: channel, eventID: event
        )
        // Turned off since the push was sent: the plain, quiet "New message" shows instead.
        let asMessage = MessagesPushWords.note(
            item.message, sender: item.sender, senderName: item.senderName, roomID: room, roomName: item.roomName,
            isDirect: item.isDirect, ownUserID: item.ownUserID, date: item.date, asMention: false, channel: channel, eventID: event
        )
        guard let alert = PlannedAlert.plan(note, preferences: preferences, now: Date(), owner: account)
            ?? PlannedAlert.plan(asMessage, preferences: preferences, now: Date(), owner: account) else {
            // iOS always shows something for a push. With this kind off, that's a plain line with no sound, preserving target.
            let quiet = UNMutableNotificationContent()
            quiet.title = "Totality"
            quiet.body = "New message"
            quiet.interruptionLevel = .passive
            quiet.threadIdentifier = room
            quiet.categoryIdentifier = PlannedAlert.category(for: [])
            quiet.userInfo = NotificationTarget(module: .messages, kind: "chat", item: room, owner: account, event: event).userInfo
            return quiet
        }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.subtitle = alert.subtitle
        content.body = alert.body
        content.threadIdentifier = alert.thread
        content.categoryIdentifier = alert.category
        content.userInfo = alert.userInfo
        // A group's channels and docs arrive together, so only the newest line about them stays.
        if note.target.module == .groups, note.target.kind == MessagesPushWords.partKind {
            let center = UNUserNotificationCenter.current()
            let earlier = await center.deliveredNotifications().map(\.request).filter {
                guard let target = NotificationTarget(userInfo: $0.content.userInfo) else { return false }
                return target.module == .groups && target.kind == MessagesPushWords.partKind && target.owner == account
            }.map(\.identifier)
            if !earlier.isEmpty { center.removeDeliveredNotifications(withIdentifiers: earlier) }
        }
        // The phone is ringing for this one already.
        if alert.isQuiet || (item.message == .call && SharedContainer.ringsCalls) {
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
        var replacement = false
        /// A post that keeps a group in step, not a change to a chat.
        var isGroupUpdate = false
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
            // The SDK's notification message type omits replacement relations.
            // Read the encrypted envelope before asking it to format anything.
            var components = URLComponents(string: session.homeserverUrl)
            components?.path = "/_matrix/client/v3/rooms/\(room)/event/\(event)"
            guard let url = components?.url else { return nil }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
            request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 200, MatrixTextEdit.isReplacement(data) {
                return Found(message: .unknown, sender: "", senderName: nil, roomName: "", isDirect: false,
                             ownUserID: nil, date: Date(), replacement: true)
            }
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
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
                let date = Date(timeIntervalSince1970: TimeInterval(timeline.timestamp()) / 1000)
                let content = try? timeline.content()
                // An answer, a decline or the end of a call is nothing to alert about.
                if case .messageLike(.roomMessage(let type, _)) = content, let signal = voice(type), signal.kind != .invite {
                    return Found(message: .unknown, sender: "", senderName: nil, roomName: "", isDirect: false,
                                 ownUserID: nil, date: date, replacement: true)
                }
                if case .messageLike(.roomMessage(.other(let type, let body), _)) = content,
                   ChannelPins.isControl(type) || SharedRoomMarker.isBackground(type: type, body: body) {
                    return Found(message: .unknown, sender: "", senderName: nil, roomName: "", isDirect: false,
                                 ownUserID: nil, date: date, replacement: true, isGroupUpdate: !ChannelPins.isControl(type))
                }
                return Found(message: message(content), sender: timeline.senderId(),
                             senderName: item.senderInfo.displayName, roomName: roomName, isDirect: isDirect,
                             ownUserID: own, date: date)
            }
        } catch {
            return nil
        }
    }

    /// The step of a voice call a message carries, if it's one.
    private static func voice(_ type: MessageType) -> VoiceSignal? {
        guard case .notice(let notice) = type, let formatted = notice.formatted,
              case .unknown(let format) = formatted.format else { return nil }
        return VoiceSignal(type: format, payload: formatted.body)
    }

    private static func message(_ content: TimelineEventContent?) -> PushedMessage {
        guard case .messageLike(let like) = content else { return .unknown }
        switch like {
        case .roomMessage(let type, _):
            switch type {
            case .text(let text): return .text(PrivatePost.words(text.body))
            case .emote(let emote): return .text(emote.body)
            case .notice(let notice):
                if let formatted = notice.formatted, case .unknown(OnceEvent.messageType) = formatted.format {
                    return .onceStatus(formatted.body)
                }
                if let signal = voice(type) { return signal.kind == .invite ? .call : .unknown }
                return .text(notice.body)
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

/// The fallback content, made once and never changed, handed to the task that may deliver it.
private final class ContentBox: @unchecked Sendable {
    let content: UNNotificationContent
    init(_ content: UNNotificationContent) { self.content = content }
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
