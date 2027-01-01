#if canImport(MatrixRustSDK)
import Foundation
@preconcurrency import MatrixRustSDK
import TotalityCore
import TotalityMessages
import TotalityGroups
#if os(iOS)
import UIKit
#endif

/// Messages over Totality's Matrix server, through matrix-rust-sdk. Nothing here logs, and the Matrix
/// access token only ever sits in the Keychain and inside the SDK. It lives in the app rather than the
/// TotalityMessages package because the SDK ships for iPhone only, and the package's tests run on the Mac.
final class MatrixMessagesService: MessagesService, @unchecked Sendable {
    static let homeserver = "https://matrix.usetotality.com"
    static let serverName = "usetotality.com"

    let account: String
    let userID: String
    /// Shared task lists reach it from `MatrixTaskRooms`, in the app.
    let client: Client
    var registrationDeviceID: String? { try? client.session().deviceId }
    private let sync: SyncService
    let composerStore: ComposerStore?
    let searchStore: GroupSearchStore
    /// Shared rooms' posts, decrypted once. It ends with this connection, and so with the account.
    let sharedPosts = SharedPostCache()
    private let edits: MatrixEditStore
    private var needsSuppression = true
    /// Rooms with no chat messages whose alerts this phone has turned off, or is turning off.
    private var quietedRooms: Set<String> = []
    private var cleaning = false
    private var watchedRooms = Set<String>()
    /// Who a chat of two was with, once nobody else is in it.
    private var departed: [String: String] = [:]
    /// The newest message each chat's missed ones were fetched for.
    private var fetchedMissed: [String: Date] = [:]
    private var quietCounts: [String: (unread: Int, latest: Date?, quiet: Int)] = [:]
    private var previewTimers: [String: Task<Void, Never>] = [:]
    private var refreshRooms: (@Sendable () -> Void)?
    private let lock = NSLock()
    private var handles: [TaskHandle] = []
    private var roomList: RoomList?
    private var roomListResult: RoomListEntriesWithDynamicAdaptersResult?
    private var rooms: [Room] = []
    private var summaryRound = 0
    private var joinedSharedRooms: Set<String> = []
    /// Who's in each shared room, as counts and roles. One this account is only invited to is empty.
    private struct RoomPeople: Equatable {
        var joined: UInt64 = 0
        var invited: UInt64 = 0
        var levels: [String: Int64] = [:]
    }
    /// A change means someone was asked in, joined, left or was given another role.
    private var sharedRoomPeople: [String: RoomPeople] = [:]
    private var sharedRoomMembershipChanged: (@Sendable () -> Void)?
    private var sharedRoomPosted: (@Sendable (String) -> Void)?
    private var pusherRegistration: (key: String, at: Date)?
    private var registeringPusher = false
    private var isOnline = false
    private var callsHolding = 0
    /// The message store is closed, so iOS can suspend the app. It has to be opened again before anything else.
    private var isPaused = false
    /// Closing was tried, whether or not it worked, so it has to be opened again.
    private var needsResume = false
    /// Set once, when its account is done with it. Nothing opens or syncs it after that.
    private var isStopped = false
    private var lastTurn: Task<Void, Never>?

    private init(account: String, client: Client, sync: SyncService, edits: MatrixEditStore, composerStore: ComposerStore, searchStore: GroupSearchStore) throws {
        self.searchStore = searchStore
        self.composerStore = composerStore
        self.edits = edits
        self.account = account
        self.client = client
        self.sync = sync
        userID = try client.userId()
    }

    private typealias Opening = (task: Task<MatrixMessagesService, any Error>, isForCall: Bool)
    /// The one connection each account may have opening. Messages and a call both wait for it, so a store is never
    /// opened twice. It stays here until it has finished, whoever is waiting.
    @MainActor private static var opening: [String: Opening] = [:]
    /// Opened by a call before Messages was, and kept alive until Messages takes it over.
    @MainActor private static var openedForCall: MatrixMessagesService?

    @MainActor private static func start(
        account: String, isForCall: Bool, pass: @escaping @Sendable () async throws -> String
    ) -> Task<MatrixMessagesService, any Error> {
        let task = Task { @MainActor in
            defer { opening[account] = nil }
            let service = try await connect(account: account, isForCall: isForCall, pass: pass)
            if isForCall { openedForCall = service }
            return service
        }
        opening[account] = (task, isForCall)
        return task
    }

    /// Messages' own connection. One a call is opening or has opened is taken over. If that one failed, perhaps
    /// for want of a sign-in, this opens its own.
    @MainActor static func open(account: String, pass: @escaping @Sendable () async throws -> String) async throws -> MatrixMessagesService {
        while let running = opening[account] {
            if let service = try? await running.task.value, latest === service { return await takeOver(service) }
        }
        if let early = openedForCall, early.account == account, latest === early { return await takeOver(early) }
        return try await start(account: account, isForCall: false, pass: pass).value
    }

    @MainActor private static func takeOver(_ service: MatrixMessagesService) async -> MatrixMessagesService {
        if openedForCall === service { openedForCall = nil }
        // Paused if the call ended with Totality in the background.
        await service.syncForCall()
        return service
    }

    /// The connection for a call, which may be the first thing to need one: iOS starts Totality for it, perhaps
    /// with the phone locked, when Messages can't tell who is signed in. Only a store this phone already has and
    /// can read is opened. It never signs in and never starts a store afresh.
    @MainActor static func openForCall(account: String) async throws -> MatrixMessagesService {
        if let running = opening[account] { return try await running.task.value }
        if let latest, latest.account == account { return latest }
        let keys = KeychainKeyStore(service: "app.totality.messages", afterFirstUnlock: true)
        let secrets = MessagesSecrets(keys: keys, account: account)
        guard MessagesStorePaths.existing(account: account) != nil,
              try keys.load(secrets.storeKeyName) != nil, try keys.load(secrets.sessionName) != nil else { throw MessagesError.notSignedIn }
        return try await start(account: account, isForCall: true) { throw MessagesError.notSignedIn }.value
    }

    /// Signing out ends a connection only a call was using.
    @MainActor static func closeOpenedForCall() async {
        for running in opening.values where running.isForCall { _ = try? await running.task.value }
        guard let early = openedForCall else { return }
        openedForCall = nil
        await early.stop()
    }

    /// Opens this account's stores, signs in with a fresh one-minute pass if there's no saved session,
    /// and starts syncing.
    private static func connect(
        account: String,
        isForCall: Bool = false,
        keys: any KeyStore = KeychainKeyStore(service: "app.totality.messages", afterFirstUnlock: true),
        pass: @Sendable () async throws -> String
    ) async throws -> MatrixMessagesService {
        do {
            let paths = try MessagesStorePaths(account: account)
            let secrets = MessagesSecrets(keys: keys, account: account)
            let storeKey = try secrets.storeKey(for: paths)
            // Saved before the notification extension existed: saved again so it can open them while the
            // phone is locked.
            if let keychain = keys as? KeychainKeyStore {
                try? keychain.reprotect(secrets.storeKeyName)
                try? keychain.reprotect(secrets.sessionName)
            }
            let client = try await ClientBuilder()
                .homeserverUrl(url: homeserver)
                .threadsEnabled(enabled: true, threadSubscriptions: false)
                .sqliteStore(config: SqliteStoreBuilder(dataPath: paths.data.path, cachePath: paths.cache.path).key(key: storeKey))
                .enableAutomaticBackPagination(enableAutomaticBackPagination: true)
                .withSearchIndexStore(path: paths.data.appendingPathComponent("search-index").path, key: storeKey.base64EncodedString())
                .slidingSyncVersionBuilder(versionBuilder: .native)
                // Something cut off as Totality is left is tried again within seconds of coming back. The library's own wait
                // grows to a minute.
                .requestConfig(config: RequestConfig(retryLimit: nil, timeout: nil, maxConcurrentRequests: nil, maxRetryTime: 5_000))
                // This device gets its own cross-signing on first sign-in, and older messages are fetched
                // from the backup when one can't be opened.
                .autoEnableCrossSigning(autoEnableCrossSigning: true)
                .backupDownloadStrategy(backupDownloadStrategy: .afterDecryptionFailure)
                // The notification extension opens this same store to read a new message; the lock keeps
                // the two processes from writing the crypto store at once.
                .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: "app"))
                // With two processes, whichever refreshes the sign-in saves it where the other reads it.
                .setSessionDelegate(sessionDelegate: KeychainSessionDelegate(keys: keys, name: secrets.sessionName))
                .build()
            if let saved = try keys.load(secrets.sessionName), let session = try? JSONDecoder().decode(StoredSession.self, from: saved) {
                try await client.restoreSession(session: session.sdk)
            } else {
                try await client.customLoginWithJwt(jwt: try await pass(), initialDeviceName: deviceName, deviceId: nil)
                try keys.save(try JSONEncoder().encode(StoredSession(try client.session())), as: secrets.sessionName)
            }
            let sync = try await client.syncService().withOfflineMode().finish()
            let search = GroupSearchStore(directory: paths.data.appendingPathComponent("group-search"), storeKey: storeKey)
            let edits = try MatrixEditStore(file: paths.data.appendingPathComponent("edits.sealed"), storeKey: storeKey) { target in
                Task { await search.redact(room: target.room, event: target.event) }
            }
            let drafts = ComposerStore(directory: paths.data.appendingPathComponent("drafts"), storeKey: storeKey)
            try drafts.sweepStaging()
            let service = try MatrixMessagesService(account: account, client: client, sync: sync, edits: edits, composerStore: drafts, searchStore: search)
            service.watchEdits(in: client.rooms().filter { $0.membership() == .joined })
            await sync.start()
            let backfill = client.runSearchBackfill(strategy: .foreground)
            service.lock.withLock { service.handles.append(backfill) }
            Task { await service.retryRedactions() }
            // A connection that outlived a sign-out or account switch never names its account to the extension.
            let current = await AccountSetup.accountID?()
            await MainActor.run {
                Self.latest = service
                if current == account { SharedContainer.account = account }
            }
            let settle: @Sendable () async -> Void = {
                await service.ensureEncryptedPushRules()
                if let device = await MainActor.run(body: { PushSetup.device }) { await service.setPusher(device: device) }
            }
            // A ringing call doesn't wait for either.
            if isForCall { Task { await settle() } } else { await settle() }
            return service
        } catch {
            throw Self.translate(error)
        }
    }

    /// The service signed in most recently, so a push token that arrives later can still set the pusher.
    @MainActor static weak var latest: MatrixMessagesService?
    /// How long a pusher is taken to still be there. The homeserver drops one the push service turned away,
    /// and nothing tells the phone, so opening the app soon after sets it again.
    static let pusherInterval: TimeInterval = 5 * 60
    static let pushGateway = "https://usetotality.com/_matrix/push/v1/notify"

    /// Stops the homeserver pushing to this phone, for when Messages alerts are turned off: the extension
    /// can't hide an alert once it has arrived.
    func removePusher(device: Data) async {
        lock.withLock { pusherRegistration = nil }
        await MainActor.run { SharedContainer.matrixPusherActive = false }
        try? await client.deletePusher(identifiers: PusherIdentifiers(pushkey: PushClient.hex(device), appId: "app.totality.ios"))
    }

    /// Registers this phone with the homeserver as a pusher (issue 232), so a new message or Friends post
    /// wakes it through `server/push`. `event_id_only` keeps message text out of the note.
    /// Pass `force: true` on launch or push wake to bypass the throttle after a server gate-key rotation.
    func setPusher(device: Data, force: Bool = false) async {
        guard await MainActor.run(body: { NotificationsSetup.messagesAlertsOn }) else {
            await removePusher(device: device)
            return
        }
        let hex = PushClient.hex(device)
        let shouldRegister = lock.withLock {
            guard !registeringPusher else { return false }
            if !force, let registered = pusherRegistration, registered.key == hex,
               Date().timeIntervalSince(registered.at) < Self.pusherInterval { return false }
            registeringPusher = true
            return true
        }
        guard shouldRegister else { return }
        defer { lock.withLock { registeringPusher = false } }
        do {
            // Register with the gateway before Matrix can send it a token to reject.
            try await PushSetup.shared.registerMatrixDevice(device, for: account)
            try await client.setPusher(
                identifiers: PusherIdentifiers(pushkey: hex, appId: "app.totality.ios"),
                kind: .http(data: HttpPusherData(url: Self.pushGateway, format: .eventIdOnly, defaultPayload: nil)),
                appDisplayName: "Totality", deviceDisplayName: Self.deviceName, profileTag: nil, lang: "en", append: false
            )
            lock.withLock { pusherRegistration = (hex, Date()) }
            await MainActor.run { SharedContainer.matrixPusherActive = true }
        } catch {
            lock.withLock { pusherRegistration = nil }
            await MainActor.run { SharedContainer.matrixPusherActive = false }
        }
    }

    func setMuted(_ chat: String, muted: Bool, isOneToOne: Bool) async throws {
        let notifications = await client.getNotificationSettings()
        if muted {
            try await notifications.setRoomNotificationMode(roomId: chat, mode: .mute)
        } else {
            try await notifications.unmuteRoom(roomId: chat, isEncrypted: true, isOneToOne: isOneToOne)
        }
    }

    /// Turns off alerts for posts in rooms that never hold a chat message. The homeserver can't read them, so each one
    /// would arrive as "New message" with nothing to open, and the phone can't take an alert back. Only encrypted posts
    /// are covered, so being invited to one of these rooms again still alerts.
    private func quietRoomsWithoutMessages(_ rooms: Set<String>) async {
        let new = lock.withLock { () -> Set<String> in
            let new = rooms.subtracting(quietedRooms)
            quietedRooms.formUnion(new)
            return new
        }
        guard !new.isEmpty else { return }
        var left = new
        // Tried again the next time the rooms are read.
        defer { lock.withLock { quietedRooms.subtract(left) } }
        struct Rules: Decodable {
            struct Rule: Decodable { let rule_id: String }
            let override: [Rule]
        }
        struct Condition: Encodable { var kind = "event_match"; let key: String; let pattern: String }
        struct NewRule: Encodable { let conditions: [Condition]; let actions: [String] }
        do {
            guard let all = Self.clientURL(path: "/pushrules/global/") else { return }
            let (data, response) = try await URLSession.shared.data(for: Self.freshRead(all, client: client))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            let known = Set(try JSONDecoder().decode(Rules.self, from: data).override.map(\.rule_id))
            for room in new {
                let rule = "app.totality.quiet.\(room)"
                if !known.contains(rule) {
                    guard let url = Self.clientURL(path: "/pushrules/global/override/\(rule)") else { continue }
                    var request = try Self.freshRead(url, client: client)
                    request.httpMethod = "PUT"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try JSONEncoder().encode(NewRule(conditions: [
                        Condition(key: "room_id", pattern: room), Condition(key: "type", pattern: "m.room.encrypted"),
                    ], actions: []))
                    let (_, answer) = try await URLSession.shared.data(for: request)
                    guard let status = (answer as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { continue }
                }
                left.remove(room)
            }
        } catch {
            return
        }
    }

    /// Ensures encrypted DMs, groups, channels, and invites notify so Tuwunel calls the push gateway.
    private func installSuppression() async {
        // The gateway receives event IDs only and iOS cannot retract an alert.
        // Suppress replacements at the homeserver using the unencrypted relation.
        if let url = Self.clientURL(path: "/pushrules/global/override/app.totality.suppress_edits"),
           var request = try? Self.freshRead(url, client: client) {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(#"{"conditions":[{"kind":"event_match","key":"content.m\\.relates_to.rel_type","pattern":"m.replace"}],"actions":[]}"#.utf8)
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }
                lock.withLock { needsSuppression = false }
            } catch {
                // Leave the rule pending for the next connection.
                return
            }
        }
    }

    private func ensureEncryptedPushRules() async {
        await installSuppression()
        let notifications = await client.getNotificationSettings()
        if await notifications.getDefaultRoomNotificationMode(isEncrypted: true, isOneToOne: true) != .allMessages {
            try? await notifications.setDefaultRoomNotificationMode(isEncrypted: true, isOneToOne: true, mode: .allMessages)
        }
        if await notifications.getDefaultRoomNotificationMode(isEncrypted: true, isOneToOne: false) != .allMessages {
            try? await notifications.setDefaultRoomNotificationMode(isEncrypted: true, isOneToOne: false, mode: .allMessages)
        }
        if (try? await notifications.isInviteForMeEnabled()) == false {
            try? await notifications.setInviteForMeEnabled(enabled: true)
        }
    }

    private func remoteRevisions(_ target: MatrixEditStore.Target) async throws -> Set<String> {
        struct Page: Decodable {
            struct Event: Decodable { let event_id: String; let sender: String }
            let chunk: [Event]
            let next_batch: String?
        }
        guard let base = Self.clientURL(path: "/rooms/\(target.room)/relations/\(target.event)/m.replace") else {
            throw URLError(.badURL)
        }
        var result = Set<String>()
        var tokens = Set<String>()
        var next: String?
        repeat {
            var url = base
            if let next {
                guard tokens.insert(next).inserted else { throw URLError(.badServerResponse) }
                url.append(queryItems: [URLQueryItem(name: "from", value: next)])
            }
            let (data, response) = try await URLSession.shared.data(for: Self.freshRead(url, client: client))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let page = try JSONDecoder().decode(Page.self, from: data)
            result.formUnion(page.chunk.filter { $0.sender == userID }.map(\.event_id))
            next = page.next_batch
        } while next != nil
        return result
    }

    private func retryRedactions() async {
        guard lock.withLock({ if cleaning { return false }; cleaning = true; return true }) else { return }
        defer { lock.withLock { cleaning = false } }
        for (target, known) in edits.pending {
            guard let room = try? client.getRoom(roomId: target.room), room.membership() == .joined else { continue }
            var ids = known
            var fetched = false
            do {
                let history = try await room.loadOrFetchEventWithRelations(eventId: target.event, relationFilter: [.replacement])
                guard history.event.senderId() == userID else {
                    edits.finish(target, attempted: [], failed: [], fetched: true)
                    continue
                }
                ids.formUnion(history.relatedEvents.filter { $0.senderId() == userID }.map { $0.eventId() })
                fetched = true
            } catch {
                // Still attempt the server lookup and known IDs. Retry discovery on sync.
            }
            do {
                ids.formUnion(try await remoteRevisions(target))
            } catch {
                fetched = false
            }
            var failed = Set<String>()
            for id in ids {
                do { try await room.redact(eventId: id, reason: nil) }
                catch { failed.insert(id) }
            }
            edits.finish(target, attempted: ids, failed: failed, fetched: fetched)
        }
    }

    /// Starting and pausing happen one after another in the order they were asked for, so leaving and coming
    /// straight back never ends with the store closed. A cancelled caller doesn't cut one short.
    private func inTurn(_ step: @escaping @Sendable () async -> Void) async {
        let task = lock.withLock {
            let before = lastTurn
            let next = Task {
                await before?.value
                await step()
            }
            lastTurn = next
            return next
        }
        await task.value
    }

    /// Opens the store if it was closed, and starts the sync unless it's running.
    @discardableResult
    func startSync(onlyOnScreen: Bool = false) async -> Bool {
        await inTurn { [self] in
            guard !lock.withLock({ isStopped }) else { return }
            if lock.withLock({ needsResume }) {
                // Looked at in its turn, so a pause that came first isn't undone.
                if onlyOnScreen, await !Self.isOnScreen() { return }
                // Left as paused if it can't be opened, so the next time tries again.
                do {
                    do { try await client.resume() } catch {
                        try await Task.sleep(for: .milliseconds(300))
                        try await client.resume()
                    }
                } catch { return }
                lock.withLock {
                    isPaused = false
                    needsResume = false
                }
            } else if lock.withLock({ isOnline }) {
                return
            }
            await sync.start()
            // Signed out while it was starting.
            if lock.withLock({ isStopped }) { await sync.stop() }
        }
        return lock.withLock { !needsResume && !isStopped }
    }

    var isOpen: Bool { lock.withLock { !needsResume && !isStopped } }

    /// Opens the store for something that needs it, if Totality is on screen. In the background only its own work opens
    /// it, so anything else stops here and starts again with everything read afresh.
    func openForUse() async throws {
        guard !isOpen else { return }
        guard await startSync(onlyOnScreen: true) else {
            throw SharedRoomError.stillOpening
        }
    }

    private static func isOnScreen() async -> Bool {
        #if os(iOS)
        await MainActor.run { UIApplication.shared.applicationState != .background }
        #else
        true
        #endif
    }

    func wakeSync() async {
        // Nothing below works with the store closed. The next wake tries again.
        guard await startSync() else { return }
        if lock.withLock({ needsSuppression }) { await installSuppression() }
        await retryRedactions()
        if let device = await MainActor.run(body: { PushSetup.device }) {
            await setPusher(device: device)
        }
    }

    /// Stopping the sync isn't enough: sends, uploads and its own upkeep still write to the store, and iOS kills an
    /// app it suspends partway through a write (0xdead10cc). This waits for those and lets go of the files.
    func pauseSync() async {
        await inTurn { [self] in
            guard lock.withLock({ callsHolding == 0 && !isPaused }) else { return }
            await sync.stop()
            // A call began while it stopped.
            guard lock.withLock({ callsHolding == 0 }) else { return await sync.start() }
            lock.withLock {
                needsResume = true
                isOnline = false
            }
            // Only a store that did close counts, so the next time it's asked for tries again.
            for _ in 0..<3 {
                do {
                    try await client.pause()
                    return lock.withLock { isPaused = true }
                } catch { try? await Task.sleep(for: .milliseconds(300)) }
            }
        }
    }

    /// A call keeps the sync going with Totality in the background, so its end reaches this phone.
    func holdForCall() {
        lock.withLock { callsHolding += 1 }
    }

    func syncForCall() async {
        await startSync()
    }

    func releaseAfterCall() {
        lock.withLock { callsHolding = max(0, callsHolding - 1) }
    }

    /// Asks the server to ring the other person's phones (server/matrix-guard). It learns that this account is
    /// calling in this chat, and says nothing about whether anyone could be rung. False means too many calls.
    func ring(room: String, call: UUID) async -> Bool {
        guard let url = URL(string: Self.homeserver + "/_matrix/client/unstable/app.totality.ring"),
              var request = try? Self.freshRead(url, client: client) else { return true }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["room_id": room, "call_id": call.uuidString.lowercased()])
        let answer = try? await URLSession.shared.data(for: request)
        return (answer?.1 as? HTTPURLResponse)?.statusCode != 429
    }

    func stop() async {
        let old = lock.withLock {
            isStopped = true
            for timer in previewTimers.values { timer.cancel() }
            previewTimers.removeAll()
            defer { handles = []; refreshRooms = nil; roomListResult = nil; roomList = nil; rooms = [] }
            return handles
        }
        old.forEach { $0.cancel() }
        await MainActor.run { if Self.latest === self { Self.latest = nil } }
        await sync.stop()
    }

    // MARK: Connection

    func observeConnection(_ onChange: @escaping @Sendable (Connection) -> Void) {
        let client = client
        let handle = sync.state(listener: SyncStateListener { [weak self] state in
            switch state {
            case .running:
                self?.lock.withLock { self?.isOnline = true }
                onChange(.online)
                // A queue that hit an error while offline stays paused until it's switched back on.
                Task {
                    await client.enableAllSendQueues(enable: true)
                    if let self {
                        if self.lock.withLock({ self.needsSuppression }) { await self.installSuppression() }
                        await self.retryRedactions()
                    }
                    if let self, let device = await MainActor.run(body: { PushSetup.device }) {
                        await self.setPusher(device: device)
                    }
                }
            case .offline, .error:
                self?.lock.withLock { self?.isOnline = false }
                onChange(.offline)
            case .idle, .terminated:
                self?.lock.withLock { self?.isOnline = false }
                onChange(.connecting)
            }
        })
        lock.withLock { handles.append(handle) }
    }

    // MARK: Chats and requests

    func observeSharedRoomMembership(_ onChange: @escaping @Sendable () -> Void) {
        lock.withLock { sharedRoomMembershipChanged = onChange }
    }

    func observeSharedRoomPosts(_ onPost: @escaping @Sendable (String) -> Void) {
        lock.withLock { sharedRoomPosted = onPost }
    }

    func observeChats(_ onChange: @escaping @Sendable ([ChatSummary]) -> Void) async throws {
        do {
            let list = try await sync.roomListService().allRooms()
            let result = list.entriesWithDynamicAdapters(pageSize: 500, listener: RoomsListener { [weak self] updates in
                self?.roomsChanged(updates, onChange: onChange)
            })
            _ = result.controller().setFilter(kind: .all(filters: [.nonLeft, .nonSpace]))
            let stream = result.entriesStream()
            lock.withLock {
                roomList = list
                roomListResult = result
                handles.append(stream)
            }
        } catch {
            throw Self.translate(error)
        }
    }

    private func watchEdits(in joined: [Room]) {
        for room in joined where lock.withLock({ watchedRooms.insert(room.id()).inserted }) {
            let id = room.id()
            let listener = EditListener(room: id, own: userID, store: edits, posted: { [weak self] in
                guard let self else { return }
                let tell = self.lock.withLock { self.joinedSharedRooms.contains(id) ? self.sharedRoomPosted : nil }
                tell?(id)
            }, refresh: { [weak self] in
                guard let self else { return }
                let refresh = self.lock.withLock { self.refreshRooms }
                refresh?()
            })
            let subscriptions = listener.subscribe(room)
            lock.withLock { handles += subscriptions }
        }
    }

    private func roomsChanged(_ updates: [RoomListEntriesUpdate], onChange: @escaping @Sendable ([ChatSummary]) -> Void) {
        let (snapshot, round) = lock.withLock {
            refreshRooms = { [weak self] in self?.roomsChanged([], onChange: onChange) }
            for update in updates { Self.change(update).apply(to: &rooms) }
            summaryRound += 1
            return (rooms, summaryRound)
        }
        let me = userID
        Task { await self.retryRedactions() }
        Task {
            // Clear a card for a departed room before awaiting room info or chat summaries.
            let joined = client.rooms().filter { $0.membership() == .joined }
            let joinedIDs = Set(joined.map { $0.id() })
            watchEdits(in: joined)
            let left = lock.withLock { () -> (@Sendable () -> Void)? in
                guard round == summaryRound, !joinedSharedRooms.isSubset(of: joinedIDs) else { return nil }
                joinedSharedRooms.formIntersection(joinedIDs)
                return sharedRoomMembershipChanged
            }
            left?()

            // Membership protects live cards even when their rooms aren't on this page of chat summaries.
            var sharedRooms: Set<String> = []
            var withoutMessages: Set<String> = []
            var people: [String: RoomPeople] = [:]
            for room in client.rooms() where room.membership() == .joined || room.membership() == .invited {
                guard let info = try? await room.roomInfo(),
                      SharedRoomMarker.isSharedRoom(name: info.rawName, topic: info.topic) else { continue }
                if info.membership == .joined {
                    sharedRooms.insert(info.id)
                    // By topic alone: anyone can name a chat "Totality group", and its alerts must stay.
                    if SharedRoomMarker.hasNoMessages(name: nil, topic: info.topic) { withoutMessages.insert(info.id) }
                    people[info.id] = RoomPeople(joined: info.joinedMembersCount, invited: info.invitedMembersCount,
                                                 levels: info.powerLevels?.userPowerLevels() ?? [:])
                } else if info.membership == .invited {
                    people[info.id] = RoomPeople()
                }
            }
            let quiet = withoutMessages
            Task { await self.quietRoomsWithoutMessages(quiet) }
            let membershipChanged = lock.withLock { () -> (@Sendable () -> Void)? in
                guard round == summaryRound, joinedSharedRooms != sharedRooms || sharedRoomPeople != people else { return nil }
                joinedSharedRooms = sharedRooms
                sharedRoomPeople = people
                return sharedRoomMembershipChanged
            }
            membershipChanged?()

            var summaries: [ChatSummary] = []
            for room in snapshot {
                guard let info = try? await room.roomInfo(), !info.isSpace else { continue }
                if let summary = await self.summary(of: room, info: info, ownUserID: me) { summaries.append(summary) }
            }
            // Only the newest round is shown, so a slow older one can't put back a stale list.
            if lock.withLock({ round == summaryRound }) { onChange(summaries) }
        }
    }

    static func clientURL(path: String) -> URL? {
        var components = URLComponents(string: homeserver)
        components?.path = "/_matrix/client/v3" + path
        return components?.url
    }

    static func freshRead(_ url: URL, client: Client) throws -> URLRequest {
        let session = try client.session()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// The device list belongs to the SDK session, never to a browser-supplied account or device.
    static func revokeOtherSessions(
        account: String, connected: MatrixMessagesService?, only target: String? = nil,
        pass: @Sendable () async throws -> String
    ) async throws {
        struct Device: Decodable { let device_id: String }
        struct ListResponse: Decodable { let devices: [Device] }
        struct Challenge: Decodable { let session: String }
        let session: StoredSession
        if let connected {
            guard connected.account == account else { throw URLError(.userAuthenticationRequired) }
            session = StoredSession(try connected.client.session())
            guard session.userId == connected.userID else { throw URLError(.userAuthenticationRequired) }
        } else {
            // Messages may still be starting. Never guess which device to keep.
            let keys = KeychainKeyStore(service: "app.totality.messages", afterFirstUnlock: true)
            let secrets = MessagesSecrets(keys: keys, account: account)
            guard let saved = try keys.load(secrets.sessionName) else { throw URLError(.userAuthenticationRequired) }
            session = try JSONDecoder().decode(StoredSession.self, from: saved)
        }
        guard !session.deviceId.isEmpty,
              let listURL = Self.clientURL(path: "/devices"),
              let deleteURL = Self.clientURL(path: "/delete_devices") else { throw URLError(.badServerResponse) }
        var request = URLRequest(url: listURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var ids = try JSONDecoder().decode(ListResponse.self, from: data).devices.map(\.device_id)
        guard ids.contains(session.deviceId) else { throw URLError(.badServerResponse) }
        guard target != session.deviceId else { throw URLError(.userAuthenticationRequired) }
        if let target { ids = ids.filter { $0 == target } }
        let others = ids.filter { $0 != session.deviceId }
        guard !others.isEmpty else { return }

        request.url = deleteURL
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["devices": others])
        let (body, result) = try await URLSession.shared.data(for: request)
        let status = (result as? HTTPURLResponse)?.statusCode
        if status == 200 { return }
        guard status == 401 else { throw URLError(.badServerResponse) }
        let challenge = try JSONDecoder().decode(Challenge.self, from: body)
        let auth = ["type": "org.matrix.login.jwt", "session": challenge.session, "token": try await pass()]
        request.httpBody = try JSONSerialization.data(withJSONObject: ["devices": others, "auth": auth] as [String: Any])
        let (_, done) = try await URLSession.shared.data(for: request)
        guard (done as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    }

    static func isJoined(_ room: String, client: Client) async throws -> Bool {
        struct JoinedRooms: Decodable { var joined_rooms: [String] }
        guard let url = clientURL(path: "/joined_rooms") else { throw URLError(.badURL) }
        let (data, response) = try await URLSession.shared.data(for: freshRead(url, client: client))
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        if [401, 403].contains(status) { return false }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(JoinedRooms.self, from: data).joined_rooms.contains(room)
    }

    private func summary(of room: Room, info: RoomInfo, ownUserID: String) async -> ChatSummary? {
        // A shared task list's room belongs to Tasks, never to the chat list or requests.
        if SharedRoomMarker.isSharedRoom(name: info.rawName, topic: info.topic) { return nil }
        switch info.membership {
        case .invited:
            let inviter = info.inviter?.userId
            let name = inviter.map(MessagesUsername.display) ?? info.displayName ?? "Someone"
            // An invite carries no power levels, so a channel says so in its topic. Only text: no photo is fetched.
            let isChannel = !info.isDirect && ChannelMarker.isChannel(topic: info.topic)
            return ChatSummary(
                id: info.id,
                title: info.isDirect ? name : ChannelMarker.requestTitle(from: name, isChannel: isChannel),
                isRequest: true, from: inviter, lastActivity: nil, isGroup: !info.isDirect, isChannel: isChannel
            )
        case .joined:
            // Messages only shows end-to-end encrypted chats, so its label stays true.
            guard await room.isEncrypted() else { return nil }
            let previewResult = await previewSummary(await room.latestEvent(), room: room, ownUserID: ownUserID)
            let person = info.isDirect ? await otherPerson(in: room, info: info) : nil
            let title = Self.title(info, person: person) ?? "Chat"
            var unread = Int(info.numUnreadMessages)
            fetchMissed(in: room, info: info, latest: previewResult.time)
            unread -= await quietUnread(in: room, unread: unread, latest: previewResult.time)
            if info.isMarkedUnread { unread += 1 }
            // Capture the latest local event ID so local alert collection targets the exact message.
            let latestEventID: String?
            if unread > 0, let timeline = try? await room.timeline() {
                latestEventID = await timeline.latestEventId()
            } else {
                latestEventID = nil
            }
            // A group's photo is shown once you've joined, never on a request: fetching it would tell
            // the server, and so whoever invited you, that the request was looked at.
            return ChatSummary(
                id: info.id, title: title, lastMessage: previewResult.text, lastActivity: previewResult.time,
                unread: unread, isGroup: !info.isDirect, photo: info.isDirect ? nil : info.avatarUrl,
                otherPerson: person, lastSender: previewResult.sender,
                isChannel: Self.channelAccess(of: room, info: info) != nil,
                lastOnce: previewResult.lastOnce, mentions: Int(info.numUnreadMentions),
                isEmptied: info.isDirect && info.joinedMembersCount + info.invitedMembersCount <= 1,
                isCrowded: info.isDirect && info.joinedMembersCount + info.invitedMembersCount > 2,
                lastEventID: latestEventID
            )
        default:
            return nil
        }
    }

    /// After a time offline only a chat's newest message comes by itself, so three missed ones would count as
    /// one. When the server knows of more, they're fetched, and the library counts again. Its own number isn't
    /// shown: it can't tell a message from an edit.
    private func fetchMissed(in room: Room, info: RoomInfo, latest: Date?) {
        guard let latest, info.numUnreadMessages > 0, info.notificationCount > info.numUnreadMessages else { return }
        let isNew = lock.withLock {
            guard fetchedMissed[info.id] != latest else { return false }
            fetchedMissed[info.id] = latest
            return true
        }
        guard isNew else { return }
        let count = UInt16(min(info.notificationCount, 100))
        let id = info.id
        Task {
            do {
                _ = try await room.timeline().paginateBackwards(numEvents: count)
            } catch {
                // Tried again when the list next changes.
                lock.withLock { if fetchedMissed[id] == latest { fetchedMissed[id] = nil } }
            }
        }
    }

    /// How many of the unread messages are only hidden notes. The server counts "Opened" like any message, and
    /// a chat with nothing new to read shouldn't have a number on it.
    private func quietUnread(in room: Room, unread: Int, latest: Date?) async -> Int {
        guard unread > 0 else { return 0 }
        let id = room.id()
        if let known = lock.withLock({ quietCounts[id] }), known.unread == unread, known.latest == latest { return known.quiet }
        guard let timeline = try? await room.timeline() else { return 0 }
        let (updates, sink) = AsyncStream<[TimelineDiff]>.makeStream()
        let handle = await timeline.addListener(listener: TimelineDiffListener { sink.yield($0) })
        let patience = Task { try? await Task.sleep(for: .seconds(2)); sink.finish() }
        defer { handle.cancel(); patience.cancel(); sink.finish() }
        var iterator = updates.makeAsyncIterator()
        guard let first = await iterator.next() else { return 0 }
        var items: [TimelineItem] = []
        for diff in first { MatrixChat.change(diff).apply(to: &items) }
        let notes: [Bool] = items.compactMap { item in
            guard let event = item.asEvent(), !event.isOwn, case .msgLike(let like) = event.content else { return nil }
            guard case .message(let message) = like.kind else { return false }
            return message.msgType.quietNote != nil
        }
        let quiet = QuietNote.quietUnread(notes, unread: unread)
        lock.withLock { quietCounts[id] = (unread, latest, quiet) }
        return quiet
    }

    /// The person a chat of two is with. Someone who left, or blocked you, is still who it was with: the
    /// server stops counting them, and calling the chat an empty room would tell you what they did.
    private func otherPerson(in room: Room, info: RoomInfo) async -> String? {
        if let person = info.heroes.first(where: { $0.userId != userID })?.userId { return person }
        if let known = lock.withLock({ departed[info.id] }) { return known }
        guard let members = try? await room.members() else { return nil }
        var people: [String] = []
        while let chunk = members.nextChunk(chunkSize: 100) { people += chunk.map(\.userId) }
        guard let person = DirectChatRule.onlyOther(in: people, own: userID) else { return nil }
        lock.withLock { departed[info.id] = person }
        return person
    }

    private static func title(_ info: RoomInfo, person: String?) -> String? {
        // The library's own name for a chat with nobody else left in it is "Empty Room (was …)".
        if let person, info.isDirect, info.joinedMembersCount + info.invitedMembersCount <= 1 { return MessagesUsername.display(person) }
        return info.displayName ?? person.map(MessagesUsername.display)
    }

    private struct PreviewSummary {
        let text: String?
        let time: Date?
        let sender: String?
        let lastOnce: LastOncePreview?
    }

    /// The last message's words (or open-once mark/status), when, and who sent it if it wasn't you.
    private func previewSummary(_ latest: LatestEventValue, room: Room, ownUserID: String) async -> PreviewSummary {
        switch latest {
        case .none, .remoteInvite:
            return PreviewSummary(text: nil, time: nil, sender: nil, lastOnce: nil)
        case .remote(let timestamp, let sender, let isOwn, _, let content):
            let when = Self.date(timestamp)
            if let once = Self.oncePreview(content, sender: sender, isOwn: isOwn, ownUserID: ownUserID) {
                return PreviewSummary(text: once.fallbackText, time: when, sender: isOwn ? nil : sender, lastOnce: once.preview)
            }
            let validated: String?
            if case .msgLike(let like) = content, case .message(let message) = like.kind,
               message.isEdited || Self.isText(message.msgType) {
                validated = await validatedPreview(room, message: message, sender: sender, time: when, own: isOwn)
            } else {
                validated = Self.preview(content, isOwn: isOwn)
            }
            if let text = validated {
                return PreviewSummary(text: isOwn ? "You: \(text)" : text, time: when, sender: isOwn ? nil : sender, lastOnce: nil)
            }
            return PreviewSummary(text: nil, time: when, sender: nil, lastOnce: nil)
        case .local(let timestamp, _, _, let content, _):
            let when = Self.date(timestamp)
            if let once = Self.oncePreview(content, sender: ownUserID, isOwn: true, ownUserID: ownUserID) {
                return PreviewSummary(text: once.fallbackText, time: when, sender: nil, lastOnce: once.preview)
            }
            return PreviewSummary(text: Self.preview(content).map { "You: \($0)" }, time: when, sender: nil, lastOnce: nil)
        }
    }

    private static func isMessage(_ latest: LatestEventValue) -> Bool {
        switch latest {
        case .remote(_, _, _, _, .msgLike), .local: true
        default: false
        }
    }

    fileprivate static func isText(_ type: MessageType) -> Bool {
        if case .text = type { return true }
        return false
    }

    private func validatedPreview(_ room: Room, message: MessageContent, sender: String, time: Date, own: Bool) async -> String? {
        guard let states = try? await room.stateEvents(eventType: .roomRetention) else { return nil }
        let retention = states.first(where: { $0.stateKey.isEmpty })
        // Its own words are enough when it's neither edited nor able to run out. The timeline can be a moment
        // behind, or end in something other than a message, and neither makes the chat empty.
        if retention == nil, !message.isEdited { return PrivatePost.words(message.body) }
        guard let timeline = try? await room.timeline(), let id = await timeline.latestEventId(),
              let event = try? await timeline.getEventTimelineItemByEventId(eventId: id),
              event.sender == sender, Self.date(event.timestamp) == time,
              case .msgLike(let like) = event.content, case .message = like.kind else { return nil }
        if let retention {
            let state = DisappearingState(setting: Disappearing(stateJSON: retention.contentJson),
                                          since: retention.timestamp.map { Date(timeIntervalSince1970: Double($0) / 1000) })
            let item = ChatMessage(id: id, sender: sender, body: "", isOwn: own, time: time)
            if let since = state.since, time >= since, let lifetime = state.setting.lifetime {
                let delay = time.addingTimeInterval(lifetime).timeIntervalSinceNow
                if delay > 0 {
                    lock.withLock {
                        previewTimers[room.id()]?.cancel()
                        previewTimers[room.id()] = Task { [weak self] in
                            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                            guard let self else { return }
                            let refresh = self.lock.withLock { self.refreshRooms }
                            refresh?()
                        }
                    }
                }
            }
            let viewed = ViewedMark.read(room: room.id(), user: userID)
            guard !DisappearingRule.visible([item], state: state, now: Date(), viewedUpTo: viewed).isEmpty else {
                edits.remove(.init(room.id(), id), own: own, expired: true)
                if own { await retryRedactions() }
                return nil
            }
        }
        return MatrixChat.validatedEdit(event, room: room.id(), edits: edits)?.text
    }

    private static func oncePreview(
        _ content: TimelineItemContent,
        sender: String,
        isOwn: Bool,
        ownUserID: String
    ) -> (preview: LastOncePreview?, fallbackText: String?)? {
        guard case .msgLike(let like) = content, case .message(let message) = like.kind, !message.isEdited else { return nil }
        if let note = message.msgType.quietNote {
            guard note.type == OnceEvent.messageType else { return nil }
            return onceStatusPreview(note.payload, sender: sender, isOwn: isOwn, ownUserID: ownUserID)
        }
        switch message.msgType {
        case .image(let image) where ViewOnce.isViewOnce(filename: image.filename):
            let kind: LastOncePreview.Kind = isOwn ? .outgoingDelivered : .incomingNewPhoto
            let label = isOwn ? "Delivered" : "New photo"
            return (LastOncePreview(kind: kind, label: label), label)
        case .video(let video) where ViewOnce.isViewOnce(filename: video.filename):
            let kind: LastOncePreview.Kind = isOwn ? .outgoingDelivered : .incomingNewVideo
            let label = isOwn ? "Delivered" : "New video"
            return (LastOncePreview(kind: kind, label: label), label)
        default:
            return nil
        }
    }

    private static func onceStatusPreview(
        _ payload: String, sender: String, isOwn: Bool, ownUserID: String
    ) -> (preview: LastOncePreview?, fallbackText: String?) {
        guard let event = try? JSONDecoder().decode(OnceEvent.self, from: Data(payload.utf8)) else {
            return (nil, nil)
        }
        switch event.kind {
        case .opened, .replayed, .unsaved:
            if event.mediaSender == ownUserID {
                return (LastOncePreview(kind: .outgoingOpened, label: "Opened"), "Opened")
            }
            let kind: LastOncePreview.Kind = event.media == .video ? .incomingOpenedVideo : .incomingOpenedPhoto
            return (LastOncePreview(kind: kind, label: "Opened"), "Opened")
        case .screenshot:
            let line = isOwn ? "You took a screenshot" : "\(MessagesUsername.display(sender)) took a screenshot"
            return (nil, line)
        case .saved:
            let what = event.media == .video ? "video" : "photo"
            let line = isOwn ? "Saved a \(what)" : "\(MessagesUsername.display(sender)) saved a \(what)"
            return (nil, line)
        }
    }

    static func preview(_ content: TimelineItemContent, isOwn: Bool = false) -> String? {
        guard case .msgLike(let like) = content else { return nil }
        switch like.kind {
        case .message(let message):
            if case .other(let type, _) = message.msgType, ChannelPins.isControl(type) { return nil }
            guard !message.isEdited else { return nil }
            switch message.msgType {
            // Custom transport events can contain structured data, never preview text.
            case .other: return nil
            case .image: return "Photo"
            case .video: return "Video"
            case .audio(let audio):
                guard audio.voice != nil else { return "Audio" }
                return "Voice message, " + VoiceMessageMath.format(audio.audio?.duration ?? audio.info?.duration ?? 0)
            case .file: return "File"
            case .location: return "Location"
            default: return PrivatePost.words(message.body)
            }
        case .unableToDecrypt: return LockedMessage.placeholder(isOwn: isOwn)
        case .redacted: return "Message deleted"
        case .sticker: return "Sticker"
        default: return nil
        }
    }

    static func date(_ timestamp: Timestamp) -> Date {
        Date(timeIntervalSince1970: TimeInterval(timestamp) / 1000)
    }

    func accept(_ chat: String) async throws {
        let room: Room
        do {
            room = try self.room(chat)
            try await room.join()
        } catch {
            throw Self.translate(error)
        }
        // A chat that isn't end-to-end encrypted is left again rather than shown.
        guard await room.isEncrypted() else {
            try? await room.leave()
            throw MessagesError.failed("That chat isn't end-to-end encrypted, so Messages left it.")
        }
    }

    func decline(_ chat: String) async throws {
        do { try await room(chat).leave() } catch { throw Self.translate(error) }
    }

    func block(_ chat: String) async throws {
        do {
            let room = try room(chat)
            if let inviter = try await room.inviter()?.userId {
                try await client.ignoreUser(userId: inviter)
            }
            try await room.leave()
        } catch {
            throw Self.translate(error)
        }
    }

    func block(person: String, leaving chat: String?) async throws {
        do {
            try await client.ignoreUser(userId: person)
            if let chat { try await room(chat).leave() }
        } catch {
            throw Self.translate(error)
        }
    }

    func blocked() async throws -> [String] {
        do { return try await client.ignoredUsers() } catch { throw Self.translate(error) }
    }

    func unblock(_ person: String) async throws {
        do { try await client.unignoreUser(userId: person) } catch { throw Self.translate(error) }
    }

    func leave(_ chat: String) async throws {
        do { try await room(chat).leave() } catch { throw Self.translate(error) }
    }

    /// What a search hit says now. The saved timeline knows best. Past what it holds, the hit's own words are enough,
    /// so a search works with no connection. Only an edit that never reached this iPhone has to be fetched.
    private func words(of hit: MatrixRustSDK.MessageSearchResult, in room: Room, id: String) async throws -> (text: String, sender: String, time: Date)? {
        func read(_ event: EventTimelineItem) -> (text: String, sender: String, time: Date)? {
            guard case .msgLike(let like) = event.content, case .message(let content) = like.kind, Self.isText(content.msgType),
                  let text = MatrixChat.validatedEdit(event, room: id, edits: edits)?.text else { return nil }
            return (text, event.sender, Self.date(event.timestamp))
        }
        if let live = try? await room.timeline(),
           let event = try? await live.getEventTimelineItemByEventId(eventId: hit.eventId) { return read(event) }
        try Task.checkCancellation()
        guard case .msgLike(let like) = hit.content, case .message(let content) = like.kind, Self.isText(content.msgType) else { return nil }
        if let text = edits.resolveSaved(.init(id, hit.eventId), body: content.body, sender: hit.sender, isEdited: content.isEdited) {
            return (text, hit.sender, Self.date(hit.timestamp))
        }
        guard content.isEdited, !edits.isRemoved(.init(id, hit.eventId)), lock.withLock({ isOnline }) else { return nil }
        let focused = try await room.timelineWithConfiguration(configuration: TimelineConfiguration(
            focus: .event(eventId: hit.eventId, numContextEvents: 0, threadMode: .automatic(hideThreadedEvents: false)),
            filter: .all, internalIdPrefix: nil, dateDividerMode: .daily, trackReadReceipts: .disabled, reportUtds: false
        ))
        return try await read(focused.getEventTimelineItemByEventId(eventId: hit.eventId))
    }

    func searchMessageContent(_ query: String) async -> [TotalityMessages.MessageSearchResult] {
        await searchMessagePage(query, throughPage: 1).results
    }

    func searchMessagePage(_ query: String, throughPage: Int) async -> TotalityMessages.MessageSearchPage {
        let search = client.searchService()
        let listener = MessageMatches()
        let subscription = await search.subscribeToResults(listener: listener)
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let watch = MessageSearchWatch(changes: changes) { [search, subscription] in
            withExtendedLifetime(search) { subscription.cancel() }
        }
        do {
            try await search.setQuery(query: query)
            for page in 1...max(1, throughPage) {
                try Task.checkCancellation()
                guard !lock.withLock({ isStopped }) else { return .init() }
                if page > 1 {
                    guard case .idle(false) = search.paginationState() else { break }
                    try await search.paginate()
                }
                // Pagination and result diffs arrive on separate SDK queues.
                let deadline = ContinuousClock.now + .seconds(5)
                while search.paginationState() == .loading {
                    guard ContinuousClock.now < deadline else { return .init(failed: true) }
                    try await Task.sleep(for: .milliseconds(25))
                }
                try await Task.sleep(for: .milliseconds(25))
            }
        } catch { return .init(failed: !Task.isCancelled) }
        var matches: [TotalityMessages.MessageSearchResult] = []
        let terms = SearchText.terms(in: query)
        for case let .message(id, hit) in listener.observe(signal) {
            guard !Task.isCancelled, !lock.withLock({ isStopped }) else { return .init() }
            guard let room = try? room(id), room.membership() == .joined,
                  await room.isEncrypted(), await place(of: id) == .chat,
                  let states = try? await room.stateEvents(eventType: .roomRetention),
                  let (body, sender, time) = try? await words(of: hit, in: room, id: id),
                  !terms.isEmpty, terms.allSatisfy({ SearchText.find($0, in: body) != nil }) else { continue }
            var expiry: Date?
            if let retention = states.first(where: { $0.stateKey.isEmpty }),
               retention.timestamp.map({ Date(timeIntervalSince1970: Double($0) / 1000) <= time }) ?? true {
                let setting = Disappearing(stateJSON: retention.contentJson)
                if setting != .off {
                    guard let lifetime = setting.lifetime else { continue }
                    expiry = time.addingTimeInterval(lifetime)
                }
            }
            guard room.membership() == .joined, (expiry ?? .distantFuture) > Date() else { continue }
            matches.append(.init(roomID: id, roomTitle: room.displayName() ?? "Chat", eventID: hit.eventId,
                                 senderName: sender, snippet: body, timestamp: time, expiresAt: expiry))
        }
        let remaining = Set(listener.snapshot.compactMap { row -> String? in
            guard case let .message(room, hit) = row else { return nil }
            return room + "::" + hit.eventId
        })
        return .init(results: matches.filter { remaining.contains($0.id) },
                     hasMore: search.paginationState() == .idle(endReached: false), watch: watch)
    }

    func markChatRead(_ chat: String) async {
        guard let target = try? room(chat),
              let timeline = try? await target.timeline() else { return }
        try? await timeline.markAsRead(receiptType: .readPrivate)
    }

    private func room(_ id: String) throws -> Room {
        guard let room = try client.getRoom(roomId: id) else { throw MessagesError.failed("That chat isn't on this device yet.") }
        return room
    }

    // MARK: Key backup and this device's verification

    func settleKeys(recoverySecret secret: String?) async -> MessageKeys {
        let encryption = client.encryption()
        await encryption.waitForE2eeInitializationTasks()
        var state = encryption.recoveryState()
        for _ in 0..<50 where state == .unknown {
            try? await Task.sleep(for: .milliseconds(200))
            state = encryption.recoveryState()
        }
        guard let secret else {
            switch state {
            case .enabled:
                return encryption.verificationState() == .verified ? .backedUp : .canRestore
            case .incomplete:
                // Another device backed history up; the recovery key opens it here.
                return .canRestore
            case .disabled, .unknown:
                return .needsRecoveryKey
            }
        }
        do {
            switch state {
            case .enabled:
                break
            case .disabled:
                // The first device with the recovery key: sets up secret storage and the backup under it.
                _ = try await encryption.enableRecovery(waitForBackupsToUpload: false, passphrase: secret, progressListener: RecoveryProgress())
            case .incomplete:
                // Another device set it up: opening it brings the keys here and verifies this device.
                do {
                    try await encryption.recover(recoveryKey: secret)
                } catch let error as RecoveryError {
                    switch error {
                    case .Client:
                        return .failed("Messages couldn't open its key backup right now. It'll try again next time.")
                    case .SecretStorage, .Import, .BackupExistsOnServer:
                        return .doesntOpen
                    }
                } catch {
                    return .failed("Messages couldn't open its key backup right now. It'll try again next time.")
                }
            case .unknown:
                return .failed("Messages couldn't check its key backup. It'll try again next time.")
            }
        } catch {
            return .failed("Messages couldn't set up its key backup. It'll try again next time.")
        }
        return .backedUp
    }

    func startNewBackup(recoverySecret secret: String) async -> MessageKeys {
        let encryption = client.encryption()
        guard encryption.recoveryState() == .incomplete else {
            return await settleKeys(recoverySecret: secret)
        }
        // The gentle way first: when the secret opens the storage and only the backup inside it is
        // broken, this makes a new backup and keeps everything the storage held.
        if (try? await encryption.recoverAndFixBackup(recoveryKey: secret)) != nil, encryption.recoveryState() == .enabled {
            return .backedUp
        }
        // Otherwise the person chose to replace it: this removes the old backup and its storage from
        // the server, then sets up new ones under the same secret, so the recovery key still opens them.
        // Keys on this phone are untouched.
        // The library's own way of turning recovery off refuses a backup this phone never opened, which is
        // the very one being replaced, so the old one is removed from the server here (2026-12-23). It also
        // refuses to start a new one while an old one is there, so the old one has to go first.
        do {
            try await removeServerBackups()
        } catch {
            return .failed(Self.isOffline(error)
                ? "You're offline. Try again when you're connected."
                : "The old backup couldn't be removed. Try again in a moment.")
        }
        for attempt in 1...4 {
            do {
                _ = try await encryption.enableRecovery(waitForBackupsToUpload: false, passphrase: secret, progressListener: RecoveryProgress())
                return .backedUp
            } catch {
                if attempt < 4 { try? await Task.sleep(for: .seconds(attempt)) }
            }
        }
        // Try again picks up from here: there's nothing left to remove, only the new one to start.
        return .failed("The old backup is gone, but the new one hasn't started. Stay connected and try again.")
    }

    private static func isOffline(_ error: any Error) -> Bool {
        if let error = error as? URLError {
            return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed].contains(error.code)
        }
        return (translate(error) as? MessagesError) == .offline
    }

    /// Every backup of this account's message keys on the server, oldest included. Only after the person
    /// chose Start new backup. Keys on this phone aren't touched.
    private func removeServerBackups() async throws {
        struct Version: Decodable { let version: String }
        guard let current = Self.clientURL(path: "/room_keys/version") else { throw URLError(.badURL) }
        var last: String?
        while true {
            let (data, response) = try await URLSession.shared.data(for: Self.freshRead(current, client: client))
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 404 { return }
            guard status == 200 else { throw URLError(.badServerResponse) }
            let version = try JSONDecoder().decode(Version.self, from: data).version
            // Each pass must reach an older one, so a server that never lets go can't keep this going.
            guard version != last, !version.isEmpty, version.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
                  let old = Self.clientURL(path: "/room_keys/version/\(version)") else { throw URLError(.badServerResponse) }
            last = version
            var request = try Self.freshRead(old, client: client)
            request.httpMethod = "DELETE"
            let (_, answer) = try await URLSession.shared.data(for: request)
            guard let removed = (answer as? HTTPURLResponse)?.statusCode, removed == 200 || removed == 404 else {
                throw URLError(.badServerResponse)
            }
        }
    }

    // MARK: Starting and opening chats

    /// The library names one chat per person, which can be one they've left, so every chat with them is looked at.
    private func latestChat(with other: String) async -> String? {
        var latest: (id: String, use: (hasMessages: Bool, used: Date))?
        for room in client.rooms() where room.membership() == .joined {
            guard let info = try? await room.roomInfo(), info.isDirect,
                  !SharedRoomMarker.isSharedRoom(name: info.rawName, topic: info.topic),
                  await otherPerson(in: room, info: info) == other, await room.isEncrypted(),
                  DirectChatRule.isJustTheTwoOfYou(members: await Self.activeMembers(of: room), own: userID, other: other)
            else { continue }
            let newest = await room.latestEvent()
            let preview = await previewSummary(newest, room: room, ownUserID: userID)
            // A message that ran out has no preview, but the chat was still used.
            let use = (hasMessages: preview.text != nil || Self.isMessage(newest), used: preview.time ?? .distantPast)
            if latest.map({ DirectChatRule.prefers(use, over: $0.use) }) ?? true { latest = (info.id, use) }
        }
        return latest?.id
    }

    func startChat(with username: String) async throws -> String {
        let other = "@\(username):\(Self.serverName)"
        guard other != userID else { throw MessagesError.ownUsername }
        do {
            // Reused only while it's still just the two of you: anyone in a chat can invite a third
            // person, and everything sent after that would reach them.
            if let existing = await latestChat(with: other) { return existing }
            do {
                _ = try await client.getProfile(userId: other)
            } catch let error as ClientError {
                if case .MatrixApi(_, let code, _, _) = error, code == "M_NOT_FOUND" { throw MessagesError.noSuchPerson }
                throw error
            }
            let id = try await client.createRoom(request: CreateRoomParameters(
                name: nil, isEncrypted: true, isDirect: true, visibility: .private, preset: .trustedPrivateChat, invite: [other]
            ))
            for _ in 0..<50 {
                if try client.getRoom(roomId: id) != nil { return id }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw MessagesError.failed("The new chat didn't arrive from the server. Try again.")
        } catch {
            throw Self.translate(error)
        }
    }

    func groupPhoto(_ location: String) async throws -> Data {
        // Only this server's own media: federation is off, and a link elsewhere is never fetched.
        guard location.hasPrefix("mxc://\(Self.serverName)/") else { throw MessagesError.failed("That group photo isn't on Totality's server.") }
        do {
            return try await client.getMediaContent(mediaSource: try MediaSource.fromUrl(url: location))
        } catch {
            throw Self.translate(error)
        }
    }

    func startGroup(with usernames: [String], name: String?, photo: GroupPhoto?) async throws -> String {
        let people = usernames.map { "@\($0):\(Self.serverName)" }.filter { $0 != userID }
        do {
            for person in people {
                do {
                    _ = try await client.getProfile(userId: person)
                } catch let error as ClientError {
                    if case .MatrixApi(_, let code, _, _) = error, code == "M_NOT_FOUND" {
                        throw MessagesError.failed("There's no one called \(MessagesUsername.display(person)).")
                    }
                    throw error
                }
            }
            // The name and photo are outside Matrix's encryption, which the screen says where they're set.
            // A group can't take the shared-list marker as its name, or it would vanish from Messages.
            let name = SharedRoomMarker.all.contains { $0.name == name } ? nil : name
            let id = try await client.createRoom(request: CreateRoomParameters(
                name: name, isEncrypted: true, isDirect: false, visibility: .private, preset: .privateChat, invite: people
            ))
            for _ in 0..<50 {
                if let room = try client.getRoom(roomId: id) {
                    if let photo {
                        // The group exists either way. A photo that didn't go up can be added from the chat.
                        try? await room.uploadAvatar(mimeType: "image/jpeg", data: photo.data, mediaInfo: Self.imageInfo(photo))
                    }
                    return id
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw MessagesError.failed("The new group didn't arrive from the server. Try again.")
        } catch {
            throw Self.translate(error)
        }
    }

    func scanChannel(_ id: String, limit: Int, receive: @escaping @MainActor @Sendable ([TranscriptLine]) async throws -> Void) async throws {
        let room = try room(id)
        let info = try await room.roomInfo()
        guard room.membership() == .joined, await room.isEncrypted(),
              SharedRoomMarker.groupChannel.matches(name: info.rawName, topic: info.topic) else {
            throw SharedRoomError.notAllowed
        }
        let timeline = try await room.timelineWithConfiguration(configuration: TimelineConfiguration(
            focus: .live(hideThreadedEvents: false), filter: .all, internalIdPrefix: nil,
            dateDividerMode: .daily, trackReadReceipts: .disabled, reportUtds: false
        ))
        let retention = try await room.stateEvents(eventType: .roomRetention).first { $0.stateKey.isEmpty }
        let setting = retention.map { Disappearing(stateJSON: $0.contentJson) } ?? .off
        let since = retention?.timestamp.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        var seen = Set<String>()
        var locked: [String: Date] = [:]
        var joined: Date?
        let ownUserID = userID
        var indexed = 0

        func consume(_ items: [TimelineItem]) async throws {
            guard room.membership() == .joined else { throw SharedRoomError.notAllowed }
            var lines: [TranscriptLine] = []
            for item in items where indexed < limit {
                try Task.checkCancellation()
                if MatrixChat.isJoin(item, by: ownUserID), let event = item.asEvent() {
                    joined = max(joined ?? .distantPast, Self.date(event.timestamp))
                }
                guard let event = item.asEvent(), case .eventId(let eid) = event.eventOrTransactionId,
                      case .msgLike(let like) = event.content else { continue }
                if case .redacted = like.kind {
                    locked[eid] = nil
                    edits.remove(.init(id, eid), own: event.isOwn)
                    continue
                }
                if case .unableToDecrypt = like.kind {
                    if !MatrixChat.isLockedForGood(event, beforeJoining: false) { locked[eid] = event.isOwn ? .distantFuture : Self.date(event.timestamp) }
                    continue
                }
                locked[eid] = nil
                // Only original text is eligible. View-once media and its control events never enter search.
                guard case .message(let message) = like.kind, Self.isText(message.msgType),
                      seen.insert(eid).inserted else { continue }
                indexed += 1
                let time = Self.date(event.timestamp)
                var expiry: Date?
                if setting != .off, since.map({ $0 <= time }) ?? true {
                    // There is no safe time deadline for after-viewing messages.
                    guard let lifetime = setting.lifetime else { continue }
                    expiry = time.addingTimeInterval(lifetime)
                    guard let expiry, expiry > .now else { continue }
                }
                guard let body = MatrixChat.validatedEdit(event, room: id, edits: edits)?.text else { continue }
                lines.append(TranscriptLine(room: id, event: eid, text: body,
                                            sender: MatrixTaskRooms.handle(event.sender) ?? event.sender,
                                            date: time, thread: like.threadRoot, expires: expiry))
                if lines.count == 200 {
                    try await receive(lines)
                    lines.removeAll(keepingCapacity: true)
                }
            }
            if !lines.isEmpty { try await receive(lines) }
        }

        let (updates, sink) = AsyncStream<[TimelineDiff]>.makeStream()
        let handle = await timeline.addListener(listener: TimelineDiffListener { sink.yield($0) })
        defer { handle.cancel(); sink.finish() }
        var iterator = updates.makeAsyncIterator()
        var complete = false
        while indexed < limit {
            try Task.checkCancellation()
            guard let diffs = await iterator.next() else { throw CancellationError() }
            var added: [TimelineItem] = []
            var advanced = false
            for diff in diffs {
                switch diff {
                case .reset(let values), .append(let values):
                    added.append(contentsOf: values.reversed())
                    advanced = true
                case .pushFront(let value), .insert(_, let value):
                    added.append(value)
                    advanced = true
                case .set(_, let value), .pushBack(let value):
                    added.append(value)
                default: break
                }
            }
            try await consume(added)
            guard indexed < limit else { break }
            if advanced {
                complete = try await timeline.paginateBackwards(numEvents: 200)
                if complete {
                    // The last request can return no events, hence no callback. Subscribe after
                    // completion to get the final frontier, stopping at the first processed event.
                    let (frontier, ready) = AsyncStream<[TimelineDiff]>.makeStream()
                    let last = await timeline.addListener(listener: TimelineDiffListener { ready.yield($0) })
                    defer { last.cancel(); ready.finish() }
                    var final = frontier.makeAsyncIterator()
                    guard let batch = await final.next() else { throw CancellationError() }
                    for diff in batch {
                        switch diff {
                        case .reset(let values), .append(let values):
                            let prefix = values.prefix { item in
                                guard let event = item.asEvent(), case .eventId(let key) = event.eventOrTransactionId
                                else { return true }
                                return !seen.contains(key)
                            }
                            try await consume(Array(prefix.reversed()))
                        default: break
                        }
                    }
                    break
                }
            }
        }
        // What was sent before this person joined was never theirs to read, so it isn't missing.
        if locked.values.contains(where: { $0 >= joined ?? .distantPast }) { throw SharedRoomError.failed("Some messages are locked.") }
    }

    func place(of id: String) async -> RoomPlace {
        guard let room = try? client.getRoom(roomId: id) else { return .missing }
        let membership = room.membership()
        guard membership == .joined || membership == .invited, let info = try? await room.roomInfo() else { return .missing }
        let matches = { (marker: RoomMarker) in marker.matches(name: info.rawName, topic: info.topic) }
        if matches(SharedRoomMarker.group) { return membership == .invited ? .groupInvite : .group }
        // Asked into one of these and not in yet, the group is what to answer.
        if matches(SharedRoomMarker.groupChannel) { return membership == .invited ? .groupInvite : .groupChannel }
        if matches(SharedRoomMarker.groupDoc) { return membership == .invited ? .groupInvite : .group }
        if matches(SharedRoomMarker.tasks) { return .module(.tasks) }
        if matches(SharedRoomMarker.reader) { return .module(.reader) }
        if matches(SharedRoomMarker.social) { return .module(.social) }
        return membership == .invited ? .request : .chat
    }

    func openChat(_ chat: String) async throws -> any ChatChannel {
        do {
            let room = try room(chat)
            guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
            let info = try? await room.roomInfo()
            // A group's channel keeps its name encrypted inside the group, so the marker is all the room shows.
            let isGroupChannel = SharedRoomMarker.groupChannel.matches(name: info?.rawName, topic: info?.topic)
            let isGroup = !(info?.isDirect ?? true)
            var other: String?
            if !isGroup, let info { other = await otherPerson(in: room, info: info) }
            let title = isGroupChannel ? "Group channel" : (info.flatMap { Self.title($0, person: other) } ?? room.displayName() ?? "Chat")
            let members = isGroup ? [] : await Self.activeMembers(of: room)
            let extra = DirectChatRule.extraPeople(members: members, own: userID, other: other)
            let timeline: Timeline
            if isGroupChannel {
                // `reportUtds` needs a client-wide reporter Totality doesn't set up; asking for it fails the open.
                timeline = try await room.timelineWithConfiguration(configuration: TimelineConfiguration(
                    focus: .live(hideThreadedEvents: true), filter: .all, internalIdPrefix: nil,
                    dateDividerMode: .daily, trackReadReceipts: .allEvents, reportUtds: false
                ))
            } else {
                timeline = try await room.timeline()
            }
            let chat = MatrixChat(
                composerStore: composerStore, edits: edits, cleanup: { [weak self] in Task { await self?.retryRedactions() } },
                client: client, room: room, timeline: timeline, title: title, ownUserID: userID,
                isGroup: isGroup, otherPerson: other, extraPeople: extra, knowsPeople: isGroup || !members.isEmpty, photo: isGroup ? info?.avatarUrl : nil,
                channelAccess: Self.channelAccess(of: room, info: info), channelOwner: info?.creators?.first,
                channelMembers: info.map { Int($0.joinedMembersCount + $0.invitedMembersCount) } ?? 0,
                channelInvited: info.map { Int($0.invitedMembersCount) } ?? 0
            )
            chat.isManaged = isGroupChannel
            chat.isReadOnly = isGroupChannel && info?.powerLevels?.canOwnUserSendMessage(message: .roomMessage) == false
            return chat
        } catch {
            throw Self.translate(error)
        }
    }

    // MARK: Helpers

    static func imageInfo(_ photo: GroupPhoto) -> ImageInfo {
        ImageInfo(
            height: UInt64(photo.height), width: UInt64(photo.width), mimetype: "image/jpeg", size: UInt64(photo.data.count),
            thumbnailInfo: nil, thumbnailSource: nil, blurhash: nil, isAnimated: false
        )
    }

    /// Everyone joined or invited. On any failure it lists nobody, which never passes as "just the two of you".
    static func activeMembers(of room: Room) async -> [String] {
        guard let iterator = try? await room.members() else { return [] }
        var members: [String] = []
        while let chunk = iterator.nextChunk(chunkSize: 100) {
            members += chunk.filter { $0.membership == .join || $0.membership == .invite }.map(\.userId)
        }
        return members
    }

    /// The SDK's error as one a person can read. Only a real network failure says offline; anything else
    /// says it didn't go through, with a short code the owner can quote (see `MatrixFailure.code`).
    static func translate(_ error: any Error) -> any Error {
        switch error {
        case let error as MessagesError: return error
        // Stopped on purpose, by typing on or closing the page. Not a failure to tell anyone about.
        case is CancellationError: return error
        case let error as URLError where error.code == .cancelled: return CancellationError()
        case let error as ClientError: return failure(error).error
        case is URLError: return MessagesError.offline
        // The case's name only: the SDK's message can hold paths.
        case let error as ClientBuildError:
            return MatrixFailure.sdk("ClientBuildError." + String(String(describing: error).prefix { $0 != "(" })).error
        default: return MatrixFailure.sdk(String(describing: type(of: error))).error
        }
    }

    static func failure(_ error: ClientError) -> MatrixFailure {
        switch error {
        case .MatrixApi(_, let code, _, _): .server(code: code)
        case .Generic(let message, _): .fromSDK(message)
        case .ContentScanner: .sdk("content scanner")
        }
    }

    static func change(_ update: RoomListEntriesUpdate) -> ListChange<Room> {
        switch update {
        case .append(let values): .append(values)
        case .clear: .clear
        case .pushFront(let value): .pushFront(value)
        case .pushBack(let value): .pushBack(value)
        case .popFront: .popFront
        case .popBack: .popBack
        case .insert(let index, let value): .insert(Int(index), value)
        case .set(let index, let value): .set(Int(index), value)
        case .remove(let index): .remove(Int(index))
        case .truncate(let length): .truncate(Int(length))
        case .reset(let values): .reset(values)
        }
    }

    private static var deviceName: String {
        #if os(iOS)
        "Totality on iPhone"
        #else
        "Totality"
        #endif
    }
}

/// One open conversation, backed by the SDK's timeline.
final class MatrixChat: ChatChannel, ChatChunkTransport, @unchecked Sendable {
    let title: String
    private let client: Client
    private let room: Room
    private let timeline: Timeline
    private let ownUserID: String
    private let lock = NSLock()
    private var items: [TimelineItem] = []
    /// How many messages the last change left on the screen.
    private var shownCount = 0
    /// What each shown message is to the SDK, so actions on it reach the right event.
    private var editableEvents: Set<String> = []
    let composerStore: ComposerStore?
    private let edits: MatrixEditStore
    private let cleanup: @Sendable () -> Void
    private var sendIDs: [String: EventOrTransactionId] = [:]
    private var photoSources: [String: (full: MediaSource, thumbnail: MediaSource?)] = [:]
    private var copyablePhotoEvents: [String: String] = [:]
    private var redacting: Set<String> = []
    private var fileSources: [String: (source: MediaSource, multipart: Bool)] = [:]
    private var videoSources: [String: MediaSource] = [:]
    private var handles: [TaskHandle] = []
    private var closed = false
    private var isClosed: Bool { lock.withLock { closed } }

    @discardableResult
    private func register(_ newHandles: [TaskHandle]) -> Bool {
        let installed = lock.withLock {
            guard !closed else { return false }
            handles += newHandles
            return true
        }
        if !installed { newHandles.forEach { $0.cancel() } }
        return installed
    }

    let isGroup: Bool
    let otherPerson: String?
    var id: String { room.id() }

    let photo: String?
    let extraPeople: [String]
    let knowsPeople: Bool
    let channelAccess: ChannelAccess?
    let channelOwner: String?
    let channelMembers: Int
    let channelInvited: Int
    var isManaged = false
    var isReadOnly = false

    init(
        composerStore: ComposerStore?, edits: MatrixEditStore, cleanup: @escaping @Sendable () -> Void,
        client: Client, room: Room, timeline: Timeline, title: String, ownUserID: String, isGroup: Bool, otherPerson: String?,
        extraPeople: [String], knowsPeople: Bool = true, photo: String?, channelAccess: ChannelAccess? = nil, channelOwner: String? = nil, channelMembers: Int = 0,
        channelInvited: Int = 0
    ) {
        self.composerStore = composerStore
        self.edits = edits
        self.cleanup = cleanup
        self.channelInvited = channelInvited
        self.channelAccess = channelAccess
        self.channelOwner = channelOwner
        self.channelMembers = channelMembers
        self.photo = photo
        self.extraPeople = extraPeople
        self.knowsPeople = knowsPeople
        self.client = client
        self.room = room
        self.timeline = timeline
        self.title = title
        self.ownUserID = ownUserID
        self.isGroup = isGroup
        self.otherPerson = otherPerson
    }

    // MARK: Disappearing messages

    private static let retention = "m.room.retention"

    func observeDisappearing(_ onChange: @escaping @Sendable (DisappearingState) -> Void) async {
        let own = ownUserID
        // The event's server time is when the setting began. Only messages after it are affected,
        // and without one, none are.
        let state: @Sendable (RoomStateEvent) -> DisappearingState = { event in
            DisappearingState(
                setting: Disappearing(stateJSON: event.contentJson),
                since: event.timestamp.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                changedBy: event.sender == own ? nil : event.sender
            )
        }
        let current = try? await room.stateEvents(eventType: .roomRetention).first(where: { $0.stateKey.isEmpty })
        guard !isClosed, !Task.isCancelled else { return }
        if let current {
            onChange(state(current))
        }
        let handle = room.subscribeToStateEvents(eventType: .roomRetention, listener: StateListener { events in
            if let event = events.last(where: { $0.stateKey.isEmpty }) { onChange(state(event)) }
        })
        register([handle])
    }

    func rename(_ name: String?) async throws {
        guard isGroup else { return }
        do {
            try await room.setName(name: name ?? "")
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func setPhoto(_ photo: GroupPhoto?) async throws {
        guard isGroup else { return }
        do {
            if let photo {
                try await room.uploadAvatar(mimeType: "image/jpeg", data: photo.data, mediaInfo: MatrixMessagesService.imageInfo(photo))
            } else {
                try await room.removeAvatar()
            }
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    // MARK: Info screen

    func members() async throws -> [ChatMember] {
        do {
            let iterator = try await room.members()
            var found: [ChatMember] = []
            while let chunk = iterator.nextChunk(chunkSize: 100) {
                for member in chunk where member.membership == .join || member.membership == .invite {
                    let level: Int
                    switch member.powerLevel {
                    case .infinite: level = ChannelPower.owner
                    case .value(let value): level = Int(clamping: value)
                    }
                    found.append(ChatMember(id: member.userId, level: level, invited: member.membership == .invite))
                }
            }
            return found
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func setAdmin(_ person: String, to isAdmin: Bool) async throws {
        do {
            try await room.updatePowerLevelsForUsers(updates: [
                UserPowerLevelUpdate(userId: person, powerLevel: Int64(isAdmin ? ChannelPower.admin : ChannelPower.follower))
            ])
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func cancelInvite(_ person: String) async throws {
        do {
            try await room.kickUser(userId: person, reason: nil)
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func report(_ reason: String) async throws {
        do {
            try await room.reportRoom(reason: reason)
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func setDisappearing(_ setting: Disappearing) async throws {
        do {
            _ = try await room.sendStateEventRaw(eventType: Self.retention, stateKey: "", content: setting.stateJSON)
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func observe(messages: @escaping @Sendable ([ChatMessage]) -> Void, typing: @escaping @Sendable ([String]) -> Void) async {
        let own = ownUserID
        let listener = EditListener(room: id, own: own, store: edits, posted: {}) { [weak self] in
            guard let self else { return }
            messages(self.apply([]))
        }
        guard register(listener.subscribe(room)) else { return }
        let timelineHandle = await timeline.addListener(listener: TimelineDiffListener { [weak self] diffs in
            guard let self else { return }
            messages(self.apply(diffs))
            if !self.edits.pending.isEmpty { self.cleanup() }
        })
        guard register([timelineHandle]) else { return }
        let typingHandle = room.subscribeToTypingNotifications(listener: TypingListener { ids in
            typing(ids.filter { $0 != own })
        })
        register([typingHandle])
    }

    private func apply(_ diffs: [TimelineDiff]) -> [ChatMessage] {
        lock.withLock {
            // A batch can replace the same row several times before we render it.
            for diff in diffs {
                let changed: [TimelineItem]
                switch diff {
                case .append(let values), .reset(let values): changed = values
                case .pushFront(let value), .pushBack(let value), .insert(_, let value), .set(_, let value):
                    changed = [value]
                default: changed = []
                }
                for item in changed {
                    guard let event = item.asEvent() else { continue }
                    observeUpload(event)
                    guard case .eventId(let id) = event.eventOrTransactionId,
                          case .msgLike(let like) = event.content else { continue }
                    switch like.kind {
                    case .redacted:
                        edits.remove(.init(self.id, id), own: event.sender == ownUserID)
                    case .message(let message) where message.isEdited:
                        _ = Self.validatedEdit(event, room: self.id, edits: edits)
                    default: break
                    }
                }
                Self.change(diff).apply(to: &items)
            }

            var openedByTarget: [String: [String: Date]] = [:]
            var replayedByTarget: [String: [String: Date]] = [:]
            var savedByTarget: [String: String] = [:]
            var mediaByTarget: [String: ViewOnce.MediaKind] = [:]
            var unsavedTargets: Set<String> = []

            for item in items {
                guard let event = item.asEvent(),
                      case .msgLike(let like) = event.content,
                      case .message(let content) = like.kind,
                      !content.isEdited, let note = content.msgType.quietNote,
                      note.type == OnceEvent.messageType,
                      let once = try? JSONDecoder().decode(OnceEvent.self, from: Data(note.payload.utf8))
                else { continue }
                if let media = once.media {
                    mediaByTarget[once.targetID] = media
                } else if mediaByTarget[once.targetID] == nil {
                    mediaByTarget[once.targetID] = .photo
                }
                let when = MatrixMessagesService.date(event.timestamp)
                switch once.kind {
                case .opened:
                    var byUser = openedByTarget[once.targetID, default: [:]]
                    if byUser[event.sender] == nil { byUser[event.sender] = when }
                    openedByTarget[once.targetID] = byUser
                case .replayed:
                    var openMap = openedByTarget[once.targetID, default: [:]]
                    if openMap[event.sender] == nil { openMap[event.sender] = when }
                    openedByTarget[once.targetID] = openMap
                    var replayMap = replayedByTarget[once.targetID, default: [:]]
                    if replayMap[event.sender] == nil { replayMap[event.sender] = when }
                    replayedByTarget[once.targetID] = replayMap
                case .saved:
                    savedByTarget[once.targetID] = event.sender
                case .unsaved:
                    savedByTarget.removeValue(forKey: once.targetID)
                    unsavedTargets.insert(once.targetID)
                case .screenshot:
                    break
                }
            }

            var result: [ChatMessage] = []
            editableEvents.removeAll(keepingCapacity: true)
            copyablePhotoEvents.removeAll(keepingCapacity: true)
            var readUpTo: Int?
            var readAt: UInt64?
            func noteRead(_ event: EventTimelineItem) {
                let theirs = event.readReceipts.filter { $0.key != ownUserID }.values
                guard !theirs.isEmpty else { return }
                readUpTo = result.count - 1
                readAt = theirs.compactMap(\.timestamp).max()
            }
            let joined = items.lastIndex { Self.isJoin($0, by: ownUserID) }
            for (index, item) in items.enumerated() {
                guard let event = item.asEvent() else { continue }
                if Self.isLockedForGood(event, beforeJoining: joined.map { index < $0 } ?? false) {
                    if !result.contains(where: { $0.kind == .onceNotice(.beforeYouJoined) }) {
                        result.append(ChatMessage(
                            id: "before-joining", sender: event.sender, body: LockedMessage.beforeYouJoined, isOwn: false,
                            time: MatrixMessagesService.date(event.timestamp), kind: .onceNotice(.beforeYouJoined), canReply: false
                        ))
                    }
                    continue
                }
                let itemUniqueID = item.uniqueId().id
                let serverEventID: String? = if case .eventId(let eid) = event.eventOrTransactionId { eid } else { nil }
                let lookupKeys = serverEventID.map { [$0, itemUniqueID] } ?? [itemUniqueID]
                let extraOpened = lookupKeys.reduce(into: [String: Date]()) { acc, key in
                    if let map = openedByTarget[key] {
                        for (u, d) in map where acc[u] == nil { acc[u] = d }
                    }
                }
                let extraReplayed = lookupKeys.reduce(into: [String: Date]()) { acc, key in
                    if let map = replayedByTarget[key] {
                        for (u, d) in map where acc[u] == nil { acc[u] = d }
                    }
                }
                let savedBy = lookupKeys.lazy.compactMap { savedByTarget[$0] }.first
                let onceMedia = lookupKeys.lazy.compactMap { mediaByTarget[$0] }.first
                let onceRemovedFromChat = savedBy == nil && lookupKeys.contains { unsavedTargets.contains($0) }
                guard let message = message(
                    item,
                    event,
                    openedEvents: extraOpened,
                    replayedEvents: extraReplayed,
                    savedBy: savedBy,
                    onceMedia: onceMedia,
                    onceRemovedFromChat: onceRemovedFromChat
                ) else {
                    // Someone who read as far as a hidden note has read everything above it.
                    if !result.isEmpty { noteRead(event) }
                    continue
                }
                result.append(message)
                if message.canEdit, event.sender == ownUserID, let serverEventID {
                    editableEvents.insert(serverEventID)
                }
                if message.sentWithoutPhotoRestriction && !message.viewOnce && !message.onceGone
                    && !message.onceRemovedFromChat && message.savedBy == nil {
                    copyablePhotoEvents[message.id] = serverEventID
                }
                sendIDs[message.id] = event.eventOrTransactionId
                if !message.isOnceNotice { noteRead(event) }
            }
            shownCount = result.count
            return ChatMessage.markingSeen(result, readUpTo: readUpTo,
                                           at: readAt.map { Date(timeIntervalSince1970: Double($0) / 1000) })
        }
    }

    static func isJoin(_ item: TimelineItem, by user: String) -> Bool {
        guard case .roomMembership(let who, _, let change, _)? = item.asEvent()?.content, who == user else { return false }
        return change == .joined || change == .invitationAccepted || change == .knockAccepted
    }

    /// Someone else's message from before this person was in the room. Its key was never meant for them, so
    /// "waiting for the key" would be untrue. The server doesn't always say so itself, so where they joined counts too.
    static func isLockedForGood(_ event: EventTimelineItem, beforeJoining: Bool) -> Bool {
        guard !event.isOwn, case .msgLike(let like) = event.content, case .unableToDecrypt(let encrypted) = like.kind else { return false }
        if case .megolmV1AesSha2(_, let cause) = encrypted, cause == .sentBeforeWeJoined { return true }
        return beforeJoining
    }

    private func message(
        _ item: TimelineItem,
        _ event: EventTimelineItem,
        openedEvents: [String: Date] = [:],
        replayedEvents: [String: Date] = [:],
        savedBy: String? = nil,
        onceMedia: ViewOnce.MediaKind? = nil,
        onceRemovedFromChat: Bool = false
    ) -> ChatMessage? {
        guard case .msgLike(let like) = event.content else { return nil }
        let id = item.uniqueId().id
        var edited = false
        var plainText = false
        var decrypted = true
        var kind = ChatMessage.Kind.text
        var preview: ChatPreview?
        var viewOnce = false
        var sentWithoutPhotoRestriction = false
        var onceGone = false
        var onceSeconds = ViewOnce.defaultDurationSeconds
        var caption: String? = nil
        let body: String
        switch like.kind {
        case .unableToDecrypt:
            decrypted = false
            body = LockedMessage.placeholder(isOwn: event.isOwn)
        case .redacted:
            photoSources.removeValue(forKey: id)
            fileSources.removeValue(forKey: id)
            videoSources.removeValue(forKey: id)
            if case .eventId(let eventID) = event.eventOrTransactionId, edits.wasEdit(.init(self.id, eventID)) { return nil }
            if let onceMedia {
                viewOnce = true
                onceGone = true
                kind = onceMedia == .video ? .video(seconds: nil) : .photo(width: nil, height: nil)
                body = onceMedia == .video ? "Video" : "Photo"
            } else {
                kind = .deleted
                body = "Message deleted"
            }
        case .message(let content):
            if case .other(let type, _) = content.msgType, ChannelPins.isControl(type) { return nil }
            if content.isEdited || (event.isRemote && MatrixMessagesService.isText(content.msgType)) {
                guard let validated = Self.validatedEdit(event, room: self.id, edits: edits) else { return nil }
                body = PrivatePost.words(validated.text)
                edited = validated.edited
                plainText = true
            } else if case .text = content.msgType {
                plainText = true
                body = PrivatePost.words(content.body)
            } else if case .audio(let audio) = content.msgType, audio.voice != nil {
                fileSources[id] = (audio.source, false)
                let duration = audio.audio?.duration ?? audio.info?.duration ?? 0
                let bars = audio.audio?.waveform.map { Double($0) / 1024 } ?? []
                body = VoiceAttachmentMeta.makeFilename(duration: duration, waveform: bars, id: UUID(uuidString: String(audio.filename.prefix(36))) ?? UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)))
            } else if case .file(let file) = content.msgType {
                fileSources[id] = (file.source, file.filename.hasSuffix(ChatFileManifest.suffix))
                body = file.caption ?? file.filename
            } else if case .image(let image) = content.msgType {
                kind = .photo(width: image.info?.width.map { Int(clamping: $0) }, height: image.info?.height.map { Int(clamping: $0) })
                body = "Photo"
                if let parsed = ViewOnce.parse(filename: image.filename) {
                    viewOnce = true
                    onceSeconds = parsed.seconds
                    caption = image.caption
                    photoSources[id] = (image.source, nil)
                } else {
                    preview = ChatPreview(field: image.info?.blurhash, width: image.info?.width, height: image.info?.height)
                    sentWithoutPhotoRestriction = image.filename == OutgoingPhoto.copyableFilename
                        || (UUID(uuidString: String(image.filename.prefix(36))) != nil
                            && image.filename.dropFirst(36) == "-" + OutgoingPhoto.copyableFilename)
                    photoSources[id] = (image.source, image.info?.thumbnailSource)
                }
            } else if case .video(let video) = content.msgType {
                kind = .video(seconds: video.info?.duration)
                body = "Video"
                if let parsed = ViewOnce.parse(filename: video.filename) {
                    viewOnce = true
                    onceSeconds = parsed.seconds
                    caption = video.caption
                    videoSources[id] = video.source
                    photoSources[id] = nil
                } else {
                    preview = ChatPreview(field: video.info?.blurhash, width: video.info?.width, height: video.info?.height)
                    videoSources[id] = video.source
                    photoSources[id] = video.info?.thumbnailSource.map { ($0, nil) }
                }
            } else if let note = content.msgType.quietNote {
                guard note.type == OnceEvent.messageType,
                      let once = try? JSONDecoder().decode(OnceEvent.self, from: Data(note.payload.utf8)) else {
                    return nil
                }
                switch once.kind {
                case .screenshot:
                    kind = .onceNotice(.screenshot)
                    body = "Screenshot"
                case .saved:
                    kind = .onceNotice(.saved(media: once.media ?? .photo, targetSender: once.mediaSender ?? ""))
                    body = "Saved"
                case .opened, .replayed, .unsaved:
                    return nil
                }
            } else {
                guard let text = MatrixMessagesService.preview(event.content) else { return nil }
                body = text
            }
        default:
            guard let text = MatrixMessagesService.preview(event.content) else { return nil }
            body = text
        }
        let encryptionFailed: Bool
        if case .sendingFailed(let error, _) = event.localSendState {
            encryptionFailed = Self.encryptionFailure(error)
        } else { encryptionFailed = false }
        let state: ChatMessage.State = switch event.localSendState {
        case nil, .sent: .sent
        case .notSentYet: .sending
        case .sendingFailed(_, let recoverable): .failed(canRetry: recoverable || encryptionFailed)
        }
        var openedBy = openedEvents
        if let legacy = event.reactions.first(where: { $0.key == ViewOnce.openedKey }) {
            for senderData in legacy.senders where openedBy[senderData.senderId] == nil {
                openedBy[senderData.senderId] = MatrixMessagesService.date(senderData.timestamp)
            }
        }
        let opened = viewOnce && (event.isOwn ? openedBy.keys.contains { $0 != ownUserID } : openedBy[ownUserID] != nil)
        let reactions = kind == .deleted || isNotice(kind) ? [] : event.reactions.filter { $0.key != ViewOnce.openedKey }.map {
            ChatReaction(key: $0.key, count: $0.senders.count, mine: $0.senders.contains { $0.senderId == ownUserID })
        }
        let matrixEventID: String? = if case .eventId(let value) = event.eventOrTransactionId { value } else { nil }
        var result = ChatMessage(
            id: id, sender: event.sender, body: body, isOwn: event.isOwn,
            time: MatrixMessagesService.date(event.timestamp), state: state, decrypted: decrypted,
            kind: kind, reactions: reactions, replyTo: like.inReplyTo.flatMap(Self.reply),
            canReply: event.canBeRepliedTo && !isNotice(kind),
            viewOnce: viewOnce, opened: opened,
            onceSeconds: onceSeconds, caption: caption,
            openedBy: openedBy, replayedBy: replayedEvents, savedBy: savedBy,
            onceGone: onceGone, onceRemovedFromChat: onceRemovedFromChat, matrixEventID: matrixEventID,
            eventID: {
                if case .eventId(let eventID) = event.eventOrTransactionId { return eventID }
                return nil
            }(),
            sentWithoutPhotoRestriction: sentWithoutPhotoRestriction, isEdited: edited, isPlainText: plainText
        )
        result.preview = preview
        result.encryptionFailed = encryptionFailed
        if state == .sent, let filename = Self.ownUploadFilename(event) {
            result.uploadID = UUID(uuidString: String(filename.prefix(36)))
        }
        if fileSources[id] != nil { result.attachmentName = body }
        result.threadRoot = like.threadRoot
        if let summary = like.threadSummary {
            var latest: Date?
            if case .ready(_, _, _, let timestamp, _) = summary.latestEvent() {
                latest = MatrixMessagesService.date(timestamp)
            }
            result.threadActivity = ThreadActivity(count: Int(clamping: summary.numReplies()), latest: latest)
        }
        return result
    }

    fileprivate static func validatedEdit(_ event: EventTimelineItem, room: String, edits: MatrixEditStore) -> (text: String, edited: Bool)? {
        guard case .eventId(let eventID) = event.eventOrTransactionId else { return nil }
        let raw = event.lazyProvider.debugInfo()
        guard let original = raw.originalJson else { return nil }
        // Edits enter the store only from the live listener, which checks they arrived encrypted.
        // The SDK's latest-edit JSON carries no such proof, so it is never trusted here.
        return edits.resolve(.init(room, eventID), original: original, sender: event.sender)
    }

    private func isNotice(_ kind: ChatMessage.Kind) -> Bool {
        if case .onceNotice = kind { true } else { false }
    }

    private static func reply(_ details: InReplyToDetails) -> ReplyPreview? {
        ReplyPreview(sender: "", text: "Original message unavailable", eventID: details.eventId())
    }

    /// The server's event ID for a shown message, needed to reply to it.
    private func eventID(_ message: String) -> String? {
        // A message written offline keeps the event it answers, not this timeline's name for it.
        if message.hasPrefix("$") { return message }
        guard case .eventId(let id)? = lock.withLock({ sendIDs[message] }) else { return nil }
        return id
    }

    private func itemID(_ message: String) throws -> EventOrTransactionId {
        guard let id = lock.withLock({ sendIDs[message] }) else { throw MessagesError.failed("That message isn't here any more.") }
        return id
    }

    // The focused timeline adds m.thread and the fallback m.in_reply_to to
    // normal sends before encryption. Keep its IDs and listeners separate.
    func openThread(root: String) async throws -> any ChatChannel {
        guard isManaged, root.hasPrefix("$"), room.membership() == .joined,
              await room.isEncrypted() else { throw MessagesError.failed("Couldn’t open thread.") }
        let focused = try await room.timelineWithConfiguration(configuration: TimelineConfiguration(
            focus: .thread(rootEventId: root), filter: .all, internalIdPrefix: root,
            dateDividerMode: .daily, trackReadReceipts: .allEvents, reportUtds: false
        ))
        let chat = MatrixChat(
            composerStore: composerStore, edits: edits, cleanup: cleanup, client: client, room: room, timeline: focused,
            title: "Thread", ownUserID: ownUserID, isGroup: true, otherPerson: nil,
            extraPeople: [], photo: nil, channelAccess: channelAccess, channelOwner: channelOwner,
            channelMembers: channelMembers, channelInvited: channelInvited
        )
        chat.isManaged = true
        chat.isReadOnly = isReadOnly
        return chat
    }

    func loadThreads() async throws -> ChannelThreadPage {
        try await threadPage(room.threadListService(), offset: 0)
    }

    private func threadPage(_ service: ThreadListService, offset: Int) async throws -> ChannelThreadPage {
        guard isManaged, room.membership() == .joined, await room.isEncrypted() else {
            throw MessagesError.failed("Couldn’t load threads.")
        }
        let limit = 50
        var items = service.items()
        for _ in 0..<3 {
            guard items.count < offset + limit, case .idle(false) = service.paginationState() else { break }
            try Task.checkCancellation()
            try await service.paginate()
            items = service.items()
        }
        let batch = items.dropFirst(offset).prefix(limit)
        var roots = [ChatMessage]()
        for entry in batch where entry.numReplies > 0 {
            try Task.checkCancellation()
            let root = entry.rootEvent
            guard let content = root.content, case .msgLike(let like) = content,
                  case .message(let message) = like.kind, like.threadRoot == nil else { continue }
            switch message.msgType {
            case .image(let image) where ViewOnce.parse(filename: image.filename) != nil: continue
            case .video(let video) where ViewOnce.parse(filename: video.filename) != nil: continue
            default: break
            }
            let body: String
            if message.isEdited {
                // Never trust the bundled replacement. Reuse the channel timeline
                // or read the original event directly when it is outside that window.
                if let event = try? await timeline.getEventTimelineItemByEventId(eventId: root.eventId),
                   let validated = Self.validatedEdit(event, room: id, edits: edits) {
                    body = PrivatePost.words(validated.text)
                } else {
                    try Task.checkCancellation()
                    guard let original = try? await room.loadOrFetchEvent(eventId: root.eventId),
                          original.eventId() == root.eventId, original.senderId() == root.sender,
                          case .messageLike(.roomMessage(.text(let text), _))? = try? original.content(),
                          !edits.isRemoved(.init(id, root.eventId)) else { continue }
                    body = PrivatePost.words(text.body)
                }
            } else {
                guard let preview = MatrixMessagesService.preview(content, isOwn: root.isOwn) else { continue }
                body = preview
            }
            var row = ChatMessage(id: root.eventId, sender: root.sender, body: body, isOwn: root.isOwn,
                                  time: MatrixMessagesService.date(root.timestamp), matrixEventID: root.eventId)
            row.threadActivity = ThreadActivity(count: Int(entry.numReplies),
                                               latest: entry.latestEvent.map { MatrixMessagesService.date($0.timestamp) })
            roots.append(row)
        }
        try Task.checkCancellation()
        let next = offset + batch.count
        if next >= items.count, case .idle(true) = service.paginationState() {
            return ChannelThreadPage(roots: roots)
        }
        return ChannelThreadPage(roots: roots) { [self] in
            try await threadPage(service, offset: next)
        }
    }

    func searchEarlier() async throws -> Bool {
        guard !isClosed, room.membership() == .joined else { throw SharedRoomError.notAllowed }
        return try await timeline.paginateBackwards(numEvents: 200)
    }

    func loadEarlier() async {
        // One request can bring back a single message, after time offline. Keep going until there's a screenful.
        let before = lock.withLock { shownCount }
        for _ in 0..<40 {
            guard !isClosed, !Task.isCancelled else { return }
            guard let reachedStart = try? await timeline.paginateBackwards(numEvents: 40), !reachedStart else { return }
            try? await Task.sleep(for: .milliseconds(50))
            if lock.withLock({ shownCount }) >= before + 25 { return }
        }
    }

    func appointmentMessage(eventID: String) async -> AppointmentMessageLookup {
        guard room.membership() == .joined, eventID.hasPrefix("$") else { return .unavailable }
        do {
            let focused = try await room.timelineWithConfiguration(configuration: TimelineConfiguration(
                focus: .event(eventId: eventID, numContextEvents: 0, threadMode: .automatic(hideThreadedEvents: false)),
                filter: .all, internalIdPrefix: nil, dateDividerMode: .daily, trackReadReceipts: .disabled, reportUtds: false
            ))
            let event = try await focused.getEventTimelineItemByEventId(eventId: eventID)
            guard !Task.isCancelled, room.membership() == .joined,
                  case .msgLike(let like) = event.content else { return .unavailable }
            if case .redacted = like.kind { return .deleted }
            guard case .message(let content) = like.kind, !event.isOwn else { return .unavailable }
            // Use the same text conversion as the live timeline without exposing media or their actions.
            guard case .text = content.msgType else { return .unavailable }
            let validated = Self.validatedEdit(event, room: id, edits: edits)
            guard let validated else { return .unavailable }
            return .available(ChatMessage(
                id: eventID, sender: event.sender, body: validated.text, isOwn: false,
                time: MatrixMessagesService.date(event.timestamp), matrixEventID: eventID
            ))
        } catch {
            return .unavailable
        }
    }

    private func textContent(_ text: String) throws -> RoomMessageEventContentWithoutRelation {
        // Who's @mentioned goes inside the encrypted event, so only their phones learn it.
        let mentioned = MentionText.handles(in: text).sorted().map { "@\($0):\(MatrixMessagesService.serverName)" }
        let plain = try messageEventContentNew(msgtype: .text(content: TextMessageContent(body: text, formatted: nil)))
        return mentioned.isEmpty ? plain : plain.withMentions(mentions: MatrixRustSDK.Mentions(userIds: mentioned, room: false))
    }

    func edit(eventID: String, text: String) async throws {
        guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
        guard room.membership() == .joined, channelAccess?.canPost != false,
              lock.withLock({ editableEvents.contains(eventID) }) else {
            throw MessagesError.failed("That message can’t be edited.")
        }
        do {
            // Room.edit sends the encrypted m.replace directly, so a failed request
            // reaches the composer instead of being treated as a successful enqueue.
            try await room.edit(eventId: eventID, newContent: textContent(text))
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func send(_ text: String, replyingTo: String?) async throws {
        guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
        do {
            if !room.isSendQueueEnabled() { room.enableSendQueue(enable: true) }
            let content = try textContent(text)
            if let replyingTo {
                guard let event = eventID(replyingTo) else {
                    throw MessagesError.failed("The message you’re replying to hasn’t sent yet.")
                }
                _ = try await timeline.sendReply(msg: content, eventId: event)
            } else {
                _ = try await timeline.send(msg: content)
            }
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func sendSharedText(_ text: String) async throws {
        guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
        guard room.membership() == .joined else { throw MessagesError.failed("You can no longer send to this chat.") }
        let content = try messageEventContentNew(msgtype: .text(content: TextMessageContent(body: text, formatted: nil)))
        if !room.isSendQueueEnabled() { room.enableSendQueue(enable: true) }
        do {
            _ = try await timeline.send(msg: content)
        } catch let error as ClientError {
            if case .server = MatrixMessagesService.failure(error) { throw MatrixMessagesService.translate(error) }
            throw MessagesError.deliveryUnknown
        } catch {
            throw MessagesError.deliveryUnknown
        }
    }

    private static func encryptionFailure(_ error: QueueWedgeError) -> Bool {
        switch error {
        case .insecureDevices, .identityViolations, .crossVerificationRequired: return true
        case .genericApiError(let reason): return MatrixFailure.isEncryptionFailure(reason)
        default: return false
        }
    }

    // Joining the SDK task alone only confirms queue admission. Follow the local echo
    // through upload and server acknowledgement, even if the room has other senders.
    private struct UploadWatch {
        let events: AsyncThrowingStream<EventSendState, Error>.Continuation
        var transaction: EventOrTransactionId?
    }
    private var uploads: [String: UploadWatch] = [:]

    private static func ownUploadFilename(_ event: EventTimelineItem) -> String? {
        guard event.isOwn, case .msgLike(let like) = event.content,
              case .message(let message) = like.kind else { return nil }
        let filename: String
        switch message.msgType {
        case .image(let image): filename = image.filename
        case .video(let video): filename = video.filename
        case .audio(let audio): filename = audio.filename
        case .file(let file): filename = file.filename
        default: return nil
        }
        return filename
    }

    // Called under the timeline lock.
    private func observeUpload(_ event: EventTimelineItem) {
        guard !uploads.isEmpty, let filename = Self.ownUploadFilename(event),
              let watch = uploads[filename] else { return }
        if let state = event.localSendState {
            uploads[filename]?.transaction = event.eventOrTransactionId
            watch.events.yield(state)
        } else if event.isRemote {
            watch.events.finish()
        }
    }

    func uploadSealedChunk(_ bytes: Data) async throws -> String {
        guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
        guard room.membership() == .joined, channelAccess?.canPost != false, !isReadOnly else {
            throw MessagesError.failed("You can no longer send to this chat.")
        }
        do {
            return try await client.uploadMedia(mimeType: "application/octet-stream", data: bytes, progressWatcher: nil)
        } catch { throw MatrixMessagesService.translate(error) }
    }

    func upload(_ attachment: ComposerUpload, uploadID: UUID, replyingTo: String?,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
        guard room.membership() == .joined, channelAccess?.canPost != false, !isReadOnly else {
            throw MessagesError.failed("You can no longer send to this chat.")
        }
        let token = uploadID.uuidString
        let filename: String
        let bytes: Data
        let caption: String?
        let kind: AttachmentKind
        switch attachment {
        case .manifest(let data, let name):
            filename = token + ChatFileManifest.suffix
            bytes = data
            caption = name
            kind = .file(fileInfo: FileInfo(mimetype: "application/octet-stream", size: UInt64(data.count),
                                           thumbnailInfo: nil, thumbnailSource: nil))
        case .file(let data, let name, let mime):
            // Only an opaque identifier goes to the upload endpoint. The original
            // name travels as the caption inside the encrypted room event.
            if mime == "audio/mp4", let meta = VoiceAttachmentMeta.parse(name), meta.duration > 0 {
                filename = token + ".m4a"
                bytes = data
                caption = nil
                let info = AudioInfo(duration: meta.duration, size: UInt64(data.count), mimetype: mime)
                kind = .voice(audioInfo: info, waveform: meta.waveform.map { Float($0) })
                break
            }
            filename = token + ".bin"
            bytes = data
            caption = name
            kind = .file(fileInfo: FileInfo(mimetype: mime, size: UInt64(data.count),
                                           thumbnailInfo: nil, thumbnailSource: nil))
        case .photo(let photo):
            let retention = try? await room.stateEvents(eventType: .roomRetention)
            let off = retention.map { events in
                events.first(where: { $0.stateKey.isEmpty }).map { Disappearing(stateJSON: $0.contentJson) == .off } ?? true
            } == true
            filename = token + "-" + (!photo.disappearingAtSend && off
                ? OutgoingPhoto.copyableFilename : OutgoingPhoto.restrictedFilename)
            bytes = photo.data
            caption = photo.caption
            kind = .image(imageInfo: ImageInfo(
                height: UInt64(photo.height), width: UInt64(photo.width), mimetype: "image/jpeg",
                size: UInt64(bytes.count), thumbnailInfo: ThumbnailInfo(height: UInt64(photo.thumbnailHeight),
                    width: UInt64(photo.thumbnailWidth), mimetype: "image/jpeg", size: UInt64(photo.thumbnail.count)),
                thumbnailSource: nil, blurhash: await ChatPreview.field(thumbnail: photo.thumbnail, viewOnce: photo.viewOnce), isAnimated: false),
                          thumbnailSource: .data(bytes: photo.thumbnail, filename: "thumbnail.jpg"))
        case .video(let video):
            filename = token + ".mp4"
            bytes = try Data(contentsOf: video.file)
            caption = video.caption
            let info = VideoInfo(duration: video.seconds, height: UInt64(video.height), width: UInt64(video.width),
                                 mimetype: "video/mp4", size: UInt64(bytes.count),
                                 thumbnailInfo: ThumbnailInfo(height: UInt64(video.thumbnailHeight),
                                    width: UInt64(video.thumbnailWidth), mimetype: "image/jpeg",
                                    size: UInt64(video.thumbnail.count)), thumbnailSource: nil, blurhash: await ChatPreview.field(thumbnail: video.thumbnail, viewOnce: video.viewOnce))
            kind = .video(videoInfo: info, thumbnailSource: .data(bytes: video.thumbnail, filename: "thumbnail.jpg"))
        }
        try Task.checkCancellation()
        let params = UploadParameters(source: .data(bytes: bytes, filename: filename), caption: caption,
                                      formattedCaption: nil, mentions: nil, inReplyTo: replyingTo.flatMap(eventID))
        let (stream, events) = AsyncThrowingStream<EventSendState, Error>.makeStream()
        lock.withLock { uploads[filename] = UploadWatch(events: events) }
        defer { lock.withLock { uploads[filename] = nil } }
        client.enableSendQueueUploadProgress(enable: true)
        if !room.isSendQueueEnabled() { room.enableSendQueue(enable: true) }
        var admitted = false
        do {
            let handle = try timeline.sendAttachment(params: params, attachment: kind)
            admitted = true
            try await withTaskCancellationHandler {
                // The SDK task and timeline callbacks can overlap. Consume progress
                // immediately, and propagate preparation errors even without an echo.
                let joining = Task {
                    do { try await handle.join() }
                    catch { events.finish(throwing: error) }
                }
                defer { joining.cancel() }
                for try await state in stream {
                    switch state {
                    case .sent: return
                    case .sendingFailed(_, let recoverable) where recoverable:
                        // The signal dropped. The queue keeps it and sends it again under the same ID when it's
                        // back, so it can't arrive twice, even when only the server's answer was lost.
                        progress(0)
                    case .sendingFailed(let error, _):
                        if Self.encryptionFailure(error) { throw MessagesError.missingKeys }
                        throw MessagesError.failed("Attachment not sent.")
                    case .notSentYet(let update):
                        if let p = update?.progress, p.total > 0 {
                            progress(min(1, Double(p.current) / Double(p.total)))
                        }
                    }
                }
                // Only the remote echo finishes normally. Cancellation also ends iteration.
                try Task.checkCancellation()
            } onCancel: { handle.cancel() }
        } catch {
            if let id = lock.withLock({ uploads[filename]?.transaction }) {
                // Remove the queued copy before offering another upload.
                let timeline = self.timeline
                let removed = await Task.detached { try? await timeline.abortSend(itemId: id, target: .event) }.value
                guard removed == true else { throw MessagesError.deliveryUnknown }
            } else if admitted {
                // Cancelling the SDK task doesn't prove the queue dropped its copy before echo.
                throw MessagesError.deliveryUnknown
            }
            throw MatrixMessagesService.translate(error)
        }
    }

    func sendPhoto(_ photo: OutgoingPhoto, replyingTo: String?) async throws {
        // The room is end-to-end encrypted (openChat checks), so the SDK encrypts the file and its
        // thumbnail on this device and uploads only ciphertext. The keys go inside the encrypted event.
        guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
        do {
            if !room.isSendQueueEnabled() { room.enableSendQueue(enable: true) }
            // A view-once photo goes without a small version, so there's no second copy to look at again.
            let info = ImageInfo(
                height: UInt64(photo.height), width: UInt64(photo.width), mimetype: "image/jpeg",
                size: UInt64(photo.data.count),
                thumbnailInfo: photo.viewOnce ? nil : ThumbnailInfo(
                    height: UInt64(photo.thumbnailHeight), width: UInt64(photo.thumbnailWidth),
                    mimetype: "image/jpeg", size: UInt64(photo.thumbnail.count)
                ),
                thumbnailSource: nil, blurhash: await ChatPreview.field(thumbnail: photo.thumbnail, viewOnce: photo.viewOnce), isAnimated: false
            )
            let filename: String
            if photo.viewOnce {
                filename = ViewOnce.filename(for: .photo, seconds: photo.onceSeconds)
            } else {
                let retention = try? await room.stateEvents(eventType: .roomRetention)
                let off = retention.map { events in
                    events.first(where: { $0.stateKey.isEmpty }).map { Disappearing(stateJSON: $0.contentJson) == .off } ?? true
                } == true
                filename = !photo.disappearingAtSend && off
                    ? OutgoingPhoto.copyableFilename : OutgoingPhoto.restrictedFilename
            }
            let params = UploadParameters(
                source: .data(bytes: photo.data, filename: filename),
                caption: photo.caption, formattedCaption: nil,
                mentions: nil, inReplyTo: replyingTo.flatMap(eventID)
            )
            let handle = try timeline.sendImage(
                params: params,
                thumbnailSource: photo.viewOnce ? nil : .data(bytes: photo.thumbnail, filename: "thumbnail.jpg"),
                imageInfo: info
            )
            try await handle.join()
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func sendVideo(_ video: OutgoingVideo, replyingTo: String?) async throws {
        guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
        do {
            if !room.isSendQueueEnabled() { room.enableSendQueue(enable: true) }
            let size = (try? FileManager.default.attributesOfItem(atPath: video.file.path)[.size] as? NSNumber)?.uint64Value
            let info = VideoInfo(
                duration: video.seconds, height: UInt64(video.height), width: UInt64(video.width), mimetype: "video/mp4",
                size: size,
                thumbnailInfo: video.viewOnce ? nil : ThumbnailInfo(
                    height: UInt64(video.thumbnailHeight), width: UInt64(video.thumbnailWidth),
                    mimetype: "image/jpeg", size: UInt64(video.thumbnail.count)
                ),
                thumbnailSource: nil, blurhash: await ChatPreview.field(thumbnail: video.thumbnail, viewOnce: video.viewOnce)
            )
            // Read into memory so the plain file can go as soon as this returns.
            let data = try Data(contentsOf: video.file)
            let filename = video.viewOnce ? ViewOnce.filename(for: .video, seconds: video.onceSeconds) : "video.mp4"
            let params = UploadParameters(
                source: .data(bytes: data, filename: filename), caption: video.caption, formattedCaption: nil,
                mentions: nil, inReplyTo: replyingTo.flatMap(eventID)
            )
            let handle = try timeline.sendVideo(
                params: params,
                thumbnailSource: video.viewOnce ? nil : .data(bytes: video.thumbnail, filename: "thumbnail.jpg"),
                videoInfo: info
            )
            try await handle.join()
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    // A replacement of a reserved, nonexistent event uses the same SDK unread
    // and push suppression as edits. Never put the actual target in the envelope.
    private static let pinAnchor = "$app.totality.pin.v1"

    private func managesPins(_ info: RoomInfo) -> Bool {
        if !isManaged { return true }
        return (info.creators ?? []).contains(ownUserID)
            || Int(info.powerLevels?.userPowerLevels()[ownUserID] ?? 0) >= GroupRole.manageLevel
    }

    func setPin(_ target: String, pinned: Bool) async throws {
        guard room.membership() == .joined, await room.isEncrypted(),
              managesPins(try await room.roomInfo()), target.hasPrefix("$") else {
            throw MessagesError.failed("Couldn’t update pins.")
        }
        let change = ["msgtype": ChannelPins.messageType, "body": try ChannelPins.body(target: target, pinned: pinned)]
        var content: [String: Any] = change
        content["m.new_content"] = change
        content["m.relates_to"] = ["rel_type": "m.replace", "event_id": Self.pinAnchor]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
        _ = try await room.sendRaw(eventType: "m.room.message", content: json)
    }

    func observePins(_ refresh: @escaping @Sendable () -> Void) {
        // A redaction can remove an old pin or unpin, so the next load rereads everything.
        let listener = PinListener(refresh) { [weak self] in self?.lock.withLock { self?.pinScan = nil } }
        let subscriptions = [
            room.subscribeToMessageLikeEvents(eventType: .roomMessage, listener: listener),
            room.subscribeToMessageLikeEvents(eventType: .roomRedaction, listener: listener),
            room.subscribeToStateEvents(eventType: .roomPowerLevels, listener: StateListener { _ in refresh() })
        ]
        register(subscriptions)
    }

    /// Pin controls and power changes read so far, oldest first, and the newest event among what was read.
    /// Not the server's own place marker: asked for the newest page it hands back one that nothing ever
    /// comes after, so a pin made while the channel was open wouldn't show until it was opened again.
    private var pinScan: (events: [ChannelPins.Event], newest: String?)?
    /// How far back the transcript pages to find pinned messages. Older pins wait until the
    /// person scrolls back that far.
    private static let pinLookback = 5

    // The SDK aggregates replacements away. Read envelopes in room order, decrypting only
    // candidates, with power changes interleaved. The whole history is read once per session;
    // after that only what arrived since.
    func loadPins() async throws -> ChannelPins {
        guard room.membership() == .joined, await room.isEncrypted(),
              let base = MatrixMessagesService.clientURL(path: "/rooms/\(id)/messages") else {
            throw MessagesError.failed("Couldn’t load pins.")
        }
        let cached = lock.withLock { pinScan }
        var fresh = [ChannelPins.Event]()
        var newest: String?
        var caughtUp = false
        var cursor: String?
        var cursors = Set<String>()
        repeat {
            try Task.checkCancellation()
            if let cursor, !cursors.insert(cursor).inserted { throw URLError(.badServerResponse) }
            let page = try await pinPage(base, from: cursor)
            if cursor == nil { newest = page.chunk.first?["event_id"] as? String }
            let known = cached?.newest.flatMap { id in page.chunk.firstIndex { $0["event_id"] as? String == id } }
            fresh += try await pinEvents(Array(page.chunk.prefix(known ?? page.chunk.count)))
            caughtUp = known != nil
            cursor = page.end
        } while cursor != nil && !caughtUp
        let events = (caughtUp ? cached?.events ?? [] : []) + fresh.reversed()
        lock.withLock { pinScan = (events, newest) }

        let info = try await room.roomInfo()
        let pins = ChannelPins(events: events, creators: Set(info.creators ?? []),
                               manageLevel: isManaged ? GroupRole.manageLevel : 0, canManage: managesPins(info),
                               ordinaryChat: !isManaged)
        // Resolve through the same live transcript as normal messages so edits,
        // expiry and redactions never leave a second, stale copy of the words.
        var missing = Set(pins.targets)
        for _ in 0..<Self.pinLookback {
            try Task.checkCancellation()
            lock.withLock {
                for item in items {
                    if let event = item.asEvent(), case .eventId(let id) = event.eventOrTransactionId {
                        missing.remove(id)
                    }
                }
            }
            if missing.isEmpty { break }
            if try await timeline.paginateBackwards(numEvents: 200) { break }
        }
        guard room.membership() == .joined else { throw MessagesError.failed("Couldn’t load pins.") }
        return pins
    }

    private func pinPage(_ base: URL, from: String?) async throws -> (chunk: [[String: Any]], end: String?) {
        var url = base
        url.append(queryItems: [
            URLQueryItem(name: "dir", value: "b"),
            URLQueryItem(name: "limit", value: "200"),
            URLQueryItem(name: "filter", value: #"{"types":["m.room.encrypted","m.room.power_levels"]}"#)
        ])
        if let from { url.append(queryItems: [URLQueryItem(name: "from", value: from)]) }
        let request = try MatrixMessagesService.freshRead(url, client: client)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let page = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let chunk = page["chunk"] as? [[String: Any]] else { throw URLError(.badServerResponse) }
        return (chunk, page["end"] as? String)
    }

    /// One page's pin controls and power changes, in the page's own order.
    private func pinEvents(_ chunk: [[String: Any]]) async throws -> [ChannelPins.Event] {
        var events = [ChannelPins.Event]()
        for raw in chunk {
            try Task.checkCancellation()
            let content = raw["content"] as? [String: Any]
            let redacted = (raw["unsigned"] as? [String: Any])?["redacted_because"] != nil
            if raw["type"] as? String == "m.room.power_levels", raw["state_key"] as? String == "" {
                events.append(.levels(redacted ? [:] : (content?["users"] as? [String: Int] ?? [:])))
                continue
            }
            guard !redacted, let eventID = raw["event_id"] as? String,
                  raw["type"] as? String == "m.room.encrypted",
                  content?["ciphertext"] is String,
                  let relation = content?["m.relates_to"] as? [String: Any],
                  relation["rel_type"] as? String == "m.replace",
                  relation["event_id"] as? String == Self.pinAnchor,
                  let sender = raw["sender"] as? String else { continue }
            // One unreadable control, from anyone, is skipped rather than breaking every pin.
            guard let event = try? await room.loadOrFetchEvent(eventId: eventID),
                  event.eventId() == eventID, event.senderId() == sender,
                  case .messageLike(.roomMessage(.other(let type, let body), _))? = try? event.content(),
                  ChannelPins.isControl(type) else { continue }
            events.append(.change(sender: sender, body: body))
        }
        return events
    }

    func sendOnceEvent(_ event: OnceEvent) async throws {
        guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
        do {
            let resolvedTarget = eventID(event.targetID) ?? event.targetID
            let payloadEvent = OnceEvent(
                targetID: resolvedTarget,
                kind: event.kind,
                media: event.media,
                mediaSender: event.mediaSender
            )
            let payload = String(decoding: try JSONEncoder().encode(payloadEvent), as: UTF8.self)
            let json = try QuietNote.content(type: OnceEvent.messageType, payload: payload, words: payloadEvent.words)
            _ = try await room.sendRaw(eventType: "m.room.message", content: json)
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func downloadFile(_ message: String) async throws -> Data {
        guard let source = lock.withLock({ fileSources[message] }) else {
            throw MessagesError.failed("That file isn’t here any more.")
        }
        do {
            let bytes = try await client.getMediaContent(mediaSource: source.source)
            guard source.multipart else { return bytes }
            return try await ChatFileManifest.download(bytes) { [self] location in
                guard lock.withLock({ fileSources[message]?.multipart == true }) else {
                    throw MessagesError.failed("That file isn’t here any more.")
                }
                return try await client.getMediaContent(mediaSource: try MediaSource.fromUrl(url: location))
            }
        }
        catch { throw MatrixMessagesService.translate(error) }
    }

    func video(_ message: String) async throws -> Data {
        guard let source = lock.withLock({ videoSources[message] }) else { throw MessagesError.failed("That video isn't here any more.") }
        do { return try await client.getMediaContent(mediaSource: source) } catch { throw MatrixMessagesService.translate(error) }
    }

    func toggleReaction(_ key: String, on message: String) async throws {
        do {
            _ = try await timeline.toggleReaction(itemId: try itemID(message), key: key)
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func discardExpiredText(_ event: String, own: Bool) -> Bool {
        edits.remove(.init(id, event), own: own, expired: true)
        if own { cleanup() }
        return true
    }

    func delete(_ message: String) async throws {
        lock.withLock {
            if copyablePhotoEvents[message] != nil { redacting.insert(message) }
        }
        do {
            let target = try itemID(message)
            try await timeline.redactEvent(eventOrTransactionId: target, reason: nil)
            if case .eventId(let original) = target {
                edits.remove(.init(id, original), own: true)
                cleanup()
            }
            _ = lock.withLock { copyablePhotoEvents.removeValue(forKey: message) }
        } catch {
            _ = lock.withLock { redacting.remove(message) }
            throw MatrixMessagesService.translate(error)
        }
    }

    func photo(_ message: String, thumbnail: Bool) async throws -> Data {
        guard let sources = lock.withLock({ photoSources[message] }) else { throw MessagesError.failed("That photo isn't here any more.") }
        do {
            // The SDK downloads the ciphertext and opens it with the key from the message.
            if thumbnail, let small = sources.thumbnail { return try await client.getMediaContent(mediaSource: small) }
            return try await client.getMediaContent(mediaSource: sources.full)
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func photoForLibraryCopy(_ message: String) async throws -> Data {
        guard let event = eventID(message), photoCopyIsCurrent(message, event: event),
              await room.isEncrypted() else { throw PhotoCopyError.unavailable }
        let data = try await photo(message, thumbnail: false)
        guard photoCopyIsCurrent(message, event: event) else { throw PhotoCopyError.unavailable }
        return data
    }

    func photoCopyIsCurrent(_ message: String, event: String) -> Bool {
        room.membership() == .joined && lock.withLock {
            copyablePhotoEvents[message] == event && !redacting.contains(message)
        }
    }

    func validatePhotoCopy(_ message: String, event: String) async throws {
        guard photoCopyIsCurrent(message, event: event),
              try await MatrixMessagesService.isJoined(id, client: client),
              let url = MatrixMessagesService.clientURL(path: "/rooms/\(id)/event/\(event)") else {
            throw PhotoCopyError.unavailable
        }
        let (data, response) = try await URLSession.shared.data(for: MatrixMessagesService.freshRead(url, client: client))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let original = try? JSONDecoder().decode(CopyEvent.self, from: data),
              original.type == "m.room.encrypted", original.unsigned?.redacted_because == nil,
              original.content.ciphertext?.isEmpty == false,
              photoCopyIsCurrent(message, event: event) else { throw PhotoCopyError.unavailable }
    }

    private struct CopyEvent: Decodable {
        struct Unsigned: Decodable {
            struct Redaction: Decodable {}
            var redacted_because: Redaction?
        }
        struct Content: Decodable { var ciphertext: String? }
        var type: String
        var unsigned: Unsigned?
        var content: Content
    }

    func retry(_ message: String) async throws {
        guard await room.isEncrypted() else { throw MessagesError.notEncrypted }
        guard let id = lock.withLock({ sendIDs[message] }) else { return }
        do {
            room.enableSendQueue(enable: true)
            _ = try await timeline.retrySend(itemId: id, target: .event)
        } catch {
            throw MatrixMessagesService.translate(error)
        }
    }

    func markRead(share: Bool) async {
        guard !isClosed else { return }
        try? await timeline.markAsRead(receiptType: share ? .read : .readPrivate)
    }

    func setTyping(_ typing: Bool) async {
        try? await room.typingNotice(isTyping: typing)
    }

    func close() {
        let old = lock.withLock {
            closed = true
            defer { handles = [] }
            return handles
        }
        old.forEach { $0.cancel() }
    }

    static func change(_ diff: TimelineDiff) -> ListChange<TimelineItem> {
        switch diff {
        case .append(let values): .append(values)
        case .clear: .clear
        case .pushFront(let value): .pushFront(value)
        case .pushBack(let value): .pushBack(value)
        case .popFront: .popFront
        case .popBack: .popBack
        case .insert(let index, let value): .insert(Int(index), value)
        case .set(let index, let value): .set(Int(index), value)
        case .remove(let index): .remove(Int(index))
        case .truncate(let length): .truncate(Int(length))
        case .reset(let values): .reset(values)
        }
    }
}

/// Reads and saves the SDK's session in the Keychain item the app and its notification extension share.
/// The extension has its own copy of this; keep the two in step.
final class KeychainSessionDelegate: ClientSessionDelegate, @unchecked Sendable {
    private let keys: any KeyStore
    private let name: String

    init(keys: any KeyStore, name: String) {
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

/// The SDK's session, in a form the Keychain can hold.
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

private final class RoomsListener: RoomListEntriesListener {
    let handle: @Sendable ([RoomListEntriesUpdate]) -> Void
    init(_ handle: @escaping @Sendable ([RoomListEntriesUpdate]) -> Void) { self.handle = handle }
    func onUpdate(roomEntriesUpdate: [RoomListEntriesUpdate]) { handle(roomEntriesUpdate) }
}

private final class PinListener: RoomMessageLikeEventsListener {
    let refresh: @Sendable () -> Void
    let redacted: @Sendable () -> Void
    init(_ refresh: @escaping @Sendable () -> Void, redacted: @escaping @Sendable () -> Void) {
        self.refresh = refresh
        self.redacted = redacted
    }

    func onEvent(event: RoomMessageLikeEvent) {
        if event.eventType == .roomRedaction { redacted(); refresh(); return }
        guard event.encryptionInfo != nil,
              let content = try? JSONSerialization.jsonObject(with: Data(event.contentJson.utf8)) as? [String: Any],
              content["msgtype"] as? String == ChannelPins.messageType else { return }
        refresh()
    }
}

/// Capture the full decrypted relation before timeline aggregation loses earlier revisions.
private final class EditListener: RoomMessageLikeEventsListener {
    let room: String
    let own: String
    let store: MatrixEditStore
    let posted: @Sendable () -> Void
    let refresh: @Sendable () -> Void

    init(room: String, own: String, store: MatrixEditStore, posted: @escaping @Sendable () -> Void,
         refresh: @escaping @Sendable () -> Void) {
        self.posted = posted
        self.room = room
        self.own = own
        self.store = store
        self.refresh = refresh
    }

    func subscribe(_ room: Room) -> [TaskHandle] {
        [.roomMessage, .roomRedaction].map { room.subscribeToMessageLikeEvents(eventType: $0, listener: self) }
    }

    func onEvent(event: RoomMessageLikeEvent) {
        if event.sender != own { posted() }
        guard let content = try? JSONSerialization.jsonObject(with: Data(event.contentJson.utf8)) as? [String: Any] else { return }
        if event.eventType == .roomRedaction, let target = content["redacts"] as? String {
            store.remove(.init(room, target), own: event.sender == own)
            refresh()
            return
        }
        guard event.encryptionInfo != nil,
              content["msgtype"] as? String != ChannelPins.messageType,
              (content["m.relates_to"] as? [String: Any])?["rel_type"] as? String == "m.replace" else { return }
        let raw: [String: Any] = ["content": content, "event_id": event.eventId, "sender": event.sender,
                                  "type": "m.room.message", "origin_server_ts": event.timestamp, "room_id": room]
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: .sortedKeys) else { return }
        store.record(String(decoding: data, as: UTF8.self), room: room, own: event.sender == own)
        refresh()
    }
}

private final class TimelineDiffListener: TimelineListener {
    let handle: @Sendable ([TimelineDiff]) -> Void
    init(_ handle: @escaping @Sendable ([TimelineDiff]) -> Void) { self.handle = handle }
    func onUpdate(diff: [TimelineDiff]) { handle(diff) }
}

private final class StateListener: RoomStateEventsListener {
    let handle: @Sendable ([RoomStateEvent]) -> Void
    init(_ handle: @escaping @Sendable ([RoomStateEvent]) -> Void) { self.handle = handle }
    func onUpdate(events: [RoomStateEvent]) { handle(events) }
}

private final class TypingListener: TypingNotificationsListener {
    let handle: @Sendable ([String]) -> Void
    init(_ handle: @escaping @Sendable ([String]) -> Void) { self.handle = handle }
    func call(typingUserIds: [String]) { handle(typingUserIds) }
}

private final class SyncStateListener: SyncServiceStateObserver {
    let handle: @Sendable (SyncServiceState) -> Void
    init(_ handle: @escaping @Sendable (SyncServiceState) -> Void) { self.handle = handle }
    func onUpdate(state: SyncServiceState) { handle(state) }
}

private final class RecoveryProgress: EnableRecoveryProgressListener {
    func onUpdate(status: EnableRecoveryProgress) {}
}

private final class MessageMatches: SearchServiceResultsListener, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [SearchServiceResult] = []
    private var signal: AsyncStream<Void>.Continuation?

    func observe(_ continuation: AsyncStream<Void>.Continuation) -> [SearchServiceResult] {
        lock.withLock {
            signal = continuation
            return rows
        }
    }
    var snapshot: [SearchServiceResult] { lock.withLock { rows } }

    func onUpdate(updates: [SearchServiceResultsUpdate]) {
        guard !updates.isEmpty else { return }
        lock.withLock {
            signal?.yield(())
            for update in updates {
                switch update {
                case .reset(let values): rows = values
                case .append(let values): rows.append(contentsOf: values)
                case .clear: rows.removeAll()
                case .pushFront(let value): rows.insert(value, at: 0)
                case .pushBack(let value): rows.append(value)
                case .popFront: if !rows.isEmpty { rows.removeFirst() }
                case .popBack: _ = rows.popLast()
                case .insert(let i, let value): if Int(i) <= rows.count { rows.insert(value, at: Int(i)) }
                case .set(let i, let value): if rows.indices.contains(Int(i)) { rows[Int(i)] = value }
                case .remove(let i): if rows.indices.contains(Int(i)) { rows.remove(at: Int(i)) }
                case .truncate(let n): rows = Array(rows.prefix(Int(n)))
                @unknown default: rows.removeAll()
                }
            }
        }
    }
}
#endif
