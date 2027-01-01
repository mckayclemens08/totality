#if canImport(MatrixRustSDK)
import Foundation
@preconcurrency import MatrixRustSDK
import TotalityCore
import TotalityMessages

/// Shared task lists over Matrix: one end-to-end encrypted room per list (issue 123, step 6). It lives in the
/// app, which may import Messages, so Tasks sees only `SharedRooms`. Nothing here logs.
///
/// What the server sees: that a room exists with the fixed name and topic in `SharedRoomMarker`, who is in
/// it with which power level, and when each encrypted post was sent. Everything else, the list's name, its
/// tasks, assignments and comments, is encrypted on the device inside `m.room.message` events.
@MainActor
final class MatrixTaskRooms: SharedRooms {
    private let messages: MessagesModel
    /// Whose rooms these are: Tasks' shared lists, or Social's posts. Each only ever sees its own.
    private let marker: RoomMarker

    init(messages: MessagesModel, marker: RoomMarker = SharedRoomMarker.tasks) {
        self.messages = messages
        self.marker = marker
    }

    var unavailableReason: String? {
        if case .unavailable(let reason) = messages.phase { return reason }
        return nil
    }

    var ownUsername: String? {
        get async {
            guard let service = try? await service() else { return nil }
            return Self.handle(service.userID)
        }
    }

    func service() async throws -> MatrixMessagesService {
        if messages.phase != .ready { await messages.connect() }
        guard let service = messages.connectedService as? MatrixMessagesService else {
            throw SharedRoomError.unavailable(unavailableReason ?? "Shared lists need Messages to connect. Open Messages to check, then try again.")
        }
        try await service.openForUse()
        // Another account may have signed in meanwhile.
        guard messages.connectedService === service else { throw SharedRoomError.stillOpening }
        return service
    }

    private func room(_ id: String) async throws -> Room {
        guard let room = try await service().client.getRoom(roomId: id) else {
            throw SharedRoomError.failed("That list isn't on this device yet. Pull down to try again.")
        }
        return room
    }

    // MARK: Handles

    nonisolated static func userID(_ handle: String) -> String {
        "@\(handle):\(MatrixMessagesService.serverName)"
    }

    /// A Matrix ID on Totality's own server as a handle. Anyone elsewhere is nil: federation is off.
    nonisolated static func handle(_ userID: String) -> String? {
        let suffix = ":" + MatrixMessagesService.serverName
        guard userID.hasPrefix("@"), userID.hasSuffix(suffix) else { return nil }
        return String(userID.dropFirst().dropLast(suffix.count))
    }

    nonisolated private static func level(_ power: PowerLevel) -> Int {
        switch power {
        case .infinite: SharedRole.owner.rawValue
        case .value(let value): Int(clamping: value)
        }
    }

    // MARK: Rooms and invites

    private func sharedRooms(_ membership: Membership) async throws -> [(Room, RoomInfo)] {
        var found: [(Room, RoomInfo)] = []
        for room in try await service().client.rooms() where room.membership() == membership {
            guard let info = try? await room.roomInfo(), marker.matches(name: info.rawName, topic: info.topic) else { continue }
            found.append((room, info))
        }
        return found
    }

    func rooms() async throws -> [String] {
        try await sharedRooms(.joined).map { $0.0.id() }
    }

    func localMembership(in id: String, for username: String) -> Bool? {
        // Invalidate a displayed post when the SDK reports a membership change.
        _ = messages.sharedContentRevision
        guard let service = messages.connectedService as? MatrixMessagesService,
              Self.handle(service.userID)?.lowercased() == username.lowercased(),
              let room = try? service.client.getRoom(roomId: id) else { return nil }
        return room.membership() == .joined
    }

    func invites() async throws -> [SharedRoomInvite] {
        try await sharedRooms(.invited).map { room, info in
            SharedRoomInvite(room: room.id(), inviter: info.inviter.flatMap { Self.handle($0.userId) }, date: nil)
        }
    }

    func create(inviting people: [String: SharedRole]) async throws -> String {
        let service = try await service()
        do {
            let invitees = people.filter { Self.userID($0.key) != service.userID }
            let names = invitees.keys.sorted()
            for name in names { try await requireAccount(name, service: service) }
            // Only the owner invites, removes, or changes the room; editors and viewers post. The server
            // enforces these. Whether a post is an edit is checked again by every device. Everyone asked in
            // now gets their role in the room's first power levels, which the server sets before it sends
            // any invite, so nobody ever holds more than they were given.
            // The creator isn't listed: Totality's server makes room version 12 rooms, where the creator
            // already outranks everyone and the server refuses power levels that name them
            // (M_INVALID_PARAM). `history` reads the creator from the room's `creators` instead.
            let users = Self.invitedPowerLevels(invitees.map { (Self.userID($0.key), $0.value) })
            let levels = PowerLevels(
                usersDefault: 0, eventsDefault: 0, stateDefault: Int32(SharedRole.owner.rawValue),
                ban: Int32(SharedRole.owner.rawValue), kick: Int32(SharedRole.owner.rawValue),
                redact: Int32(SharedRole.owner.rawValue), invite: Int32(SharedRole.owner.rawValue),
                notifications: nil, users: users, events: [:]
            )
            let id = try await service.client.createRoom(request: CreateRoomParameters(
                name: marker.name, topic: marker.topic, isEncrypted: true, isDirect: false,
                visibility: .private, preset: .privateChat,
                invite: names.isEmpty ? nil : names.map(Self.userID), powerLevelContentOverride: levels
            ))
            let arrived = try await MatrixWait.until(attempts: 50) { (try? service.client.getRoom(roomId: id)) != nil }
            guard arrived, try service.client.getRoom(roomId: id) != nil else {
                throw SharedRoomError.failed("The new list didn't arrive from the server. Try again.")
            }
            return id
        } catch {
            throw Self.translate(error)
        }
    }

    func invite(_ username: String, as role: SharedRole, to id: String) async throws {
        let service = try await service()
        let person = Self.userID(username)
        guard person != service.userID else { return }
        do {
            try await requireAccount(username, service: service)
            let room = try await room(id)
            // The SDK changes power levels from its own copy of the room's state, so it can't until that
            // has synced, as for a room made a moment ago. The role has to be set before the invite.
            guard try await Self.powerLevelsArrived(in: room) else { throw Self.settingsNotHere }
            // The server gives whoever made a room full control for good, whatever role it's told.
            guard try await room.roomInfo().creators?.contains(person) != true else { throw SharedRoomError.creatorLeft(username) }
            // The role is set before the invite, so they never hold more than they were given.
            try await room.updatePowerLevelsForUsers(updates: [UserPowerLevelUpdate(userId: person, powerLevel: Int64(Self.invitedLevel(role)))])
            try await room.inviteUserById(userId: person)
            await Self.memberArrived(person, in: room)
        } catch {
            throw Self.translate(error)
        }
    }

    /// Throws `noSuchPerson` unless the handle has an account on Totality's server.
    func requireAccount(_ username: String, service: MatrixMessagesService) async throws {
        do {
            _ = try await service.client.getProfile(userId: Self.userID(username))
        } catch let error as ClientError {
            if case .MatrixApi(_, let code, _, _) = error, code == "M_NOT_FOUND" { throw SharedRoomError.noSuchPerson(username) }
            throw error
        }
    }

    /// A new room's `users` power levels: only the people invited, never its creator (room version 12).
    nonisolated static func invitedPowerLevels(_ invitees: [(userID: String, role: SharedRole)]) -> [String: Int32] {
        Dictionary(invitees.map { ($0.userID, Int32(invitedLevel($0.role))) }, uniquingKeysWith: { first, _ in first })
    }

    /// An invite never hands over the room: someone asked in as owner joins as an editor until `setRole`.
    nonisolated private static func invitedLevel(_ role: SharedRole) -> Int {
        role == .owner ? SharedRole.editor.rawValue : role.rawValue
    }

    static let settingsNotHere = SharedRoomError.failed("This room's settings haven't arrived from the server yet. Try again in a moment.")

    /// Whether the room's power levels are on this device yet, waiting up to 15 seconds for them.
    static func powerLevelsArrived(in room: Room) async throws -> Bool {
        try await MatrixWait.until { (try? await room.roomInfo())?.powerLevels != nil }
    }

    func setRole(_ role: SharedRole, for username: String, in id: String) async throws {
        let service = try await service()
        do {
            let room = try await room(id)
            guard try await Self.powerLevelsArrived(in: room) else { throw Self.settingsNotHere }
            let info = try await room.roomInfo()
            let (members, unlimited) = try await Self.members(of: room)
            // Someone who has left can still be given power, and then nobody could manage it.
            if role == .owner, !members.contains(where: { $0.username == username && !$0.isInvited }) {
                throw SharedRoomError.failed("They’ve left, so they can’t become the owner.")
            }
            // Room version 12 creators hold infinite power outside `m.room.power_levels.users`, and the
            // server refuses updates naming them (M_INVALID_PARAM). Never include any creator in `updates`.
            let creators = Set((info.creators ?? []) + unlimited.map(Self.userID))
            let target = Self.userID(username)
            if creators.contains(target), role != .owner {
                throw SharedRoomError.failed("The original creator stays an owner unless they leave.")
            }
            if !creators.contains(target) {
                try await room.updatePowerLevelsForUsers(updates: [UserPowerLevelUpdate(userId: target, powerLevel: Int64(role.rawValue))])
            }
            // Someone handing over steps down to editor, but only once the new owner is sure to still be here:
            // leaving at the same moment would leave nobody who can manage it.
            if role == .owner, !creators.contains(service.userID) {
                guard try await Self.members(of: room).0.contains(where: { $0.username == username && !$0.isInvited }) else {
                    throw SharedRoomError.failed("They’ve left, so you’re still the owner.")
                }
                try await room.updatePowerLevelsForUsers(updates: [UserPowerLevelUpdate(userId: service.userID, powerLevel: Int64(SharedRole.editor.rawValue))])
            }
        } catch {
            throw Self.translate(error)
        }
    }

    func remove(_ username: String, from id: String) async throws {
        do { try await room(id).kickUser(userId: Self.userID(username), reason: nil) } catch { throw Self.translate(error) }
    }

    func accept(_ id: String) async throws {
        let room = try await room(id)
        do { try await room.join() } catch { throw Self.translate(error) }
        guard await room.isEncrypted() else {
            try? await room.leave()
            throw SharedRoomError.notEncrypted
        }
    }

    func decline(_ id: String) async throws {
        // Leaving an invite is all declining is: nothing is sent to the inviter.
        do { try await room(id).leave() } catch { throw Self.translate(error) }
    }

    func leave(_ id: String) async throws {
        do { try await room(id).leave() } catch { throw Self.translate(error) }
    }

    // MARK: History and posts

    func history(of id: String) async throws -> SharedRoomHistory {
        try await history(of: id, requireFresh: false)
    }

    func historyForAccessCheck(of id: String) async throws -> SharedRoomHistory {
        try await history(of: id, requireFresh: true)
    }

    /// An offline timeline can omit a send whose receipt was lost.
    func publicationHistory(of id: String) async throws -> SharedRoomHistory {
        try await history(of: id, requireFresh: false, allowCached: false)
    }

    private func history(of id: String, requireFresh: Bool, allowCached: Bool = true) async throws -> SharedRoomHistory {
        let matrixService = try await service()
        let isSocial = marker.messageType == SharedRoomMarker.social.messageType
        if requireFresh, !isSocial { try await requireCurrentMembership(in: id, service: matrixService) }
        guard let room = try matrixService.client.getRoom(roomId: id) else {
            throw SharedRoomError.failed("That shared item isn’t on this device yet. Try again.")
        }
        guard room.membership() == .joined else { throw SharedRoomError.notAllowed }
        guard await room.isEncrypted() else { throw SharedRoomError.notEncrypted }
        do {
            await matrixService.client.encryption().waitForE2eeInitializationTasks()
            let info = try await room.roomInfo()
            if requireFresh, !marker.matches(name: info.rawName, topic: info.topic) { throw SharedRoomError.notAllowed }
            let (members, unlimited) = try await Self.members(of: room)
            let listed = (info.creators ?? []).compactMap { Self.handle($0) }
            let creators = listed.isEmpty ? unlimited : listed

            // The live timeline can leave out custom encrypted posts that are in the room's history (seen with
            // Social, then with new group rooms, 2026-12-16). Every shared room is read from the server's
            // history, decrypted on this device; the timeline is only an offline fallback.
            do {
                do {
                    let (events, reachedStart, removals) = try await encryptedHistory(of: room, service: matrixService)
                    guard room.membership() == .joined else { throw SharedRoomError.notAllowed }
                    if requireFresh { try await requireCurrentMembership(in: id, service: matrixService) }
                    return SharedRoomHistory.reading(timeline: events, creators: creators, members: members, reachedStart: reachedStart, removals: removals)
                } catch let error as URLError where allowCached && !requireFresh &&
                    [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost].contains(error.code) {
                    // The SDK can still replay cached history when a connection is unavailable.
                }
            }

            let timeline = try await room.timeline()
            let items = TimelineItems()
            let handle = await timeline.addListener(listener: TaskTimelineListener { items.apply($0) })
            defer { handle.cancel() }
            var reachedStart = false
            for _ in 0..<40 where !reachedStart {
                reachedStart = try await timeline.paginateBackwards(numEvents: 200)
            }
            // Give the listener a brief moment to settle initial diffs and any in-flight decryption.
            try? await Task.sleep(for: .milliseconds(150))
            for _ in 0..<10 where items.snapshot().isEmpty || Self.hasUnreadable(items.snapshot()) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            var events: [SharedRoomEvent] = []
            var removals: [SharedRoomRemoval] = []
            var needsEnvelope = false
            for item in items.snapshot() {
                guard let event = item.asEvent(), let sender = Self.handle(event.sender) else { continue }
                let eventID: String = switch event.eventOrTransactionId {
                case .eventId(let id): id
                case .transactionId(let id): id
                }
                let date = MatrixMessagesService.date(event.timestamp)
                switch event.content {
                case .msgLike(let like):
                    switch like.kind {
                    case .message(let content):
                        guard event.isRemote, !content.isEdited,
                              case .other(let type, let body) = content.msgType, type == marker.messageType else { continue }
                        // If the timeline shows only the inner type, check the wire events before counting any post.
                        guard event.eventTypeRaw == "m.room.encrypted" else {
                            needsEnvelope = true
                            continue
                        }
                        events.append(.post(id: eventID, sender: sender, date: date, body: body))
                    case .unableToDecrypt:
                        events.append(.unreadable(id: eventID, sender: sender, date: date))
                    case .redacted:
                        removals.append(SharedRoomRemoval(id: eventID, sender: sender, date: date))
                    default:
                        break
                    }
                case .state(_, .roomPowerLevels(_, _, let users, _, _, _)):
                    var levels: [String: Int] = [:]
                    for (user, level) in users { if let name = Self.handle(user) { levels[name] = Int(clamping: level) } }
                    events.append(.roles(levels))
                default:
                    break
                }
            }
            if needsEnvelope && !isSocial {
                (events, reachedStart, removals) = try await encryptedHistory(of: room, service: matrixService)
                guard room.membership() == .joined else { throw SharedRoomError.notAllowed }
            }
            // The creators are added to every set of roles, and the oldest part, if it didn't load, counts
            // under today's roles rather than being dropped.
            if requireFresh {
                guard room.membership() == .joined else { throw SharedRoomError.notAllowed }
                try await requireCurrentMembership(in: id, service: matrixService)
            }
            return SharedRoomHistory.reading(timeline: events, creators: creators, members: members, reachedStart: reachedStart, removals: removals)
        } catch let error as SharedRoomError {
            throw error
        } catch {
            throw Self.translate(error)
        }
    }

    private struct HistoryPage: Decodable {
        var chunk: [Event]
        var end: String?

        struct Event: Decodable {
            var event_id: String
            var type: String
            var sender: String
            var origin_server_ts: UInt64
            var state_key: String?
            var content: Content
            var unsigned: Unsigned?

            struct Unsigned: Decodable {
                var redacted_because: Redaction?

                struct Redaction: Decodable {}
            }

            struct Content: Decodable {
                var users: [String: Int]?
                var ciphertext: String?
                /// Relations stay outside the ciphertext. Shared posts never carry one, so an edit, reply or
                /// annotation is never replayed as a post of its own.
                var relation: Relation?

                struct Relation: Decodable {}

                enum CodingKeys: String, CodingKey {
                    case users, ciphertext
                    case relation = "m.relates_to"
                }
            }
        }
    }

    private func requireCurrentMembership(in room: String, service: MatrixMessagesService) async throws {
        guard try await MatrixMessagesService.isJoined(room, client: service.client) else {
            throw SharedRoomError.notAllowed
        }
    }

    /// The live timeline can omit encrypted Social events that are already in room history.
    /// Read the server's history order, then let the SDK decrypt each message on this device.
    func encryptedHistory(of room: Room, service: MatrixMessagesService, privateMessages: Bool = false,
                          since: Date? = nil) async throws -> ([SharedRoomEvent], Bool, [SharedRoomRemoval]) {
        var url = URLComponents(string: MatrixMessagesService.homeserver)
        url?.path = "/_matrix/client/v3/rooms/\(room.id())/messages"
        var cursor: String?
        var seenCursors = Set<String>()
        var seenEvents = Set<String>()
        var events: [SharedRoomEvent] = []
        var removals: [SharedRoomRemoval] = []
        var reachedStart = false

        pages: for _ in 0..<40 {
            try Task.checkCancellation()
            var query = [
                URLQueryItem(name: "dir", value: "b"),
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "filter", value: #"{"types":["m.room.encrypted","m.room.power_levels"]}"#)
            ]
            if let cursor { query.append(URLQueryItem(name: "from", value: cursor)) }
            url?.queryItems = query
            guard let pageURL = url?.url else { throw SharedRoomError.failed("Shared posts couldn't load. Try again.") }
            let (data, response) = try await URLSession.shared.data(for: MatrixMessagesService.freshRead(pageURL, client: service.client))
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if [401, 403, 404].contains(response.statusCode) { throw SharedRoomError.notAllowed }
            guard response.statusCode == 200 else { throw SharedRoomError.failed("Shared posts couldn't load. Try again.") }
            let page = try JSONDecoder().decode(HistoryPage.self, from: data)
            for item in page.chunk where seenEvents.insert(item.event_id).inserted {
                guard let sender = Self.handle(item.sender) else { continue }
                guard item.unsigned?.redacted_because == nil else {
                    if item.type == "m.room.encrypted" {
                        removals.append(SharedRoomRemoval(id: item.event_id, sender: sender,
                                                          date: Date(timeIntervalSince1970: Double(item.origin_server_ts) / 1000)))
                    }
                    continue
                }
                if item.type == "m.room.power_levels", item.state_key == "" {
                    let levels = (item.content.users ?? [:]).reduce(into: [String: Int]()) { roles, entry in
                        if let handle = Self.handle(entry.key) { roles[handle] = entry.value }
                    }
                    events.append(.roles(levels))
                } else if item.type == "m.room.encrypted", item.content.ciphertext?.isEmpty == false, item.content.relation == nil {
                    try Task.checkCancellation()
                    let date = Date(timeIntervalSince1970: Double(item.origin_server_ts) / 1000)
                    if let since, date < since { break pages }
                    if !privateMessages, let known = service.sharedPosts.post(item.event_id, in: room.id(), from: item.sender) {
                        if known.type == marker.messageType {
                            events.append(.post(id: item.event_id, sender: sender, date: date, body: known.body))
                        }
                        continue
                    }
                    guard let event = try? await room.loadOrFetchEvent(eventId: item.event_id),
                          event.eventId() == item.event_id, event.senderId() == item.sender,
                          let content = try? event.content() else {
                        events.append(.unreadable(id: item.event_id, sender: sender, date: date))
                        continue
                    }
                    switch content {
                    case .messageLike(.roomMessage(.text(let text), _)) where privateMessages:
                        if PrivatePost.isOne(text.body) {
                            events.append(.post(id: item.event_id, sender: sender, date: date, body: text.body))
                        }
                    case .messageLike(.roomMessage(.other(let type, let body), _)) where !privateMessages:
                        service.sharedPosts.keep(.init(sender: item.sender, type: type, body: body), event: item.event_id, in: room.id())
                        guard type == marker.messageType else { continue }
                        events.append(.post(id: item.event_id, sender: sender, date: date, body: body))
                    case .messageLike(.roomEncrypted):
                        events.append(.unreadable(id: item.event_id, sender: sender, date: date))
                    default:
                        break
                    }
                }
            }
            guard let next = page.end else {
                reachedStart = true
                break
            }
            guard seenCursors.insert(next).inserted else { break }
            cursor = next
        }
        return (events.reversed(), reachedStart, removals.reversed())
    }

    /// Waits until this phone knows the person it just invited is in the room. A post is encrypted for the
    /// members this phone knows of, so one sent any sooner can't be opened by the person it was sent for.
    static func memberArrived(_ person: String, in room: Room) async {
        _ = try? await MatrixWait.until(attempts: 50) {
            guard let known = try? await room.membersNoSync() else { return false }
            while let chunk = known.nextChunk(chunkSize: 100) {
                if chunk.contains(where: { $0.userId == person && ($0.membership == .invite || $0.membership == .join) }) { return true }
            }
            return false
        }
    }

    /// Who's in the room or invited, and who among them holds unlimited power.
    static func members(of room: Room) async throws -> ([SharedRoomMember], [String]) {
        let iterator = try await room.members()
        var result: [SharedRoomMember] = []
        var unlimited: [String] = []
        while let chunk = iterator.nextChunk(chunkSize: 100) {
            for member in chunk {
                guard let name = handle(member.userId), member.membership == .join || member.membership == .invite else { continue }
                if case .infinite = member.powerLevel { unlimited.append(name) }
                result.append(SharedRoomMember(username: name, level: level(member.powerLevel), isInvited: member.membership == .invite))
            }
        }
        return (result, unlimited)
    }

    func post(_ body: String, to id: String) async throws {
        let service = try await service()
        let room = try await room(id)
        // A post goes only into an encrypted room, so the label stays true.
        guard await room.isEncrypted() else { throw SharedRoomError.notEncrypted }
        await service.client.encryption().waitForE2eeInitializationTasks()
        let content: [String: String] = ["msgtype": marker.messageType, "body": body]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
        do {
            _ = try await room.sendRaw(eventType: "m.room.message", content: json)
        } catch {
            if (MatrixMessagesService.translate(error) as? MessagesError) == .offline {
                throw SharedRoomError.deliveryUnknown
            }
            throw Self.translate(error)
        }
    }

    func storeSealed(_ bytes: Data) async throws -> String {
        let service = try await service()
        do {
            return try await service.client.uploadMedia(mimeType: "application/octet-stream", data: bytes, progressWatcher: nil)
        } catch { throw Self.translate(error) }
    }

    func fetchSealed(_ location: String) async throws -> Data {
        // Whoever wrote the post chose the address, so only this server's own media is ever fetched.
        guard location.hasPrefix("mxc://\(MatrixMessagesService.serverName)/") else { throw SharedRoomError.notAllowed }
        let service = try await service()
        do {
            return try await service.client.getMediaContent(mediaSource: try MediaSource.fromUrl(url: location))
        } catch { throw Self.translate(error) }
    }

    private static func hasUnreadable(_ items: [TimelineItem]) -> Bool {
        items.contains { item in
            guard case .msgLike(let like) = item.asEvent()?.content, case .unableToDecrypt = like.kind else { return false }
            return true
        }
    }

    func chatPartners() async -> [String] {
        guard let service = try? await service() else { return [] }
        var people: Set<String> = []
        for room in service.client.rooms() where room.membership() == .joined {
            guard let info = try? await room.roomInfo(), info.isDirect,
                  !SharedRoomMarker.isSharedRoom(name: info.rawName, topic: info.topic),
                  let other = info.heroes.first.flatMap({ Self.handle($0.userId) })
            else { continue }
            people.insert(other)
        }
        return people.sorted()
    }

    func message(_ text: String, to username: String) async throws {
        _ = try await service()
        guard let chat = await messages.startChat(with: username) else {
            throw SharedRoomError.failed(messages.notice ?? "That chat couldn't be started.")
        }
        let model = try await messages.open(chat)
        model.draft = text
        await model.send()
        model.close()
    }

    static func translate(_ error: any Error) -> any Error {
        if let error = error as? SharedRoomError { return error }
        // Messages' wording, which only blames the connection when the network really failed.
        let told = MatrixMessagesService.translate(error)
        if told is CancellationError { return told }
        return SharedRoomError.failed((told as? MessagesError)?.message ?? "That didn't go through. Try again.")
    }
}

/// The timeline's items as its diffs arrive.
final class TimelineItems: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TimelineItem] = []

    func apply(_ diffs: [TimelineDiff]) {
        lock.withLock { for diff in diffs { MatrixChat.change(diff).apply(to: &items) } }
    }

    func snapshot() -> [TimelineItem] { lock.withLock { items } }
}

private final class TaskTimelineListener: TimelineListener {
    let handle: @Sendable ([TimelineDiff]) -> Void
    init(_ handle: @escaping @Sendable ([TimelineDiff]) -> Void) { self.handle = handle }
    func onUpdate(diff: [TimelineDiff]) { handle(diff) }
}
#endif
