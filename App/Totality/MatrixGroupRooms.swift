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
    func scan(channel: String, receive: @escaping @MainActor @Sendable ([TranscriptLine]) async throws -> Void) async throws {
        let service = try await channelRooms.service()
        try await service.scanChannel(channel, receive: receive)
    }

    private let messages: MessagesModel
    /// The shared-room machinery, reused for the group room's encrypted history and posts.
    private let groupRooms: MatrixTaskRooms
    private let channelRooms: MatrixTaskRooms

    init(messages: MessagesModel) {
        self.messages = messages
        groupRooms = MatrixTaskRooms(messages: messages, marker: SharedRoomMarker.group)
        channelRooms = MatrixTaskRooms(messages: messages, marker: SharedRoomMarker.groupChannel)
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
        let marker = kind == .group ? SharedRoomMarker.group : SharedRoomMarker.groupChannel
        do {
            let invitees = people.filter { MatrixTaskRooms.userID($0.key) != service.userID }
            let names = invitees.keys.sorted()
            for name in names { try await groupRooms.requireAccount(name, service: service) }
            // Only admins and the owner invite, remove, redact or change the room; the server enforces it.
            // Everyone asked in gets their level in the first power levels, which the server sets before any
            // invite goes out, so nobody ever holds more than given. The creator isn't listed: in room
            // version 12 they already outrank everyone, and the server refuses levels that name them.
            let manage = Int32(GroupRole.manageLevel)
            let users = Dictionary(invitees.map { (MatrixTaskRooms.userID($0.key), Int32(min($0.value, GroupRole.admin.rawValue))) }, uniquingKeysWith: { first, _ in first })
            let levels = PowerLevels(
                usersDefault: 0, eventsDefault: 0, stateDefault: manage,
                ban: manage, kick: manage, redact: manage, invite: manage,
                notifications: nil, users: users, events: [:]
            )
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

    func invite(_ username: String, level: Int, to id: String) async throws {
        let service = try await groupRooms.service()
        let person = MatrixTaskRooms.userID(username)
        guard person != service.userID else { return }
        do {
            try await groupRooms.requireAccount(username, service: service)
            let room = try await room(id)
            guard try await MatrixTaskRooms.powerLevelsArrived(in: room) else { throw MatrixTaskRooms.settingsNotHere }
            // The level is set before the invite, and never above Admin: there is one owner.
            try await room.updatePowerLevelsForUsers(updates: [UserPowerLevelUpdate(userId: person, powerLevel: Int64(min(level, GroupRole.admin.rawValue)))])
            try await room.inviteUserById(userId: person)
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

        // Preserve the server's full power-level content, including custom event overrides.
        func state(_ type: String, writing body: Data? = nil) async throws -> Data {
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

        let inviteOnly = Data(#"{"join_rule":"invite"}"#.utf8)
        _ = try await state("m.room.join_rules", writing: inviteOnly)
        let current = try await state("m.room.power_levels")
        _ = try await state("m.room.power_levels", writing: ChannelLock.powerLevels(current))
        // Close any join-rule change made while the power update was in flight.
        _ = try await state("m.room.join_rules", writing: inviteOnly)
    }

    func forget(_ id: String) async throws {
        try await room(id).forget()
        messages.forgetManagedChat(id)
    }

    // The SDK member cache may lag a kick or omit a recent invite.
    func channelOccupants(_ id: String) async throws -> Set<String> {
        struct Response: Decodable {
            struct Event: Decodable {
                struct Content: Decodable { let membership: String }
                let state_key: String
                let content: Content
            }
            let chunk: [Event]
        }
        let service = try await groupRooms.service()
        guard let url = MatrixMessagesService.clientURL(path: "/rooms/\(id)/members") else {
            throw SharedRoomError.notAllowed
        }
        let request = try MatrixMessagesService.freshRead(url, client: service.client)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SharedRoomError.notAllowed }
        var names = Set<String>()
        for event in try JSONDecoder().decode(Response.self, from: data).chunk {
            switch event.content.membership {
            case "leave", "ban", "knock": continue
            case "join", "invite":
                guard let name = MatrixTaskRooms.handle(event.state_key) else { throw SharedRoomError.notAllowed }
                names.insert(name)
            default: throw SharedRoomError.notAllowed
            }
        }
        return names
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

    func inviter(of id: String) async -> String? {
        guard let room = try? await room(id), let info = try? await room.roomInfo() else { return nil }
        return info.inviter.flatMap { MatrixTaskRooms.handle($0.userId) }
    }

    func isChannelRoom(_ id: String) async -> Bool? {
        guard let room = try? await room(id), let info = try? await room.roomInfo() else { return nil }
        return SharedRoomMarker.groupChannel.matches(name: info.rawName, topic: info.topic)
    }

    func members(of id: String) async throws -> [SharedRoomMember] {
        do { return try await MatrixTaskRooms.members(of: room(id)).0 } catch { throw MatrixTaskRooms.translate(error) }
    }

    func history(of id: String) async throws -> SharedRoomHistory {
        try await groupRooms.history(of: id)
    }

    func publicationHistory(of id: String) async throws -> SharedRoomHistory {
        try await groupRooms.publicationHistory(of: id)
    }

    func post(_ body: String, to id: String) async throws {
        try await groupRooms.post(body, to: id)
    }

    func redact(_ event: String, in id: String) async throws {
        try await room(id).redact(eventId: event, reason: nil)
    }

    func unreadCounts(_ ids: [String]) async -> [String: Int] {
        var counts: [String: Int] = [:]
        for id in ids {
            guard let room = try? await room(id), let info = try? await room.roomInfo() else { continue }
            counts[id] = Int(info.numUnreadMessages) + (info.isMarkedUnread ? 1 : 0)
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
        var memberEventId: String?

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
            powerLevel: level
        )
    }

    func isValidZeroPowerGroupInvite(for invite: SharedRoomInvite) async -> Bool {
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
}
#endif
