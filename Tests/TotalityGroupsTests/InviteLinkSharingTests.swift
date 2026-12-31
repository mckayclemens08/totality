import CryptoKit
import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// GAP-13: the owner and every admin can copy a link. Its secret goes only through the admins' own room.
@MainActor
struct InviteLinkSharingTests {
    /// The owner, two admins and a Member, each on their own phone with its own keychain.
    @MainActor
    private final class World {
        let rooms = FakeRooms(), service = SharingInviteService()
        var phones: [String: GroupsModel] = [:]
        var room = ""

        static func make() async throws -> World {
            let world = World()
            world.room = try #require(await world.phone("mckay").create(name: "Studio North", template: .empty, showStatus: false))
            for (name, level) in [("ana", GroupRole.manageLevel), ("bo", GroupRole.manageLevel), ("kim", GroupRole.member.rawValue)] {
                world.rooms.me = "mckay"
                try await world.rooms.invite(name, level: level, to: world.room)
                world.rooms.me = name
                try await world.rooms.accept(world.room)
            }
            return world
        }

        func phone(_ name: String) -> GroupsModel {
            rooms.me = name
            if let phone = phones[name] { return phone }
            let phone = GroupsModel(rooms: rooms, accountID: UUID(), inviteService: service, inviteSigner: SharingSigner(), inviteKeyStore: LinkKeys())
            phones[name] = phone
            return phone
        }

        /// Opens the group's Invite links on that person's phone.
        @discardableResult
        func open(_ name: String) async throws -> GroupsModel {
            let phone = phone(name)
            await phone.load()
            await phone.refreshInviteLinks(for: try #require(phone.group(room)))
            return phone
        }

        func makeLink(_ name: String) async throws -> StoredCreatedInviteLink {
            let phone = try await open(name)
            return try await phone.createInviteLink(for: try #require(phone.group(room)))
        }

        func copy(_ link: StoredCreatedInviteLink, on name: String) async -> String? {
            let phone = phone(name)
            return await phone.copyableURL(for: link)
        }

        var keys: String? { phones["mckay"]?.group(room)?.linksRoom }
        func inKeys(_ name: String) -> Bool {
            guard let keys, let room = rooms.rooms[keys] else { return false }
            return room.joined.contains(name) || room.invited.contains(name)
        }
    }

    @Test func theOwnerAndBothAdminsCopyALinkAndAMemberSeesNothing() async throws {
        let world = try await World.make()
        let link = try await world.makeLink("mckay")
        for name in ["ana", "bo"] {
            try await world.open(name)
            #expect(await world.copy(link, on: name) == link.originalURL)
        }
        try await world.open("kim")
        #expect(await world.copy(link, on: "kim") == nil)
        #expect(world.phone("kim").activeInviteLinks[world.room]?.isEmpty == true)
        #expect(!world.inKeys("kim"))
        // The secret is nowhere in the group's own room.
        let code = try #require(link.originalURL)
        let groupPosts = try #require(world.rooms.rooms[world.room]).timeline.map { "\($0)" }.joined()
        #expect(!groupPosts.contains(code))
    }

    @Test func anAdminsLinkReachesTheOwnerAndTheOtherAdmin() async throws {
        let world = try await World.make()
        try await world.open("mckay")
        try await world.open("ana")
        let link = try await world.makeLink("ana")
        for name in ["mckay", "bo"] {
            try await world.open(name)
            #expect(await world.copy(link, on: name) == link.originalURL)
        }
    }

    @Test(arguments: [false, true])
    func someoneDemotedOrRemovedLeavesAndTheirLinksEnd(removed: Bool) async throws {
        let world = try await World.make()
        let link = try await world.makeLink("mckay")
        try await world.open("ana")
        let owner = try await world.open("mckay")
        let group = try #require(owner.group(world.room))
        let ana = try #require(group.members.first { $0.username == "ana" })
        #expect(owner.endsLinks(losing: ana, in: group))
        if removed {
            #expect(await owner.remove(ana, from: group))
        } else {
            #expect(await owner.setRole(.member, for: ana, in: group))
        }
        #expect(!world.inKeys("ana"))
        #expect(world.service.revoked == [link.id])
        #expect(await world.copy(link, on: "ana") == nil)
        // The next link never reaches them.
        let next = try await world.makeLink("mckay")
        #expect(!world.inKeys("ana"))
        try await world.open("bo")
        #expect(await world.copy(next, on: "bo") == next.originalURL)
    }

    @Test func whileALinkCannotBeEndedNothingMoreGoesIn() async throws {
        let world = try await World.make()
        _ = try await world.makeLink("mckay")
        try await world.open("ana")
        let owner = try await world.open("mckay")
        world.service.failRevoke = true
        let ana = try #require(owner.group(world.room)?.members.first { $0.username == "ana" })
        _ = await owner.setRole(.member, for: ana, in: try #require(owner.group(world.room)))
        let keys = try #require(world.keys)
        let before = try #require(world.rooms.rooms[keys]).timeline.count
        _ = try await world.makeLink("mckay")
        #expect(world.rooms.rooms[keys]?.timeline.count == before)
    }

    @Test func anEndedLinkCannotBeCopiedAndAnyAdminCanRevoke() async throws {
        let world = try await World.make()
        let link = try await world.makeLink("mckay")
        let ana = try await world.open("ana")
        try await ana.revokeInviteLink(link, in: try #require(ana.group(world.room)))
        #expect(world.service.revoked == [link.id])
        #expect(await world.copy(link, on: "ana") == nil)
        try await world.open("bo")
        #expect(await world.copy(link, on: "bo") == nil)
    }

    @Test func offlineNothingIsCopied() async throws {
        let world = try await World.make()
        let link = try await world.makeLink("mckay")
        try await world.open("ana")
        world.rooms.offline = true
        #expect(await world.copy(link, on: "ana") == nil)
    }

    @Test func withoutTheRoomTheLinkStillWorksForItsMaker() async throws {
        let world = try await World.make()
        world.rooms.me = "mckay"
        let owner = try await world.open("mckay")
        await owner.load()
        #expect(owner.group(world.room)?.linksRoom != nil)
        // Opening again makes no second room.
        let made = world.rooms.rooms.count
        try await world.open("mckay")
        #expect(world.rooms.rooms.count == made)
        // The room can't be made.
        let failing = try await World.make()
        failing.rooms.failCreateAfter = 0
        let link = try await failing.makeLink("mckay")
        #expect(await failing.copy(link, on: "mckay") == link.originalURL)
        try await failing.open("ana")
        #expect(await failing.copy(link, on: "ana") == nil)
        #expect(failing.keys == nil)
    }

    /// An older app skips the post that lists the room, so it is never one of the group's channels or docs.
    @Test func theRoomIsNeverAChannelOrADoc() async throws {
        let world = try await World.make()
        _ = try await world.makeLink("mckay")
        let group = try #require(world.phone("mckay").group(world.room))
        let keys = try #require(group.linksRoom)
        #expect(!(group.channels + group.retired).map(\.room).contains(keys))
        #expect(!(group.docs + group.docPool + group.retiredDocs).map(\.room).contains(keys))
        #expect(world.rooms.rooms[keys]?.kind == .doc)
    }
}

private final class SharingInviteService: GroupInviteService, @unchecked Sendable {
    var codes: [Data: String] = [:]
    var revoked: [String] = []
    var failRevoke = false

    func create(_ request: CreateGroupInviteRequest) async throws -> CreatedGroupInviteRecord {
        codes[request.code] = request.linkId
        return CreatedGroupInviteRecord(
            id: request.linkId, ownerId: "0b7e1f3a-9c2d-4e5f-8a6b-1c3d5e7f9a0b", groupRoomId: request.groupRoomId,
            creatorMxid: "@mckay:usetotality.com", role: request.role, maxUses: request.maxUses, usesCount: 0,
            authorityGeneration: request.authorityGeneration, expiresAt: "2030-01-01T00:00:00Z",
            activatedAt: "2026-01-01T00:00:00Z", createdAt: "2026-01-01T00:00:00Z"
        )
    }
    func lookup(code: Data) async throws -> LookedUpInviteLink {
        if let id = codes[code], revoked.contains(id) { throw GroupInviteServiceError.unusableCode }
        throw Unreachable()
    }
    func redeem(_ request: RedeemGroupInviteRequest) async throws -> RedeemGroupInviteResult { throw Unreachable() }
    func revoke(linkId: String, groupRoomId: String) async throws -> RevokeGroupInviteResult {
        if failRevoke { throw Unreachable() }
        revoked.append(linkId)
        return RevokeGroupInviteResult(linkId: linkId, revokedAt: "2026-01-01T00:00:00Z")
    }
    func claim(groupRoomId: String, leaseSeconds: Int) async throws -> [ClaimedJoinRequest] { [] }
    func complete(
        requestId: String, groupRoomId: String, leaseGeneration: Int64,
        outcome: CompleteOutcome, groupInviteEventId: String?, historyCheckpoint: String?
    ) async throws -> CompletedJoinRequest { throw Unreachable() }
    func status(requestId: String?) async throws -> [ApplicantInviteStatus] { [] }
}

private struct Unreachable: Error {}

private struct SharingSigner: GroupInviteSigner {
    let key = Curve25519.Signing.PrivateKey()
    func identity() async throws -> GroupInviteIdentity {
        GroupInviteIdentity(userId: UUID(uuidString: "0B7E1F3A-9C2D-4E5F-8A6B-1C3D5E7F9A0B")!,
                            mxid: "@mckay:usetotality.com", devicePublicKey: key.publicKey.rawRepresentation)
    }
    func registerDeviceIfNeeded() async throws {}
    func sign(_ message: Data) async throws -> Data { try key.signature(for: message) }
}
