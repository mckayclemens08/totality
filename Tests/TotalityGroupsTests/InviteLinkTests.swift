import CryptoKit
import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

/// Invite links: parsing, the signed encodings shared with `supabase/functions/group-invites/lib.ts`,
/// the sealed preview and the admin phone's refusal to act on a bad or expired request.
@MainActor
struct InviteLinkTests {
    /// The person making a link has nobody to ask for a new one, and a server code isn't for reading.
    @Test func makingALinkNeverSaysToAskForANewOne() {
        let otherwise = "Couldn't create this invite link. Try again."
        for hidden: GroupInviteServiceError in [.failed("invalid_request"), .unusableCode, .invalidResponse] {
            #expect(GroupInviteServiceError.managing(hidden, otherwise: otherwise) == otherwise)
        }
        let said = "Trail Crew didn't load just now. Try again in a moment."
        #expect(GroupInviteServiceError.managing(GroupInviteServiceError.failed(said), otherwise: otherwise) == said)
        #expect(GroupInviteServiceError.managing(GroupInviteServiceError.offline, otherwise: otherwise) == "You're offline. Try again once connected.")
        #expect(GroupInviteServiceError.managing(CancellationError(), otherwise: otherwise) == otherwise)
    }

    private let code = Data(repeating: 1, count: 32)
    private let preview = Data(repeating: 2, count: 32)
    private let seed = Data(repeating: 3, count: 32)

    private var valid: String {
        InviteLink.prefix + [code, preview, seed].map(InviteBase64URL.encode).joined(separator: ".")
    }

    // MARK: Parsing

    @Test func aWellFormedLinkParses() throws {
        let parsed = try #require(InviteLink.parse(valid))
        #expect(parsed.code == code)
        #expect(parsed.previewKey == preview)
        #expect(parsed.redemptionSeed == seed)
        #expect(parsed.urlString == valid)
    }

    @Test func malformedLinksAreRefused() {
        let parts = [code, preview, seed].map(InviteBase64URL.encode)
        let fragment = parts.joined(separator: ".")
        let bad = [
            "http://invite.usetotality.com/g#" + fragment,
            "https://invite.usetotality.com.evil.example/g#" + fragment,
            "https://evil.example/g#" + fragment,
            "https://invite.usetotality.com/h#" + fragment,
            "https://invite.usetotality.com/g/#" + fragment,
            "https://invite.usetotality.com/g?x=1#" + fragment,
            "https://user@invite.usetotality.com/g#" + fragment,
            "https://invite.usetotality.com:8443/g#" + fragment,
            "https://invite.usetotality.com/g#" + parts[0] + "." + parts[1],
            "https://invite.usetotality.com/g#" + fragment + "." + parts[0],
            "https://invite.usetotality.com/g#" + parts[0] + "=." + parts[1] + "." + parts[2],
            "https://invite.usetotality.com/g#" + parts[0] + "." + parts[1] + "." + InviteBase64URL.encode(Data(repeating: 3, count: 31)),
            "https://invite.usetotality.com/g#" + parts[0].replacingOccurrences(of: "-", with: "+") + "+." + parts[1] + "." + parts[2],
            "",
        ]
        for raw in bad {
            #expect(InviteLink.parse(raw) == nil, "accepted \(raw)")
        }
    }

    @Test func nonCanonicalBase64IsRefused() {
        // 32 bytes encode to 43 characters whose last one carries two unused bits; flipping them must fail.
        var encoded = InviteBase64URL.encode(code)
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let last = encoded.removeLast()
        let index = alphabet.firstIndex(of: last) ?? 0
        encoded.append(alphabet[index ^ 1])
        #expect(InviteBase64URL.decodeFixed32(encoded) == nil)
    }

    @Test func generatedLinksAreDistinctAndRoundTrip() throws {
        let first = InviteLink.generate()
        let second = InviteLink.generate()
        #expect(first != second)
        #expect(first.code != first.previewKey && first.previewKey != first.redemptionSeed)
        let reparsed = try #require(InviteLink.parse(first.urlString))
        #expect(reparsed == first)
    }

    // MARK: Encodings shared with the server

    private func vectorFields() -> ImmutableLinkFields {
        ImmutableLinkFields(
            linkId: "6F1C2B9E-4D3A-4B8E-9C11-2A7D5E0F3B44",
            groupRoomId: "!studionorth:usetotality.com",
            creatorId: "0B7E1F3A-9C2D-4E5F-8A6B-1C3D5E7F9A0B",
            creatorMxid: "@mckay:usetotality.com",
            role: "member",
            expiresAtSec: 1_800_086_400,
            maxUses: 5,
            authorityGeneration: 3,
            redemptionPub: Data(repeating: 7, count: 32),
            previewNonce: Data(repeating: 9, count: 12),
            sealedPreview: Data(repeating: 11, count: 48)
        )
    }

    private func sha(_ data: Data) -> String {
        InviteBase64URL.encode(Data(SHA256.hash(data: data)))
    }

    /// Values printed by running lib.ts's own functions over the same fields.
    @Test func signedBytesMatchTheServer() throws {
        let fields = vectorFields()
        let create = try InviteLinkCrypto.creatorSignedMessage(fields)
        #expect(sha(create) == "zi6RFwVV6zT56hqLYFylOU1nBhNaNU_oY1O69kpBGJ0")
        let auth = try InviteLinkCrypto.computeAuthHash(fields)
        #expect(InviteBase64URL.encode(auth) == "U3GGsFxsjxFdGyqwEShWdnGav5jU4sMM6CpSkm3JPxs")
        let proof = RedeemProofFields(
            authHash: auth,
            requestId: "A1B2C3D4-0000-4000-8000-000000000001",
            applicantId: "C0FFEE00-1111-4222-8333-444455556666",
            applicantMxid: "@priya:usetotality.com",
            challenge: "chal_7Q2",
            proofDeadlineSec: 1_800_000_600
        )
        let seedMessage = try InviteLinkCrypto.redeemSignedMessage(purpose: InviteLinkCrypto.redeemSeedPurpose, fields: proof)
        #expect(sha(seedMessage) == "yxSh1Q--wSCfLKPcasIO3WbJrZ4RE-IrKSaopgw5ec8")
    }

    @Test func purposesKeepSignaturesApart() throws {
        let fields = vectorFields()
        let auth = try InviteLinkCrypto.computeAuthHash(fields)
        let proof = RedeemProofFields(
            authHash: auth, requestId: "A1B2C3D4-0000-4000-8000-000000000001",
            applicantId: "C0FFEE00-1111-4222-8333-444455556666", applicantMxid: "@priya:usetotality.com",
            challenge: "chal_7Q2", proofDeadlineSec: 1_800_000_600
        )
        let seedMessage = try InviteLinkCrypto.redeemSignedMessage(purpose: InviteLinkCrypto.redeemSeedPurpose, fields: proof)
        let deviceMessage = try InviteLinkCrypto.redeemSignedMessage(purpose: InviteLinkCrypto.redeemDevicePurpose, fields: proof)
        #expect(seedMessage != deviceMessage)
        let refused = (try? InviteLinkCrypto.redeemSignedMessage(purpose: InviteLinkCrypto.createPurpose, fields: proof)) == nil
        #expect(refused)
    }

    @Test func theSeedSignsAndOnlyItsKeyVerifies() throws {
        let link = InviteLink.generate()
        let message = Data("Ask to join Studio North".utf8)
        let signature = try InviteLinkCrypto.signEd25519(message: message, privateKey: link.redemptionPrivateKey)
        #expect(InviteLinkCrypto.verifyEd25519(signature: signature, message: message, publicKey: link.redemptionPublicKey))
        let other = InviteLink.generate()
        #expect(!InviteLinkCrypto.verifyEd25519(signature: signature, message: message, publicKey: other.redemptionPublicKey))
        var changed = message
        changed[0] ^= 1
        #expect(!InviteLinkCrypto.verifyEd25519(signature: signature, message: changed, publicKey: link.redemptionPublicKey))
    }

    // MARK: Sealed preview

    private struct Binding {
        var linkId = "6F1C2B9E-4D3A-4B8E-9C11-2A7D5E0F3B44"
        var room = "!studionorth:usetotality.com"
        var creatorId = "0B7E1F3A-9C2D-4E5F-8A6B-1C3D5E7F9A0B"
        var creatorMxid = "@mckay:usetotality.com"
        var role = "member"
        var expires: Int64 = 1_800_086_400
        var uses = 5
        var generation: Int64 = 3
    }

    private func open(_ sealed: (nonce: Data, sealed: Data), key: Data, _ b: Binding) -> InvitePreviewPayload? {
        try? InviteLinkCrypto.openPreview(
            nonce: sealed.nonce, sealed: sealed.sealed, previewKey: key,
            linkId: b.linkId, groupRoomId: b.room, creatorId: b.creatorId, creatorMxid: b.creatorMxid,
            role: b.role, expiresAtSec: b.expires, maxUses: b.uses, authorityGeneration: b.generation
        )
    }

    @Test func thePreviewOpensOnlyWithItsKeyAndExactBinding() throws {
        let payload = InvitePreviewPayload(groupName: "Studio North", inviterName: "McKay Clemens")
        let b = Binding()
        let sealed = try InviteLinkCrypto.sealPreview(
            payload, previewKey: preview, linkId: b.linkId, groupRoomId: b.room,
            creatorId: b.creatorId, creatorMxid: b.creatorMxid, role: b.role,
            expiresAtSec: b.expires, maxUses: b.uses, authorityGeneration: b.generation
        )
        #expect(open(sealed, key: preview, b) == payload)
        #expect(open(sealed, key: Data(repeating: 4, count: 32), b) == nil)

        var changes: [Binding] = []
        var c = b; c.linkId = "7F1C2B9E-4D3A-4B8E-9C11-2A7D5E0F3B44"; changes.append(c)
        c = b; c.room = "!other:usetotality.com"; changes.append(c)
        c = b; c.creatorId = "1B7E1F3A-9C2D-4E5F-8A6B-1C3D5E7F9A0B"; changes.append(c)
        c = b; c.creatorMxid = "@ana:usetotality.com"; changes.append(c)
        c = b; c.role = "admin"; changes.append(c)
        c = b; c.expires += 1; changes.append(c)
        c = b; c.uses = 25; changes.append(c)
        c = b; c.generation = 4; changes.append(c)
        for changed in changes {
            #expect(open(sealed, key: preview, changed) == nil)
        }

        var flipped = sealed
        flipped.sealed[flipped.sealed.startIndex] ^= 1
        #expect(open(flipped, key: preview, b) == nil)
    }

    // MARK: Waiting for the admin's phone

    @Test func joiningByLinkWaitsForTheAdminsPhoneAndKeepsTheGroupsName() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let created = await owner.create(name: "Studio North", template: .family, showStatus: false)
        let room = try #require(created)
        let channel = try #require(owner.group(room)?.channels.first { $0.kind == .text })
        // A link invites to the group alone. The channels come after the join, from an admin's phone.
        try await rooms.invite("ana", level: 0, to: room)

        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        model.pendingJoinRequests = [PersistedJoinRequest(
            id: "request", linkId: "link", groupRoomId: room, code: Data(), authHash: Data(), challenge: "",
            proofDeadlineSec: 0, status: "invited", receipt: nil, senderMxid: nil, groupInviteEventId: nil,
            groupName: "Studio North", creatorHandle: "mckay", createdAt: .now, expiresAt: .distantFuture
        )]
        await model.load()
        let invite = try #require(model.invites.first)
        #expect(model.verifiedLinkInvites[invite]?.groupName == "Studio North")

        let card = GroupInviteCard(model: model, invite: invite)
        #expect(card.title == "Studio North", "the link itself says which group it opens")
        await model.accept(invite)
        #expect(rooms.membership(in: room) == .joined)
        #expect(model.pendingChannels.contains(invite))
        #expect(model.verifiedLinkInvites[invite]?.groupName == "Studio North")
        #expect(!model.failedJoins.contains(invite))
        #expect(model.waitsForAdmin(invite))

        rooms.me = "mckay"
        for listed in owner.group(room)?.channels ?? [] where listed.kind != .adminWiki {
            try await rooms.invite("ana", level: GroupRole.member.rawValue, to: listed.room)
        }
        rooms.me = "ana"
        #expect(!model.waitsForAdmin(invite))
        await model.load()
        #expect(model.pendingChannels.isEmpty)
        #expect(model.invites.isEmpty)
        #expect(rooms.membership(in: channel.room) == .joined)
    }

    @Test("Someone who pressed Join on a link isn't asked again: the group opens once an admin's phone has added them")
    func pressingJoinOnceIsEnough() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .family, showStatus: false))
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        model.pendingJoinRequests = [PersistedJoinRequest(
            id: "request", linkId: "link", groupRoomId: room, code: Data(), authHash: Data(), challenge: "",
            proofDeadlineSec: 0, status: "invited", receipt: nil, senderMxid: "@mckay:usetotality.com", groupInviteEventId: nil,
            groupName: "Studio North", creatorHandle: "mckay", createdAt: .now, expiresAt: .distantFuture, joinsByItself: true
        )]
        await model.load()
        await model.joinAskedFor()
        #expect(model.groupToOpen == nil)

        rooms.me = "mckay"
        try await rooms.invite("ana", level: 0, to: room)
        rooms.me = "ana"
        await model.load()
        #expect(rooms.membership(in: room) == .invited)
        await model.joinAskedFor()
        #expect(rooms.membership(in: room) == .joined)
        #expect(model.groupToOpen == nil, "its channels aren't here yet")

        rooms.me = "mckay"
        for listed in owner.group(room)?.channels ?? [] where listed.kind != .adminWiki {
            try await rooms.invite("ana", level: GroupRole.member.rawValue, to: listed.room)
        }
        rooms.me = "ana"
        await model.load()
        await model.joinAskedFor()
        #expect(model.groupToOpen == room)
        #expect(model.invites.isEmpty)
    }

    @Test("Only the answer they gave counts: not an older request, one someone else sent, or one already declined", arguments: ["older", "stranger", "declined"])
    func anAnswerIsUsedOnlyForWhatWasAsked(_ why: String) async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .family, showStatus: false))
        try await rooms.invite("ana", level: 0, to: room)
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        model.pendingJoinRequests = [PersistedJoinRequest(
            id: "request", linkId: "link", groupRoomId: room, code: Data(), authHash: Data(), challenge: "",
            proofDeadlineSec: 0, status: "invited", receipt: nil, senderMxid: why == "stranger" ? "@priya:usetotality.com" : "@mckay:usetotality.com",
            groupInviteEventId: nil, groupName: "Studio North", creatorHandle: "mckay", createdAt: .now, expiresAt: .distantFuture,
            joinsByItself: why == "older" ? nil : true
        )]
        await model.load()
        if why == "declined" {
            await model.decline(try #require(model.invites.first))
            rooms.me = "mckay"
            try await rooms.invite("ana", level: 0, to: room)
            rooms.me = "ana"
            await model.load()
        }
        await model.joinAskedFor()
        #expect(rooms.membership(in: room) == .invited)
        #expect(model.invites.count == 1, "it still waits for an answer")
    }

    @Test("An invitation nobody asked for waits for an answer, and Join opens the group")
    func anInvitationByUsernameWaits() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Trail Crew", template: .workplace, showStatus: false))
        #expect(await owner.invite("ana", as: .member, to: try #require(owner.group(room))))
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms)
        await model.load()
        await model.joinAskedFor()
        #expect(rooms.membership(in: room) == .invited)
        #expect(GroupInviteCards.shows(model))
        await model.join(try #require(model.invites.first))
        #expect(model.groupToOpen == room)
        #expect(!GroupInviteCards.shows(model))
    }

    @Test("A link that doesn't open says so on Home until it's put away")
    func aLinkThatDoesNotOpenSaysSo() async {
        let model = GroupsModel(rooms: FakeRooms())
        let opened = OpenedInviteLink(model: model)
        model.openedLink = opened
        #expect(!GroupInviteCards.shows(model))
        await opened.open("https://invite.usetotality.com/not-a-link")
        #expect(opened.step == .failed(GroupInviteServiceError.unusableCodeMessage))
        #expect(GroupInviteCards.shows(model))
        opened.close()
        #expect(!GroupInviteCards.shows(model))
    }

    /// A link to `room` as the server gives it back, with how this person's own request on it stands.
    private static func looked(_ link: InviteLink, room: String, id: String, status: String?) throws -> LookedUpInviteLink {
        let key = Curve25519.Signing.PrivateKey(), creator = "0B7E1F3A-9C2D-4E5F-8A6B-1C3D5E7F9A0B", mxid = "@mckay:usetotality.com"
        let expires = Int64(Date().timeIntervalSince1970) + 3600
        let (nonce, sealed) = try InviteLinkCrypto.sealPreview(
            InvitePreviewPayload(groupName: "Studio North", inviterName: "mckay"), previewKey: link.previewKey, linkId: id, groupRoomId: room,
            creatorId: creator, creatorMxid: mxid, role: "member", expiresAtSec: expires, maxUses: 25, authorityGeneration: 1
        )
        let fields = ImmutableLinkFields(
            linkId: id, groupRoomId: room, creatorId: creator, creatorMxid: mxid, role: "member", expiresAtSec: expires, maxUses: 25,
            authorityGeneration: 1, redemptionPub: link.redemptionPublicKey, previewNonce: nonce, sealedPreview: sealed
        )
        return LookedUpInviteLink(
            id: id, groupRoomId: room, creatorId: creator, creatorHandle: "mckay", creatorMxid: mxid, role: "member",
            maxUses: 25, usesCount: 3, authorityGeneration: 1, redemptionPub: link.redemptionPublicKey, creatorDevicePub: key.publicKey.rawRepresentation,
            sealedPreview: sealed, previewNonce: nonce, creatorSignature: try key.signature(for: InviteLinkCrypto.creatorSignedMessage(fields)),
            signedFieldsVersion: 1, expiresAt: "", expiresAtSec: expires, myRequest: status.map { InviteRequestSummary(id: "request", status: $0) }
        )
    }

    @Test(arguments: ["expired", "cancelled", "completed", "pending"])
    func cannotResubmitAUsedInvitation(_ status: String) async throws {
        let link = InviteLink.generate(), service = RecordingInviteService()
        let found = try Self.looked(link, room: "!group:x", id: UUID().uuidString.lowercased(), status: status)
        service.uses = { _ in found }
        let model = GroupsModel(rooms: FakeRooms(), inviteService: service)
        let checked = try await model.lookupInviteLink(from: link.urlString)
        await #expect(throws: GroupInviteServiceError.unusableCode) { try await model.askToJoin(checked) }
    }

    @Test("A link that was already used opens the group, or says it's used up, and never waits for good", arguments: ["completed", "cancelled", "expired", "pending"])
    func aUsedLinkDoesNotWait(_ status: String) async throws {
        let rooms = FakeRooms(), service = RecordingInviteService(), link = InviteLink.generate(), id = UUID().uuidString.lowercased()
        let owner = GroupsModel(rooms: rooms)
        let room = try #require(await owner.create(name: "Studio North", template: .empty, showStatus: false))
        let found = try Self.looked(link, room: room, id: id, status: status)
        service.uses = { _ in found }
        // The group's owner is in it, and hasn't listed their groups yet.
        let member = GroupsModel(rooms: rooms, inviteService: service, inviteSigner: FixedSigner())
        if status != "pending" {
            let opened = OpenedInviteLink(model: member)
            await opened.open(link.urlString)
            #expect(member.groupToOpen == room)
            #expect(opened.shown == nil)
        }
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms, inviteService: service, inviteSigner: FixedSigner())
        let opened = OpenedInviteLink(model: model)
        await opened.open(link.urlString)
        #expect(model.groupToOpen == nil)
        if status == "pending" {
            guard case .joining = opened.shown else { Issue.record("it should still be waiting"); return }
            model.pendingJoinRequests = [PersistedJoinRequest(
                id: "request", linkId: id, groupRoomId: room, code: Data(), authHash: Data(), challenge: "", proofDeadlineSec: 0,
                status: "cancelled", receipt: nil, senderMxid: nil, groupInviteEventId: nil, groupName: "Studio North", creatorHandle: "mckay",
                createdAt: .now, expiresAt: .distantFuture
            )]
        }
        #expect(opened.shown == .failed(OpenedInviteLink.usedUp))
    }

    @Test("Joining from another device ends the wait on this one")
    func joiningElsewhereEndsTheWait() async throws {
        let rooms = FakeRooms(), service = RecordingInviteService(), link = InviteLink.generate(), id = UUID().uuidString.lowercased()
        let room = try #require(await GroupsModel(rooms: rooms).create(name: "Studio North", template: .empty, showStatus: false))
        let found = try Self.looked(link, room: room, id: id, status: "pending")
        service.uses = { _ in found }
        let me = rooms.me
        rooms.me = "ana"
        let model = GroupsModel(rooms: rooms, inviteService: service, inviteSigner: FixedSigner())
        let opened = OpenedInviteLink(model: model)
        await opened.open(link.urlString)
        guard case .joining = opened.shown else { Issue.record("it should still be waiting"); return }
        rooms.me = me
        await model.load()
        #expect(model.group(room) != nil)
        #expect(opened.shown == nil)
    }

    // MARK: Admin processing

    @Test func anExpiredOrForgedRequestIsCancelledAndNobodyIsInvited() async throws {
        let rooms = FakeRooms()
        let service = RecordingInviteService()
        let signer = FixedSigner()
        let owner = GroupsModel(rooms: rooms, inviteService: service, inviteSigner: signer)
        let created = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(created)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        service.claims = [
            Self.claim(room: room, requestId: "expired", expiresAtSec: 1_799_999_000),
            Self.claim(room: room, requestId: "forged", expiresAtSec: 1_800_086_400),
        ]
        let invitedBefore = rooms.rooms[room]?.invited ?? []
        await owner.processClaimedInviteRequests(now: now)

        #expect(service.completed.map(\.id).sorted() == ["expired", "forged"])
        #expect(service.completed.allSatisfy { $0.outcome == .cancelled })
        #expect((rooms.rooms[room]?.invited ?? []) == invitedBefore)
    }

    /// The server keeps a level after someone leaves, so a link would otherwise bring a former admin back as one.
    @Test func aFormerAdminComingBackByLinkIsLoweredFirst() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let created = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(created)
        for name in ["ana", "priya"] {
            try await rooms.invite(name, level: GroupRole.admin.rawValue, to: room)
            rooms.rooms[room]?.invited.remove(name)
        }
        rooms.rooms[room]?.joined.insert("ana")
        let priya = "@priya:usetotality.com"
        let left = try #require(try await rooms.roomMemberState(for: priya, in: room))
        #expect(left == GroupRoomMemberState(membership: "leave", sender: nil, eventId: nil, powerLevel: 75))

        // Another admin can't lower her, so nothing is sent.
        rooms.me = "ana"
        #expect(await GroupsModel(rooms: rooms).hasNoOldLevel("priya", mxid: priya, state: left, in: room) == false)
        rooms.me = "mckay"
        #expect(await owner.hasNoOldLevel("priya", mxid: priya, state: left, in: room))
        #expect(rooms.rooms[room]?.levels["priya"] == 0)
    }

    /// The server stops listing a request when its link expires, though the invitation can still be accepted.
    @Test func someoneWhoJoinsAfterTheLinkEndedStillBecomesAMember() async throws {
        let rooms = FakeRooms(), service = RecordingInviteService(), keys = LinkKeys(), account = UUID()
        func phone() -> GroupsModel {
            GroupsModel(rooms: rooms, accountID: account, inviteService: service, inviteSigner: FixedSigner(), inviteKeyStore: keys)
        }
        let first = phone()
        let made = await first.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(made)
        try await rooms.invite("priya", level: 0, to: room)
        first.inviteKeychain?.saveLinkInvitees([LinkInvitee(
            requestId: "request", room: room, handle: "priya", mxid: "@priya:usetotality.com", inviteEventId: "$link", invitedAt: .now
        )], account: account)

        // After a restart it still knows, and says what they'll be.
        let owner = phone()
        await owner.load()
        let invited = try #require(owner.group(room)?.members.first { $0.username == "priya" })
        #expect(invited.isInvited && invited.role == .guest)
        let shown = try #require(owner.group(room))
        #expect(owner.isComingByLink(invited, in: shown))
        #expect(rooms.rooms[room]?.levels["priya"] == 0)

        rooms.me = "priya"
        try await rooms.accept(room)
        rooms.me = "mckay"
        rooms.acceptedInvites[room + " priya"] = "$link"
        await owner.load()
        #expect(rooms.rooms[room]?.levels["priya"] == GroupRole.member.rawValue)
        #expect(owner.linkInvitees.isEmpty)
        for channel in owner.group(room)?.channels ?? [] where channel.kind != .adminWiki {
            #expect(rooms.rooms[channel.room]?.invited.contains("priya") == true)
        }
    }

    /// Another admin's later invitation says what they are, however late this phone hears of it.
    @Test func joiningWithAnotherInvitationKeepsWhatThatOneGave() async throws {
        let rooms = FakeRooms(), account = UUID()
        let owner = GroupsModel(rooms: rooms, accountID: account, inviteService: RecordingInviteService(), inviteSigner: FixedSigner(),
                                inviteKeyStore: LinkKeys())
        let made = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(made)
        try await rooms.invite("priya", level: 0, to: room)
        owner.linkInvitees = [LinkInvitee(requestId: "request", room: room, handle: "priya", mxid: "@priya:usetotality.com",
                                          inviteEventId: "$link", invitedAt: .now)]
        rooms.me = "priya"
        try await rooms.accept(room)
        rooms.me = "mckay"
        rooms.acceptedInvites[room + " priya"] = "$other"
        await owner.load()
        #expect(rooms.rooms[room]?.levels["priya"] == 0 && owner.linkInvitees.isEmpty)
    }

    /// The same while the link still works and the server hands the request out again.
    @Test func onlyTheInvitationTheyJustAcceptedCounts() {
        func took(_ accepted: String?, was: String?) -> Bool {
            GroupsModel.tookAnother(than: "$link", GroupRoomMemberState(
                membership: "join", sender: nil, eventId: "$join", powerLevel: 0, previousEventId: accepted, previousMembership: was
            ))
        }
        #expect(took("$other", was: "invite"))
        #expect(!took("$link", was: "invite"))
        // Changing their name after joining replaces the join, which says nothing about the invitation.
        #expect(!took("$join", was: "join"))
        #expect(!took(nil, was: nil))
    }

    @Test func aRoleGivenByHandIsNotRaisedByTheLink() async throws {
        let rooms = FakeRooms(), keys = LinkKeys(), account = UUID()
        let owner = GroupsModel(rooms: rooms, accountID: account, inviteService: RecordingInviteService(), inviteSigner: FixedSigner(),
                                inviteKeyStore: keys)
        let made = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(made)
        owner.linkInvitees = [LinkInvitee(requestId: "request", room: room, handle: "priya", mxid: "@priya:usetotality.com",
                                          inviteEventId: nil, invitedAt: .now)]
        let group = try #require(owner.group(room))
        #expect(await owner.invite("Priya", as: .guest, to: group))
        #expect(owner.linkInvitees.isEmpty)
    }

    @Test func aLinkShowsHowOftenItWasUsed() async throws {
        let rooms = FakeRooms(), service = RecordingInviteService(), account = UUID()
        let owner = GroupsModel(rooms: rooms, accountID: account, inviteService: service, inviteSigner: FixedSigner(), inviteKeyStore: LinkKeys())
        let made = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(made)
        let group = try #require(owner.group(room))
        let link = InviteLink.generate(), id = "6f1c2b9e-4d3a-4b8e-9c11-2a7d5e0f3b44"
        owner.inviteKeychain?.saveCreatedLink(StoredCreatedInviteLink(
            id: id, groupRoomId: group.room, role: "member", maxUses: 25, usesCount: 0, authorityGeneration: 1,
            expiresAt: .now.addingTimeInterval(3600), createdAt: .now, originalURL: link.urlString
        ), account: account)
        owner.loadInviteLinks(for: group)
        service.uses = { code in
            guard code == link.code else { throw GroupInviteServiceError.notFound }
            return LookedUpInviteLink(
                id: id, groupRoomId: group.room, creatorId: "", creatorHandle: "mckay", creatorMxid: "@mckay:usetotality.com", role: "member",
                maxUses: 25, usesCount: 3, authorityGeneration: 1, redemptionPub: Data(), creatorDevicePub: Data(), sealedPreview: Data(),
                previewNonce: Data(), creatorSignature: Data(), signedFieldsVersion: 1, expiresAt: "", expiresAtSec: 0, myRequest: nil
            )
        }
        await owner.refreshInviteLinks(for: group)
        #expect(owner.activeInviteLinks[group.room]?.first?.usesCount == 3)
        // Offline keeps the last count.
        service.uses = { _ in throw GroupInviteServiceError.offline }
        await owner.refreshInviteLinks(for: group)
        #expect(owner.activeInviteLinks[group.room]?.first?.usesCount == 3)
        #expect(owner.activeInviteLinks[group.room]?.first?.hasEnded != true)
        service.uses = { _ in throw GroupInviteServiceError.unusableCode }
        await owner.refreshInviteLinks(for: group)
        #expect(owner.activeInviteLinks[group.room]?.first?.hasEnded == true)
    }

    @Test func whateverALinkBringsBackEndsAsAMember() async throws {
        let rooms = FakeRooms()
        let owner = GroupsModel(rooms: rooms)
        let created = await owner.create(name: "Studio North", template: .empty, showStatus: false)
        let room = try #require(created), priya = "@priya:usetotality.com"
        rooms.rooms[room]?.joined.formUnion(["ana", "priya"])
        rooms.rooms[room]?.levels["ana"] = 75
        for (held, changes) in [(0, true), (50, false), (60, true), (75, true)] {
            rooms.rooms[room]?.levels["priya"] = held
            #expect(await owner.makeLinkMember("priya", mxid: priya, in: room) == changes, "from \(held)")
            #expect(rooms.rooms[room]?.levels["priya"] == 50, "from \(held)")
        }
        // Another admin can't lower them, so it isn't finished until the owner's phone has.
        rooms.rooms[room]?.levels["priya"] = 75
        rooms.me = "ana"
        #expect(await GroupsModel(rooms: rooms).makeLinkMember("priya", mxid: priya, in: room) == nil)
        #expect(rooms.rooms[room]?.levels["priya"] == 75)
    }

    private static func claim(room: String, requestId: String, expiresAtSec: Int64) -> ClaimedJoinRequest {
        ClaimedJoinRequest(
            requestId: requestId, linkId: "6F1C2B9E-4D3A-4B8E-9C11-2A7D5E0F3B44", groupRoomId: room,
            creatorId: "0B7E1F3A-9C2D-4E5F-8A6B-1C3D5E7F9A0B", creatorMxid: "@mckay:usetotality.com",
            role: "member", maxUses: 5, authorityGeneration: 3,
            redemptionPub: Data(repeating: 7, count: 32), creatorDevicePub: Data(repeating: 8, count: 32),
            sealedPreview: Data(repeating: 11, count: 48), previewNonce: Data(repeating: 9, count: 12),
            creatorSignature: Data(repeating: 0, count: 64), signedFieldsVersion: 1,
            expiresAt: "2027-01-15T00:00:00Z", expiresAtSec: expiresAtSec,
            applicantId: "C0FFEE00-1111-4222-8333-444455556666", applicantMxid: "@priya:usetotality.com",
            applicantDevicePub: Data(repeating: 5, count: 32), authHash: Data(repeating: 6, count: 32),
            challenge: "chal_7Q2", proofDeadlineSec: 1_800_000_600,
            redemptionProof: Data(repeating: 0, count: 64), deviceProof: Data(repeating: 0, count: 64),
            receipt: "receipt-1", historyCheckpoint: nil, status: "claimed",
            leaseHolder: nil, leaseDeadline: nil, leaseGeneration: 1,
            senderId: nil, senderMxid: nil, groupInviteEventId: nil
        )
    }
}

private struct ServiceUnavailable: Error {}

final class LinkKeys: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    func load(_ name: String) throws -> Data? { lock.withLock { items[name] } }
    func save(_ data: Data, as name: String) throws { lock.withLock { items[name] = data } }
    func delete(_ name: String) throws { lock.withLock { items[name] = nil } }
}

private final class RecordingInviteService: GroupInviteService, @unchecked Sendable {
    var claims: [ClaimedJoinRequest] = []
    var completed: [(id: String, outcome: CompleteOutcome)] = []

    func create(_ request: CreateGroupInviteRequest) async throws -> CreatedGroupInviteRecord { throw ServiceUnavailable() }
    var uses: ((Data) throws -> LookedUpInviteLink)?
    func lookup(code: Data) async throws -> LookedUpInviteLink {
        guard let uses else { throw ServiceUnavailable() }
        return try uses(code)
    }
    func redeem(_ request: RedeemGroupInviteRequest) async throws -> RedeemGroupInviteResult { throw ServiceUnavailable() }
    func revoke(linkId: String, groupRoomId: String) async throws -> RevokeGroupInviteResult { throw ServiceUnavailable() }
    func claim(groupRoomId: String, leaseSeconds: Int) async throws -> [ClaimedJoinRequest] {
        defer { claims = [] }
        return claims.filter { $0.groupRoomId == groupRoomId }
    }
    func complete(
        requestId: String, groupRoomId: String, leaseGeneration: Int64,
        outcome: CompleteOutcome, groupInviteEventId: String?, historyCheckpoint: String?
    ) async throws -> CompletedJoinRequest {
        completed.append((requestId, outcome))
        throw ServiceUnavailable()
    }
    func status(requestId: String?) async throws -> [ApplicantInviteStatus] { [] }
}

private struct FixedSigner: GroupInviteSigner {
    let key = Curve25519.Signing.PrivateKey()
    func identity() async throws -> GroupInviteIdentity {
        GroupInviteIdentity(
            userId: UUID(uuidString: "0B7E1F3A-9C2D-4E5F-8A6B-1C3D5E7F9A0B")!,
            mxid: "@mckay:usetotality.com",
            devicePublicKey: key.publicKey.rawRepresentation
        )
    }
    func registerDeviceIfNeeded() async throws {}
    func sign(_ message: Data) async throws -> Data { try key.signature(for: message) }
}
