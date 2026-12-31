#if canImport(MatrixRustSDK)
import Foundation
@preconcurrency import MatrixRustSDK
import TotalityCore
import TotalityGroups
import TotalityMessages

/// Groups over Matrix: one end-to-end encrypted room per group, and one per channel. It lives in the app,
/// which may import Messages, so Groups sees only `GroupRooms`. Nothing here logs.
///
/// What the server sees: that rooms exist with the fixed names and topics in `SharedRoomMarker.group` and
/// `.groupChannel`, who is in each with which power level, and when each encrypted event was sent. The
/// group's name, its channels' names and every message are encrypted on the device.
@MainActor
final class MatrixGroupRooms: GroupRooms, GroupTranscript {
    func scan(channel: String, limit: Int, receive: @escaping @MainActor @Sendable ([TranscriptLine]) async throws -> Void) async throws {
        let service = try await channelRooms.service()
        try await service.scanChannel(channel, limit: limit, receive: receive)
    }

    private let messages: MessagesModel
    /// The shared-room machinery, reused for the group room's encrypted history and posts.
    private let groupRooms: MatrixTaskRooms
    private let channelRooms: MatrixTaskRooms
    private let docRooms: MatrixTaskRooms

    init(messages: MessagesModel) {
        self.messages = messages
        groupRooms = MatrixTaskRooms(messages: messages, marker: SharedRoomMarker.group)
        channelRooms = MatrixTaskRooms(messages: messages, marker: SharedRoomMarker.groupChannel)
        docRooms = MatrixTaskRooms(messages: messages, marker: SharedRoomMarker.groupDoc)
    }

    var unavailableReason: String? { groupRooms.unavailableReason }

    var ownUsername: String? { get async { await groupRooms.ownUsername } }

    private func room(_ id: String) async throws -> Room {
        guard let room = try await groupRooms.service().client.getRoom(roomId: id) else {
            throw SharedRoomError.failed("That group isn't on this device yet. Pull down to try again.")
        }
        return room
    }

    func groups() async throws -> [String] { try await groupRooms.rooms() }

    func invites() async throws -> [SharedRoomInvite] { try await groupRooms.invites() }

    func invitedRole(for invite: SharedRoomInvite) async -> GroupRole? {
        guard let service = try? await groupRooms.service(),
              let room = try? service.client.getRoom(roomId: invite.room), room.membership() == .invited,
              let info = try? await room.roomInfo(),
              SharedRoomMarker.group.matches(name: info.rawName, topic: info.topic),
              let sender = info.inviter.flatMap({ MatrixTaskRooms.handle($0.userId) }),
              !sender.isEmpty, sender == invite.inviter,
              let level = info.powerLevels?.userPowerLevels()[service.userID] else { return nil }
        return GroupRole(rawValue: Int(level))
    }

    func allocate(_ kind: GroupRoomKind, inviting people: [String: Int]) async throws -> GroupRoomAllocation {
        let service = try await groupRooms.service()
        let marker: RoomMarker = switch kind {
        case .group: SharedRoomMarker.group
        case .channel: SharedRoomMarker.groupChannel
        case .doc: SharedRoomMarker.groupDoc
        }
        do {
            let invitees = people.filter { MatrixTaskRooms.userID($0.key) != service.userID }
            let names = invitees.keys.sorted()
            for name in names { try await groupRooms.requireAccount(name, service: service) }
            // Only admins and the owner invite, remove, redact or change the room; the server enforces it.
            // Everyone asked in gets their level in the first power levels, which the server sets before any
            // invite goes out, so nobody ever holds more than given. The creator isn't listed: in room
            // version 12 they already outrank everyone, and the server refuses levels that name them.
            let manage = Int32(GroupRole.manageLevel)
            let owner = Int32(GroupRole.owner.rawValue)
            let users = Dictionary(invitees.map { (MatrixTaskRooms.userID($0.key), Int32(min($0.value, GroupRole.admin.rawValue))) }, uniquingKeysWith: { first, _ in first })
            let levels: PowerLevels = switch kind {
            case .doc:
                // Doc rooms block View-only (0) on the wire via events_default = 25 and pin state changes to 100.
                PowerLevels(
                    usersDefault: 0, eventsDefault: 25, stateDefault: manage,
                    ban: manage, kick: manage, redact: manage, invite: manage,
                    notifications: nil, users: users, events: [
                        "m.room.join_rules": owner,
                        "m.room.history_visibility": owner,
                        "m.room.name": owner,
                        "m.room.topic": owner,
                        "m.room.encryption": owner,
                        "m.room.tombstone": owner,
                        "m.room.guest_access": owner,
                        "m.room.server_acl": owner,
                        "m.room.power_levels": owner,
                        "m.room.encrypted": 25,
                    ]
                )
            case .group, .channel:
                PowerLevels(
                    usersDefault: 0, eventsDefault: 0, stateDefault: manage,
                    ban: manage, kick: manage, redact: manage, invite: manage,
                    notifications: nil, users: users, events: [:]
                )
            }
            let id = try await service.client.createRoom(request: CreateRoomParameters(
                name: marker.name, topic: marker.topic, isEncrypted: true, isDirect: false,
                visibility: .private, preset: .privateChat,
                invite: names.isEmpty ? nil : names.map(MatrixTaskRooms.userID), powerLevelContentOverride: levels
            ))
            // createRoom committed. Even cancellation during local sync must preserve its ID.
            let arrived = try? await MatrixWait.until(attempts: 50) { (try? service.client.getRoom(roomId: id)) != nil }
            return GroupRoomAllocation(id: id, arrived: arrived == true)
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    /// Which handover a new room belongs to, and in an old room which one was accepted and by whom.
    private static let handoverType = "app.totality.handover"

    func allocate(_ kind: GroupRoomKind, following old: String, handover: UUID, levels: [String: Int], redact: Int?) async throws -> GroupRoomAllocation {
        let service = try await groupRooms.service()
        let marker: RoomMarker = switch kind {
        case .group: SharedRoomMarker.group
        case .channel: SharedRoomMarker.groupChannel
        case .doc: SharedRoomMarker.groupDoc
        }
        do {
            // The old room's own rules, with the people replaced. The maker isn't listed: see `allocate(_:inviting:)`.
            guard var power = try JSONSerialization.jsonObject(with: await roomState("m.room.power_levels", in: old, service: service)) as? [String: Any],
                  let url = MatrixMessagesService.clientURL(path: "/createRoom") else { throw SharedRoomError.notAllowed }
            power["users"] = Dictionary(uniqueKeysWithValues: levels.compactMap { name, level -> (String, Int)? in
                let id = MatrixTaskRooms.userID(name)
                return id == service.userID ? nil : (id, min(level, GroupRole.admin.rawValue))
            })
            if let redact { power["redact"] = redact }
            // The SDK can't say which room a new one follows, so this asks the server directly.
            var request = try MatrixMessagesService.freshRead(url, client: service.client)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "name": marker.name, "topic": marker.topic, "visibility": "private", "preset": "private_chat",
                "creation_content": ["predecessor": ["room_id": old], Self.handoverType: handover.uuidString] as [String: Any],
                "initial_state": [["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]],
                "power_level_content_override": power,
            ] as [String: Any])
            struct Made: Decodable { let room_id: String }
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SharedRoomError.failed("The new room couldn’t be made. Try again.") }
            let id = try JSONDecoder().decode(Made.self, from: data).room_id
            let arrived = try? await MatrixWait.until(attempts: 50) { (try? service.client.getRoom(roomId: id)) != nil }
            return GroupRoomAllocation(id: id, arrived: arrived == true)
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func predecessor(of id: String) async throws -> String? {
        let room = try await room(id)
        guard room.membership() == .joined else { throw SharedRoomError.notAllowed }
        // Read from the event that made the room itself: until that's here, "none" would only mean it hasn't arrived.
        struct Create: Decodable {
            struct Room: Decodable { let room_id: String }
            let predecessor: Room?
        }
        guard let made = try await room.stateEvents(eventType: .roomCreate).first(where: { $0.stateKey.isEmpty }),
              let content = try? JSONDecoder().decode(Create.self, from: Data(made.contentJson.utf8)) else {
            throw SharedRoomError.failed("That group isn't on this device yet. Pull down to try again.")
        }
        return content.predecessor?.room_id
    }

    func successor(_ id: String) async -> GroupSuccessor? {
        struct Create: Decodable {
            struct Room: Decodable { let room_id: String }
            let predecessor: Room?
            let additional_creators: [String]?
            let handover: String?

            enum CodingKeys: String, CodingKey {
                case predecessor, additional_creators
                case handover = "app.totality.handover"
            }
        }
        struct Encryption: Decodable { let algorithm: String? }
        // For an invitation this is only what the server showed with it.
        guard let room = try? await room(id), let info = try? await room.roomInfo(),
              let made = try? await room.stateEvents(eventType: .roomCreate).first(where: { $0.stateKey.isEmpty }),
              let maker = MatrixTaskRooms.handle(made.sender),
              let content = try? JSONDecoder().decode(Create.self, from: Data(made.contentJson.utf8)),
              content.additional_creators?.isEmpty ?? true,
              let old = content.predecessor?.room_id, let handover = content.handover.flatMap(UUID.init(uuidString:)) else { return nil }
        let locked = try? await room.stateEvents(eventType: .roomEncryption).first { $0.stateKey.isEmpty }
        let algorithm = locked.flatMap { try? JSONDecoder().decode(Encryption.self, from: Data($0.contentJson.utf8)) }?.algorithm
        return GroupSuccessor(maker: maker, old: old, handover: handover, isEncrypted: algorithm == "m.megolm.v1.aes-sha2",
                              isGroup: SharedRoomMarker.group.matches(name: info.rawName, topic: info.topic))
    }

    func allowMove(by heir: String, handover: UUID, until: Date, in id: String) async throws {
        try await sayMove(["id": handover.uuidString, "heir": MatrixTaskRooms.userID(heir), "expires": Int(until.timeIntervalSince1970 * 1000)], in: id)
    }

    func endMove(in id: String) async throws { try await sayMove([:], in: id) }

    private func sayMove(_ content: [String: Any], in id: String) async throws {
        let service = try await groupRooms.service()
        do {
            _ = try await roomState(Self.handoverType, in: id, service: service, writing: try JSONSerialization.data(withJSONObject: content))
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    var deviceID: String? { get async { try? await groupRooms.service().client.deviceId() } }

    func successors(of old: Set<String>) async throws -> [String: [String]] {
        let service = try await groupRooms.service()
        var found: [String: [String]] = [:]
        for room in service.client.rooms() where room.membership() == .joined {
            guard let from = room.predecessorRoom()?.roomId, old.contains(from),
                  try await room.roomInfo().creators == [service.userID] else { continue }
            found[from, default: []].append(room.id())
        }
        return found.mapValues { $0.sorted() }
    }

    func bringAlong(_ username: String, to id: String) async throws -> GroupBringAlong {
        let service = try await groupRooms.service()
        guard let url = MatrixMessagesService.clientURL(path: "/rooms/\(id)/invite") else { throw SharedRoomError.notAllowed }
        do {
            var request = try MatrixMessagesService.freshRead(url, client: service.client)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["user_id": MatrixTaskRooms.userID(username)])
            let (_, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200:
                await MatrixTaskRooms.memberArrived(MatrixTaskRooms.userID(username), in: try await room(id))
                return .invited
            case 403: return .refused
            case 429: return .later
            default: throw SharedRoomError.failed("That didn't go through. Try again.")
            }
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func invite(_ username: String, level: Int, to id: String) async throws {
        let service = try await groupRooms.service()
        let person = MatrixTaskRooms.userID(username)
        guard person != service.userID else { return }
        do {
            try await groupRooms.requireAccount(username, service: service)
            let room = try await room(id)
            guard try await MatrixTaskRooms.powerLevelsArrived(in: room) else { throw MatrixTaskRooms.settingsNotHere }
            // The level is set before the invite, and never above Admin: there is one owner.
            guard let levels = try await room.roomInfo().powerLevels else { throw MatrixTaskRooms.settingsNotHere }
            if levels.canOwnUserSendState(stateEvent: .roomPowerLevels) {
                try await room.updatePowerLevelsForUsers(updates: [UserPowerLevelUpdate(userId: person, powerLevel: Int64(min(level, GroupRole.admin.rawValue)))])
            } else {
                let held = levels.userPowerLevels()[person] ?? levels.values().usersDefault
                guard held <= Int64(level) else { throw SharedRoomError.notAllowed }
            }
            try await room.inviteUserById(userId: person)
            await MatrixTaskRooms.memberArrived(person, in: room)
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func setLevel(_ level: Int, for username: String, in id: String) async throws {
        do {
            let room = try await room(id)
            guard try await MatrixTaskRooms.powerLevelsArrived(in: room) else { throw MatrixTaskRooms.settingsNotHere }
            let info = try await room.roomInfo()
            let target = MatrixTaskRooms.userID(username)
            // A creator can't be named in power levels (room version 12), and the owner isn't handed over here.
            guard !(info.creators ?? []).contains(target) else { throw SharedRoomError.notAllowed }
            try await room.updatePowerLevelsForUsers(updates: [UserPowerLevelUpdate(userId: target, powerLevel: Int64(min(level, GroupRole.admin.rawValue)))])
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func power(of id: String) async throws -> GroupRoomPower {
        let service = try await groupRooms.service()
        do {
            let state = try await fetchRoomState(id, service: service)
            guard let event = state.first(where: { $0.type == "m.room.power_levels" && ($0.state_key ?? "") == "" }) else {
                throw SharedRoomError.notAllowed
            }
            return GroupRoomPower(members: try await freshMembers(of: id, service: service, state: state).0,
                                  rules: makePowerSettings(from: event.content, sender: MatrixTaskRooms.handle(event.sender) ?? ""))
        } catch let error as SharedRoomError {
            throw error
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func change(_ change: RoomLevelChange, in id: String) async throws {
        let service = try await groupRooms.service()
        do {
            let create = try await fetchRoomState(id, service: service).first { $0.type == "m.room.create" && ($0.state_key ?? "") == "" }
            guard let create else { throw SharedRoomError.notAllowed }
            let creators = Set([create.sender] + (create.content.additional_creators ?? []))
            let current = try await roomState("m.room.power_levels", in: id, service: service)
            let next = try change.applied(to: current, creators: creators, userID: MatrixTaskRooms.userID)
            _ = try await roomState("m.room.power_levels", in: id, service: service, writing: next)
        } catch let error as SharedRoomError {
            throw error
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func inviteOnly(_ username: String, to id: String) async throws {
        let service = try await groupRooms.service()
        let person = MatrixTaskRooms.userID(username)
        guard person != service.userID else { return }
        do {
            try await groupRooms.requireAccount(username, service: service)
            let room = try await room(id)
            try await room.inviteUserById(userId: person)
            await MatrixTaskRooms.memberArrived(person, in: room)
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func remove(_ username: String, from id: String) async throws {
        try await groupRooms.remove(username, from: id)
    }

    func accept(_ id: String) async throws {
        try await groupRooms.accept(id)
    }

    func leave(_ id: String) async throws {
        try await groupRooms.leave(id)
    }

    func lockChannel(_ id: String) async throws {
        let service = try await groupRooms.service()
        let info = try await room(id).roomInfo()
        guard info.creators == [service.userID] else { throw SharedRoomError.notAllowed }

        func state(_ type: String, writing body: Data? = nil) async throws -> Data {
            try await roomState(type, in: id, service: service, writing: body)
        }

        let inviteOnly = Data(#"{"join_rule":"invite"}"#.utf8)
        _ = try await state("m.room.join_rules", writing: inviteOnly)
        let current = try await state("m.room.power_levels")
        _ = try await state("m.room.power_levels", writing: ChannelLock.powerLevels(current))
        // Close any join-rule change made while the power update was in flight.
        _ = try await state("m.room.join_rules", writing: inviteOnly)
    }

    /// Reads or writes one state event whole, keeping everything in it this app doesn't know about.
    private func roomState(_ type: String, in id: String, service: MatrixMessagesService, writing body: Data? = nil) async throws -> Data {
        guard let url = MatrixMessagesService.clientURL(path: "/rooms/\(id)/state/\(type)/") else {
            throw SharedRoomError.notAllowed
        }
        var request = try MatrixMessagesService.freshRead(url, client: service.client)
        if let body {
            request.httpMethod = "PUT"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SharedRoomError.notAllowed }
        return data
    }

    func forget(_ id: String) async throws {
        // Copies and alerts go even if the server can't be told to forget it yet.
        messages.forgetManagedChat(id)
        await MessagesNotifications.clearAlerts(room: id)
        try await room(id).forget()
    }

    // The SDK member cache may lag a kick or omit a recent invite.
    func channelOccupants(_ id: String) async throws -> Set<String> {
        let service = try await groupRooms.service()
        do {
            return Set(try await fetchMembersChunk(id, service: service).map(\.handle))
        } catch let error as SharedRoomError {
            throw error
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    private struct RawMemberEvent: Decodable {
        struct Content: Decodable { let membership: String }
        let state_key: String
        let content: Content
    }

    private struct RawMembersResponse: Decodable {
        let chunk: [RawMemberEvent]
    }

    private struct RawStateEvent: Decodable {
        var event_id: String?
        var type: String
        var sender: String
        var state_key: String?
        var content: DocHistoryPage.Event.Content
    }

    private func fetchMembersChunk(_ id: String, service: MatrixMessagesService) async throws -> [(handle: String, userID: String, isInvited: Bool)] {
        guard let url = MatrixMessagesService.clientURL(path: "/rooms/\(id)/members") else {
            throw SharedRoomError.notAllowed
        }
        let request = try MatrixMessagesService.freshRead(url, client: service.client)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SharedRoomError.notAllowed }
        var members: [(handle: String, userID: String, isInvited: Bool)] = []
        for event in try JSONDecoder().decode(RawMembersResponse.self, from: data).chunk {
            switch event.content.membership {
            case "leave", "ban", "knock": continue
            case "join", "invite":
                guard let name = MatrixTaskRooms.handle(event.state_key) else { throw SharedRoomError.notAllowed }
                members.append((handle: name, userID: event.state_key, isInvited: event.content.membership == "invite"))
            default: throw SharedRoomError.notAllowed
            }
        }
        return members
    }

    private func fetchRoomState(_ id: String, service: MatrixMessagesService) async throws -> [RawStateEvent] {
        guard let url = MatrixMessagesService.clientURL(path: "/rooms/\(id)/state") else {
            throw SharedRoomError.notAllowed
        }
        let request = try MatrixMessagesService.freshRead(url, client: service.client)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if [401, 403, 404].contains(http.statusCode) { throw SharedRoomError.notAllowed }
        guard http.statusCode == 200 else { throw SharedRoomError.failed("This doc couldn't load. Try again.") }
        return try JSONDecoder().decode([RawStateEvent].self, from: data)
    }

    private func freshMembers(
        of id: String,
        service: MatrixMessagesService,
        state: [RawStateEvent]? = nil,
        info: RoomInfo? = nil
    ) async throws -> ([SharedRoomMember], [String]) {
        let rawMembers = try await fetchMembersChunk(id, service: service)
        let roomState: [RawStateEvent]
        if let state {
            roomState = state
        } else {
            roomState = try await fetchRoomState(id, service: service)
        }
        let roomInfo: RoomInfo? = if let info { info } else { try? await room(id).roomInfo() }
        guard let powerEvent = roomState.first(where: { $0.type == "m.room.power_levels" && ($0.state_key ?? "") == "" }) else {
            throw SharedRoomError.notAllowed
        }
        let powerUsers = powerEvent.content.users ?? [:]
        let usersDefault = powerEvent.content.users_default ?? 0
        var creatorIDs = Set(roomInfo?.creators ?? [])
        if let createEvent = roomState.first(where: { $0.type == "m.room.create" && ($0.state_key ?? "") == "" }),
           createEvent.content.room_version == "12" {
            creatorIDs.insert(createEvent.sender)
            creatorIDs.formUnion(createEvent.content.additional_creators ?? [])
        }
        var result: [SharedRoomMember] = []
        var creators: [String] = []
        for entry in rawMembers {
            let isCreator = creatorIDs.contains(entry.userID)
            if isCreator { creators.append(entry.handle) }
            let level = isCreator ? GroupRole.owner.rawValue : (powerUsers[entry.userID] ?? usersDefault)
            result.append(SharedRoomMember(username: entry.handle, level: level, isInvited: entry.isInvited))
        }
        return (result.sorted { $0.username < $1.username }, creators)
    }

    func membership(in id: String) -> GroupMembership? {
        _ = messages.sharedContentRevision
        guard let service = messages.connectedService as? MatrixMessagesService,
              let room = try? service.client.getRoom(roomId: id) else { return nil }
        switch room.membership() {
        case .joined: return .joined
        case .invited: return .invited
        default: return .left
        }
    }

    func membershipChange(in id: String) async -> GroupMembershipChange? {
        guard let service = messages.connectedService as? MatrixMessagesService,
              let room = try? service.client.getRoom(roomId: id),
              room.membership() == .left || room.membership() == .banned,
              let event = try? await room.stateEvents(eventType: .roomMember)
                .first(where: { $0.stateKey == service.userID }),
              let eventID = event.eventId, !event.sender.isEmpty else { return nil }
        if event.sender == service.userID { return .ownLeave }
        // State summaries omit unsigned.prev_content. Verify the full event before showing a card.
        guard let url = MatrixMessagesService.clientURL(path: "/rooms/\(id)/event/\(eventID)"),
              let request = try? MatrixMessagesService.freshRead(url, client: service.client),
              let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let current = try? await room.stateEvents(eventType: .roomMember)
                .first(where: { $0.stateKey == service.userID }),
              current.eventId == eventID else { return nil }
        let membership: String
        switch room.membership() {
        case .left: membership = "leave"
        case .banned: membership = "ban"
        default: return nil
        }
        return .departure(from: data, room: id, user: service.userID, eventID: eventID,
                          sender: event.sender, membership: membership)
    }

    func channelInvites() async throws -> [SharedRoomInvite] { try await channelRooms.invites() }

    func docInvites() async throws -> [SharedRoomInvite] { try await docRooms.invites() }

    func inviter(of id: String) async -> String? {
        guard let room = try? await room(id), let info = try? await room.roomInfo() else { return nil }
        return info.inviter.flatMap { MatrixTaskRooms.handle($0.userId) }
    }

    func isChannelRoom(_ id: String) async -> Bool? {
        guard let room = try? await room(id), let info = try? await room.roomInfo() else { return nil }
        return SharedRoomMarker.groupChannel.matches(name: info.rawName, topic: info.topic)
    }

    func isDocRoom(_ id: String) async -> Bool? {
        guard let room = try? await room(id), let info = try? await room.roomInfo() else { return nil }
        return SharedRoomMarker.groupDoc.matches(name: info.rawName, topic: info.topic)
    }

    func members(of id: String) async throws -> [SharedRoomMember] {
        do { return try await MatrixTaskRooms.members(of: room(id)).0 } catch { throw MatrixTaskRooms.translate(error) }
    }

    func freshMembers(of id: String) async throws -> [SharedRoomMember] {
        let service = try await groupRooms.service()
        do {
            return try await freshMembers(of: id, service: service).0
        } catch let error as SharedRoomError {
            throw error
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func history(of id: String) async throws -> SharedRoomHistory {
        if await isDocRoom(id) == true {
            return try await docHistory(of: id, requireFresh: false)
        }
        return try await groupRooms.history(of: id)
    }

    func historyForAccessCheck(of id: String) async throws -> SharedRoomHistory {
        if await isDocRoom(id) == true {
            return try await docHistory(of: id, requireFresh: true)
        }
        let service = try await groupRooms.service()
        let base = try await groupRooms.historyForAccessCheck(of: id)
        do {
            let info = try? await room(id).roomInfo()
            let (members, freshCreators) = try await freshMembers(of: id, service: service, info: info)
            let listed = (info?.creators ?? []).compactMap { MatrixTaskRooms.handle($0) }
            let fallback = Array((base.openingCreators ?? [:]).keys)
            let creators = !listed.isEmpty ? listed : (!freshCreators.isEmpty ? freshCreators : fallback)
            let timeline = base.events.dropFirst(base.openingCreators == nil ? 0 : 1)
            return SharedRoomHistory.reading(
                timeline: Array(timeline),
                creators: creators,
                members: members,
                reachedStart: base.reachedStart,
                isEncrypted: base.isEncrypted,
                messageTypes: base.messageTypes,
                powerSettingsHistory: base.powerSettingsHistory,
                touchedPinnedState: base.touchedPinnedState,
                removals: base.removals
            )
        } catch let error as SharedRoomError {
            throw error
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func publicationHistory(of id: String) async throws -> SharedRoomHistory {
        if await isDocRoom(id) == true {
            return try await docHistory(of: id, requireFresh: true)
        }
        return try await groupRooms.publicationHistory(of: id)
    }

    func post(_ body: String, to id: String) async throws {
        try await groupRooms.post(body, to: id)
    }

    func post(_ body: String, msgtype: String, to id: String) async throws {
        let service = try await groupRooms.service()
        let room = try await room(id)
        guard await room.isEncrypted() else { throw SharedRoomError.notEncrypted }
        await service.client.encryption().waitForE2eeInitializationTasks()
        let content: [String: String] = ["msgtype": msgtype, "body": body]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
        do {
            _ = try await room.sendRaw(eventType: "m.room.message", content: json)
        } catch {
            // With the store closed under it, it may have been sent and only not written down.
            if (MatrixMessagesService.translate(error) as? MessagesError) == .offline || !service.isOpen {
                throw SharedRoomError.deliveryUnknown
            }
            throw MatrixTaskRooms.translate(error)
        }
    }

    func rotateSession(in id: String) async throws {
        do {
            let service = try await groupRooms.service()
            await service.client.encryption().waitForE2eeInitializationTasks()
            let room = try await room(id)
            try await room.discardRoomKey()
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    private struct DocHistoryPage: Decodable {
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
                var users_default: Int?
                var events_default: Int?
                var state_default: Int?
                var invite: Int?
                var kick: Int?
                var ban: Int?
                var redact: Int?
                var events: [String: Int]?
                var join_rule: String?
                var history_visibility: String?
                var name: String?
                var topic: String?
                var algorithm: String?
                var guest_access: String?
                var room_version: String?
                var additional_creators: [String]?
                var ciphertext: String?
                var relation: Relation?

                struct Relation: Decodable {}

                enum CodingKeys: String, CodingKey {
                    case users, users_default, events_default, state_default
                    case invite, kick, ban, redact, events
                    case join_rule, history_visibility, name, topic
                    case algorithm, guest_access, room_version, additional_creators
                    case ciphertext
                    case relation = "m.relates_to"
                }
            }
        }
    }

    private func makePowerSettings(from content: DocHistoryPage.Event.Content, sender: String) -> RoomPowerSettings {
        let users = (content.users ?? [:]).reduce(into: [String: Int]()) { acc, entry in
            if let handle = MatrixTaskRooms.handle(entry.key) { acc[handle] = entry.value }
        }
        return RoomPowerSettings(
            usersDefault: content.users_default ?? 0,
            eventsDefault: content.events_default ?? 0,
            stateDefault: content.state_default ?? 0,
            invite: content.invite ?? 0,
            kick: content.kick ?? 0,
            ban: content.ban ?? 0,
            redact: content.redact ?? 0,
            users: users,
            events: content.events ?? [:],
            sender: sender
        )
    }

    private func docHistory(of id: String, requireFresh: Bool) async throws -> SharedRoomHistory {
        let service = try await groupRooms.service()
        do {
            if requireFresh {
                guard try await MatrixMessagesService.isJoined(id, client: service.client) else {
                    throw SharedRoomError.notAllowed
                }
            }
            let room = try await room(id)
            guard room.membership() == .joined else { throw SharedRoomError.notAllowed }
            guard await room.isEncrypted() else { throw SharedRoomError.notEncrypted }
            await service.client.encryption().waitForE2eeInitializationTasks()
            let info = try await room.roomInfo()
            if requireFresh, !SharedRoomMarker.groupDoc.matches(name: info.rawName, topic: info.topic) {
                throw SharedRoomError.notAllowed
            }
            let roomState = try await fetchRoomState(id, service: service)
            let (members, freshCreators) = try await freshMembers(of: id, service: service, state: roomState, info: info)
            let listed = (info.creators ?? []).compactMap { MatrixTaskRooms.handle($0) }
            let creators = listed.isEmpty ? freshCreators : listed

            var url = URLComponents(string: MatrixMessagesService.homeserver)
            url?.path = "/_matrix/client/v3/rooms/\(id)/messages"
            var cursor: String?
            var seenCursors = Set<String>()
            var seenEvents = Set<String>()
            var events: [SharedRoomEvent] = []
            var messageTypes: [String: String] = [:]
            var powerSettingsHistory: [RoomPowerSettings] = []
            var joinRulesCount = 0
            var historyVisibilityCount = 0
            var nameCount = 0
            var topicCount = 0
            var encryptionCount = 0
            var guestAccessCount = 0
            var touchedPinnedState = false
            var reachedStart = false
            let acceptedMsgTypes: Set<String> = [
                SharedRoomMarker.group.messageType,
                SharedRoomMarker.groupDoc.messageType,
                SharedRoomMarker.groupDocComment,
            ]

            var statePowerEventID: String?
            var statePowerSettings: RoomPowerSettings?
            var hasJoinRules = false
            var hasName = false
            var hasEncryption = false
            for stateEvent in roomState {
                switch (stateEvent.type, stateEvent.state_key ?? "") {
                case ("m.room.power_levels", ""):
                    if let sender = MatrixTaskRooms.handle(stateEvent.sender) {
                        statePowerEventID = stateEvent.event_id
                        statePowerSettings = makePowerSettings(from: stateEvent.content, sender: sender)
                    } else {
                        touchedPinnedState = true
                    }
                case ("m.room.join_rules", ""):
                    hasJoinRules = true
                    if stateEvent.content.join_rule != "invite" { touchedPinnedState = true }
                case ("m.room.history_visibility", ""):
                    if stateEvent.content.history_visibility != "shared" && stateEvent.content.history_visibility != "invited" {
                        touchedPinnedState = true
                    }
                case ("m.room.name", ""):
                    hasName = true
                    if stateEvent.content.name != SharedRoomMarker.groupDoc.name { touchedPinnedState = true }
                case ("m.room.topic", ""):
                    if stateEvent.content.topic != SharedRoomMarker.groupDoc.topic { touchedPinnedState = true }
                case ("m.room.encryption", ""):
                    hasEncryption = true
                    if stateEvent.content.algorithm != "m.megolm.v1.aes-sha2" { touchedPinnedState = true }
                case ("m.room.tombstone", _), ("m.room.server_acl", _):
                    touchedPinnedState = true
                default:
                    break
                }
            }
            if !hasJoinRules || !hasName || !hasEncryption || statePowerSettings == nil {
                touchedPinnedState = true
            }

            for _ in 0..<40 {
                try Task.checkCancellation()
                var query = [
                    URLQueryItem(name: "dir", value: "b"),
                    URLQueryItem(name: "limit", value: "200"),
                    URLQueryItem(name: "filter", value: #"{"types":["m.room.encrypted","m.room.power_levels","m.room.join_rules","m.room.history_visibility","m.room.name","m.room.topic","m.room.encryption","m.room.tombstone","m.room.guest_access","m.room.server_acl"]}"#),
                ]
                if let cursor { query.append(URLQueryItem(name: "from", value: cursor)) }
                url?.queryItems = query
                guard let pageURL = url?.url else { throw SharedRoomError.failed("This doc couldn't load. Try again.") }
                let (data, response) = try await URLSession.shared.data(for: MatrixMessagesService.freshRead(pageURL, client: service.client))
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if [401, 403, 404].contains(http.statusCode) { throw SharedRoomError.notAllowed }
                guard http.statusCode == 200 else { throw SharedRoomError.failed("This doc couldn't load. Try again.") }
                let page = try JSONDecoder().decode(DocHistoryPage.self, from: data)
                for item in page.chunk where seenEvents.insert(item.event_id).inserted {
                    guard item.unsigned?.redacted_because == nil, let sender = MatrixTaskRooms.handle(item.sender) else { continue }
                    switch (item.type, item.state_key) {
                    case ("m.room.power_levels", ""):
                        let settings = makePowerSettings(from: item.content, sender: sender)
                        events.append(.roles(settings.users))
                        powerSettingsHistory.append(settings)
                    case ("m.room.join_rules", ""):
                        joinRulesCount += 1
                        if item.content.join_rule != "invite" { touchedPinnedState = true }
                    case ("m.room.history_visibility", ""):
                        historyVisibilityCount += 1
                        if item.content.history_visibility != "shared" && item.content.history_visibility != "invited" {
                            touchedPinnedState = true
                        }
                    case ("m.room.name", ""):
                        nameCount += 1
                        if item.content.name != SharedRoomMarker.groupDoc.name { touchedPinnedState = true }
                    case ("m.room.topic", ""):
                        topicCount += 1
                        if item.content.topic != SharedRoomMarker.groupDoc.topic { touchedPinnedState = true }
                    case ("m.room.encryption", ""):
                        encryptionCount += 1
                        if item.content.algorithm != "m.megolm.v1.aes-sha2" { touchedPinnedState = true }
                    case ("m.room.guest_access", ""):
                        guestAccessCount += 1
                    case ("m.room.tombstone", _), ("m.room.server_acl", _):
                        touchedPinnedState = true
                    case ("m.room.encrypted", nil) where item.content.ciphertext?.isEmpty == false && item.content.relation == nil:
                        try Task.checkCancellation()
                        let date = Date(timeIntervalSince1970: Double(item.origin_server_ts) / 1000)
                        if let known = service.sharedPosts.post(item.event_id, in: id, from: item.sender) {
                            if let type = known.type, acceptedMsgTypes.contains(type) {
                                messageTypes[item.event_id] = type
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
                        case .messageLike(.roomMessage(.other(let type, let body), _)):
                            service.sharedPosts.keep(.init(sender: item.sender, type: type, body: body), event: item.event_id, in: id)
                            guard acceptedMsgTypes.contains(type) else { continue }
                            messageTypes[item.event_id] = type
                            events.append(.post(id: item.event_id, sender: sender, date: date, body: body))
                        case .messageLike(.roomEncrypted):
                            events.append(.unreadable(id: item.event_id, sender: sender, date: date))
                        default:
                            break
                        }
                    default:
                        break
                    }
                }
                guard let next = page.end else {
                    reachedStart = true
                    break
                }
                guard seenCursors.insert(next).inserted else { break }
                cursor = next
            }

            if joinRulesCount > 1 || historyVisibilityCount > 1 || nameCount > 1 || topicCount > 1 || encryptionCount > 1 || guestAccessCount > 1 {
                touchedPinnedState = true
            }
            if info.rawName != SharedRoomMarker.groupDoc.name || info.topic != SharedRoomMarker.groupDoc.topic {
                touchedPinnedState = true
            }
            var orderedPowerSettings = Array(powerSettingsHistory.reversed())
            if let statePowerSettings,
               orderedPowerSettings.isEmpty || (statePowerEventID.map { !seenEvents.contains($0) } ?? true) {
                orderedPowerSettings.append(statePowerSettings)
            }
            if requireFresh {
                guard room.membership() == .joined,
                      try await MatrixMessagesService.isJoined(id, client: service.client) else {
                    throw SharedRoomError.notAllowed
                }
            }
            return SharedRoomHistory.reading(
                timeline: events.reversed(), creators: creators, members: members, reachedStart: reachedStart,
                messageTypes: messageTypes, powerSettingsHistory: orderedPowerSettings,
                touchedPinnedState: touchedPinnedState
            )
        } catch let error as SharedRoomError {
            throw error
        } catch {
            throw MatrixTaskRooms.translate(error)
        }
    }

    func redact(_ event: String, in id: String) async throws {
        try await room(id).redact(eventId: event, reason: nil)
    }

    /// How many of a channel's newest `unread` posts from others only keep the group in step. Read from the room's
    /// history, because the live timeline leaves out post types it doesn't know. One that can't be opened counts as unread.
    private static func hiddenUnread(in room: Room, unread: Int, service: MatrixMessagesService) async throws -> Int {
        struct Page: Decodable {
            struct Event: Decodable { let event_id: String; let sender: String; let content: Content; let unsigned: Unsigned? }
            struct Content: Decodable {
                let ciphertext: String?
                let relation: Relation?
                enum CodingKeys: String, CodingKey { case ciphertext, relation = "m.relates_to" }
            }
            struct Relation: Decodable { let rel_type: String? }
            struct Unsigned: Decodable { let redacted_because: Redaction? }
            struct Redaction: Decodable {}
            let chunk: [Event]
        }
        let id = room.id()
        guard let base = MatrixMessagesService.clientURL(path: "/rooms/\(id)/messages"),
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return 0 }
        parts.queryItems = [
            URLQueryItem(name: "dir", value: "b"), URLQueryItem(name: "limit", value: "100"),
            URLQueryItem(name: "filter", value: #"{"types":["m.room.encrypted"]}"#),
        ]
        guard let url = parts.url else { return 0 }
        let (data, response) = try await URLSession.shared.data(for: MatrixMessagesService.freshRead(url, client: service.client))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return 0 }
        let theirs = try JSONDecoder().decode(Page.self, from: data).chunk.filter {
            $0.sender != service.userID && $0.content.ciphertext?.isEmpty == false && $0.unsigned?.redacted_because == nil
                && $0.content.relation?.rel_type != "m.replace"
        }
        var hidden = 0
        for item in theirs.prefix(unread) {
            var post = service.sharedPosts.post(item.event_id, in: id, from: item.sender).map { (type: $0.type, body: $0.body) }
            if post == nil, let event = try? await room.loadOrFetchEvent(eventId: item.event_id), event.senderId() == item.sender,
               case .messageLike(.roomMessage(.other(let type, let body), _))? = try? event.content() {
                service.sharedPosts.keep(.init(sender: item.sender, type: type, body: body), event: item.event_id, in: id)
                post = (type, body)
            }
            if let type = post?.type, let body = post?.body, ChannelPins.isControl(type) || SharedRoomMarker.isBackground(type: type, body: body) {
                hidden += 1
            }
        }
        return hidden
    }

    func unreadCounts(_ ids: [String]) async -> [String: Int] {
        var counts: [String: Int] = [:]
        for id in ids {
            guard let room = try? await room(id), let info = try? await room.roomInfo() else { continue }
            var unread = Int(info.numUnreadMessages)
            // Inviting someone posts to every channel, and that's nothing to read.
            if unread > 0, let service = try? await groupRooms.service() {
                unread -= (try? await Self.hiddenUnread(in: room, unread: unread, service: service)) ?? 0
            }
            counts[id] = max(unread, 0) + (info.isMarkedUnread ? 1 : 0)
        }
        return counts
    }

    var inviteAccessToken: String? {
        get async {
            guard let service = try? await groupRooms.service() else { return nil }
            return try? service.client.session().accessToken
        }
    }

    func inviteViaLink(_ mxid: String, to id: String, receipt: String, linkId: String, requestId: String) async throws -> String {
        let service = try await groupRooms.service()
        guard mxid != service.userID else { throw SharedRoomError.notAllowed }
        let room = try await room(id)
        guard await room.isEncrypted() else { throw SharedRoomError.notAllowed }
        guard let url = MatrixMessagesService.clientURL(path: "/rooms/\(id)/invite") else {
            throw SharedRoomError.notAllowed
        }
        var request = try MatrixMessagesService.freshRead(url, client: service.client)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(receipt, forHTTPHeaderField: "X-Group-Invite-Receipt")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["user_id": mxid])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw SharedRoomError.unavailable("Try again when you’re online.")
        }
        guard status == 200 else {
            throw status == 403 ? SharedRoomError.notAllowed : SharedRoomError.failed("Couldn't send that invite.")
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let eventId = json["event_id"] as? String, eventId.hasPrefix("$") {
            return eventId
        }
        if let state = try? await roomMemberState(for: mxid, in: id),
           state.membership == "invite", let eventId = state.eventId, eventId.hasPrefix("$") {
            return eventId
        }
        throw SharedRoomError.failed("Invite sent without a server event ID.")
    }

    func lastMembershipEvent(of username: String, in id: String) async throws -> String? {
        try await roomMemberState(for: MatrixTaskRooms.userID(username), in: id)?.eventId
    }

    func roomMemberState(for mxid: String, in id: String) async throws -> GroupRoomMemberState? {
        let service = try await groupRooms.service()
        guard let url = MatrixMessagesService.clientURL(path: "/rooms/\(id)/state") else {
            throw SharedRoomError.notAllowed
        }
        let request = try MatrixMessagesService.freshRead(url, client: service.client)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw SharedRoomError.unavailable("Try again when you’re online.")
        }
        if status == 403 || status == 404 { return nil }
        guard status == 200 else {
            throw SharedRoomError.failed("Couldn't read group membership.")
        }
        guard let events = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw SharedRoomError.notAllowed
        }
        var creators = Set<String>()
        var usersDefault = 0
        var userLevels: [String: Int] = [:]
        var membership: String?
        var memberSender: String?
        var memberEventId: String?, previousEventId: String?, previousMembership: String?

        for event in events {
            guard let type = event["type"] as? String else { continue }
            let stateKey = event["state_key"] as? String ?? ""
            let content = event["content"] as? [String: Any] ?? [:]
            switch (type, stateKey) {
            case ("m.room.create", ""):
                if let sender = event["sender"] as? String { creators.insert(sender) }
                if let extra = content["additional_creators"] as? [String] {
                    creators.formUnion(extra)
                }
            case ("m.room.power_levels", ""):
                if let def = content["users_default"] as? NSNumber { usersDefault = def.intValue }
                if let users = content["users"] as? [String: NSNumber] {
                    userLevels = users.mapValues(\.intValue)
                }
            case ("m.room.member", mxid):
                membership = content["membership"] as? String
                memberSender = event["sender"] as? String
                memberEventId = event["event_id"] as? String
                let unsigned = event["unsigned"] as? [String: Any]
                previousEventId = unsigned?["replaces_state"] as? String
                previousMembership = (unsigned?["prev_content"] as? [String: Any])?["membership"] as? String
            default:
                break
            }
        }
        let level = creators.contains(mxid) ? GroupRole.owner.rawValue : (userLevels[mxid] ?? usersDefault)
        guard let membership else {
            if level == 0 { return nil }
            return GroupRoomMemberState(membership: "leave", sender: nil, eventId: nil, powerLevel: level)
        }
        return GroupRoomMemberState(
            membership: membership,
            sender: memberSender,
            eventId: memberEventId,
            powerLevel: level,
            previousEventId: previousEventId,
            previousMembership: previousMembership
        )
    }

    func isGroupInvite(for invite: SharedRoomInvite) async -> Bool {
        guard let service = try? await groupRooms.service(),
              let room = try? service.client.getRoom(roomId: invite.room),
              room.membership() == .invited,
              let info = try? await room.roomInfo(),
              SharedRoomMarker.group.matches(name: info.rawName, topic: info.topic),
              let sender = info.inviter.flatMap({ MatrixTaskRooms.handle($0.userId) }),
              !sender.isEmpty, sender == invite.inviter else {
            return false
        }
        return true
    }

    func isRoomEncrypted(_ id: String) async -> Bool {
        guard let room = try? await room(id) else { return false }
        return await room.isEncrypted()
    }

    func uploadEncryptedBlob(_ file: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let service = try await groupRooms.service()
        let token = try service.client.session().accessToken
        guard let url = URL(string: "\(MatrixMessagesService.homeserver)/_matrix/media/v3/upload?filename=\(UUID().uuidString.lowercased()).bin") else {
            throw SharedRoomError.failed("Couldn’t upload file.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        let delegate = UploadProgressDelegate(progress: progress)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.upload(for: request, fromFile: file, delegate: delegate)
        if let status = (response as? HTTPURLResponse)?.statusCode, status == 429 || status >= 500 {
            let busy = "Totality’s server is busy. Try again in a moment."
            if status == 429 {
                let asked = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                    ?? ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["retry_after_ms"] as? Double).map { $0 / 1000 }
                try await Task.sleep(for: .seconds(min(60, max(1, asked ?? 5))))
            }
            // Not a lost connection: whoever is sending counts these, so one file can't hold up the rest for good.
            throw SharedRoomError.failed(busy)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contentURI = json["content_uri"] as? String,
              contentURI.hasPrefix("mxc://\(MatrixMessagesService.serverName)/") else {
            throw SharedRoomError.failed("Couldn’t upload file.")
        }
        progress(1)
        return contentURI
    }

    func downloadEncryptedBlob(from location: String) async throws -> Data {
        let service = try await groupRooms.service()
        return try await service.groupPhoto(location)
    }

    private var privateCache: [String: (Date, [SharedRoomEvent])] = [:]

    func privateEvents(in group: TotalityGroups.Group) async -> [SharedRoomEvent] {
        guard let service = try? await groupRooms.service() else { return [] }
        var posts: [(Date, SharedRoomEvent)] = []
        let members = Set(group.members.filter { !$0.isInvited }.map { $0.username.lowercased() })
        for chat in messages.chats where !chat.isChannel {
            guard !Task.isCancelled, messages.connectedService === service else { return [] }
            if let other = chat.otherPerson, !members.contains(MessagesUsername.display(other).lowercased()) { continue }
            guard let room = try? service.client.getRoom(roomId: chat.id), room.membership() == .joined,
                  await room.isEncrypted() else { continue }
            if privateCache[chat.id]?.0 != chat.lastActivity || privateCache[chat.id] == nil {
                if chat.isGroup {
                    guard let (participants, _) = try? await MatrixTaskRooms.members(of: room),
                          participants.contains(where: {
                              $0.username.lowercased() != MessagesUsername.display(service.userID).lowercased()
                                  && members.contains($0.username.lowercased())
                          }) else { continue }
                }
                let previous = privateCache[chat.id]
                guard let (events, _, _) = try? await groupRooms.encryptedHistory(
                    of: room, service: service, privateMessages: true, since: previous?.0
                ) else { continue }
                let older = previous?.1.filter { event in
                    guard case .post(_, _, let date, _) = event, let previous else { return false }
                    return date < previous.0
                } ?? []
                let combined = older + events
                let unreadable = events.contains { event in
                    if case .unreadable = event { return true }
                    return false
                }
                if let date = chat.lastActivity, !unreadable {
                    privateCache[chat.id] = (date, combined)
                } else {
                    privateCache[chat.id] = (.distantPast, combined)
                }
            }
            for event in privateCache[chat.id]?.1 ?? [] {
                guard case let .post(id, sender, date, text) = event,
                      let body = PrivatePost.post(in: text, group: group.room) else { continue }
                posts.append((date, .post(id: id, sender: sender, date: date, body: body)))
            }
        }
        return posts.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func sendPrivateMessage(_ text: String, to recipients: [String], title: String?) async throws {
        let service = try await groupRooms.service()
        let own = MessagesUsername.display(service.userID).lowercased()
        let targets = Array(Set(recipients.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
                .lowercased()
        }))
        .filter { !$0.isEmpty && $0 != own }
        .sorted()
        guard !targets.isEmpty else {
            throw SharedRoomError.failed("Choose at least one recipient.")
        }
        let chatID: String?
        if targets.count == 1 {
            chatID = await messages.startChat(with: targets[0])
        } else {
            // Never put private content (such as a meeting title) into an unencrypted Matrix room name.
            chatID = await messages.startGroup(with: targets.joined(separator: ", "), name: "")
        }
        guard let chatID else {
            throw SharedRoomError.failed(messages.notice ?? "That private chat couldn’t be started.")
        }
        guard messages.connectedService === service,
              let room = try service.client.getRoom(roomId: chatID), await room.isEncrypted() else {
            throw SharedRoomError.notAllowed
        }
        let participants = try await fetchMembersChunk(chatID, service: service)
        guard messages.connectedService === service, Set(participants.map { $0.handle.lowercased() }) == Set(targets + [own]) else {
            throw SharedRoomError.notAllowed
        }
        try await post(text, msgtype: "m.text", to: chatID)
    }
}

private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        let fraction = min(1, max(0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
        progress(fraction)
    }
}
#endif
