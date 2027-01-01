import CryptoKit
import Foundation
import TotalityCore

/// What the link itself says, opened with the key in it. It doesn't make the group public.
public struct LookedUpInvitePreview: Sendable, Equatable {
    public let parsedLink: InviteLink
    public let serverLink: LookedUpInviteLink
    public let preview: InvitePreviewPayload
    public var existingRequest: PersistedJoinRequest?

    /// Join was already pressed and an admin's phone can see it.
    var isAsked: Bool {
        existingRequest?.isSent == true || (serverLink.myRequest.map { $0.status != "cancelled" && $0.status != "expired" } ?? false)
    }

    /// The server lets each person use a link once, whatever came of it.
    var isUsedUp: Bool { existingRequest?.isTerminal == true || (serverLink.myRequest.map { ["completed", "cancelled", "expired"].contains($0.status) } ?? false) }

    public init(
        parsedLink: InviteLink,
        serverLink: LookedUpInviteLink,
        preview: InvitePreviewPayload,
        existingRequest: PersistedJoinRequest? = nil
    ) {
        self.parsedLink = parsedLink
        self.serverLink = serverLink
        self.preview = preview
        self.existingRequest = existingRequest
    }
}

extension GroupsModel {
    static func mxidLocalpart(_ mxid: String) -> String? {
        guard mxid.hasPrefix("@") else { return nil }
        let body = mxid.dropFirst()
        guard let colon = body.firstIndex(of: ":") else { return nil }
        let local = String(body[..<colon])
        return local.isEmpty ? nil : local
    }

    // MARK: Creator — Active Links, Create, Revoke

    public func loadInviteLinks(for group: Group, now: Date = Date()) {
        guard let account = inviteAccountID, let keychain = inviteKeychain else {
            activeInviteLinks[group.room] = []
            return
        }
        activeInviteLinks[group.room] = shownLinks(in: group.room, keychain: keychain, account: account, now: now)
    }

    /// Asks the server how often this phone's links have been used. Only it counts, and only as people ask.
    public func refreshInviteLinks(for group: Group) async {
        await syncLinkKeys(in: group.room)
        guard let service = inviteService, let account = inviteAccountID, let keychain = inviteKeychain else { return }
        for link in activeInviteLinks[group.room] ?? [] where link.hasEnded != true {
            guard !closed, !Task.isCancelled, let code = link.originalURL.flatMap(InviteLink.parse)?.code else { continue }
            var link = link
            do {
                let now = try await service.lookup(code: code)
                guard now.id.lowercased() == link.id.lowercased() else { continue }
                link.usesCount = now.usesCount
            } catch GroupInviteServiceError.unusableCode {
                link.hasEnded = true
            } catch {
                continue
            }
            if let index = sharedInviteLinks[group.room]?.firstIndex(where: { $0.id == link.id }) {
                sharedInviteLinks[group.room]?[index] = link
            }
            // Revoked here meanwhile, or signed out.
            guard !closed, keychain.originalURL(for: link.id, account: account) != nil else { continue }
            keychain.saveCreatedLink(link, account: account)
        }
        if !closed { loadInviteLinks(for: group) }
    }

    /// What this phone made, then what other admins sent it.
    private func shownLinks(in room: String, keychain: GroupInviteKeychainStore, account: UUID, now: Date) -> [StoredCreatedInviteLink] {
        let own = keychain.createdLinks(account: account, groupRoomId: room, now: now)
        let others = (sharedInviteLinks[room] ?? []).filter { link in
            link.expiresAt > now && link.revokedAt == nil && keychain.originalURL(for: link.id, account: account) == nil && !own.contains { $0.id == link.id }
        }
        return own + others.sorted { $0.createdAt > $1.createdAt }
    }

    /// Whether this person was invited by a link, so joining makes them a Member.
    func isComingByLink(_ member: GroupMember, in group: Group) -> Bool {
        linkInvitees.contains { $0.room == group.room && $0.handle == member.username.lowercased() }
    }

    func forgetLinkInvitee(_ handle: String, in room: String) {
        saveLinkInvitees(linkInvitees.filter { $0.room != room || $0.handle != handle.lowercased() })
    }

    private func remember(_ req: ClaimedJoinRequest, handle: String, in room: String, event: String?, now: Date = Date()) {
        guard !linkInvitees.contains(where: { $0.requestId == req.requestId }) else { return }
        let invitee = LinkInvitee(requestId: req.requestId, room: room, handle: handle.lowercased(), mxid: req.applicantMxid,
                                  inviteEventId: event, invitedAt: now)
        saveLinkInvitees(linkInvitees.filter { $0.room != room || $0.handle != invitee.handle } + [invitee])
    }

    private func saveLinkInvitees(_ invitees: [LinkInvitee]) {
        guard invitees != linkInvitees else { return }
        linkInvitees = invitees
        if let account = inviteAccountID { inviteKeychain?.saveLinkInvitees(invitees, account: account) }
    }

    /// Makes Members of the people this phone invited by link who have joined, whether or not the link still works.
    private func finishLinkInvitees() async {
        for invitee in linkInvitees {
            guard !closed, let shown = group(invitee.room), !stale.contains(shown.room),
                  let history = try? await rooms.history(of: shown.room), let group = readGroup(history, room: shown.room),
                  !group.listingIncomplete, !group.roles.isIncomplete, ownRole(in: group)?.manages == true else { continue }
            let state: GroupRoomMemberState?
            do { state = try await rooms.roomMemberState(for: invitee.mxid, in: group.room) } catch { continue }
            switch state?.membership {
            case "invite":
                // Someone invited them again since, as what they chose.
                if let expected = invitee.inviteEventId, let event = state?.eventId, event != expected {
                    forgetLinkInvitee(invitee.handle, in: invitee.room)
                }
            case "join":
                // They accepted some other invitation, such as one another admin sent since, so what that one gave stands.
                guard let sent = invitee.inviteEventId, state?.previousEventId == sent else {
                    forgetLinkInvitee(invitee.handle, in: invitee.room)
                    continue
                }
                guard unchecked(in: group).isEmpty, await rooms.isRoomEncrypted(group.room) else { continue }
                if !invitee.isMember, !linkMembersMade.contains(invitee.requestId) {
                    guard await makeLinkMember(invitee.handle, mxid: invitee.mxid, in: group.room) != nil else { continue }
                    linkMembersMade.insert(invitee.requestId)
                    saveLinkInvitees(linkInvitees.map { kept in
                        var kept = kept
                        if kept.requestId == invitee.requestId { kept.isMember = true }
                        return kept
                    })
                }
                guard await openChannels(to: invitee.handle, in: group),
                      (try? await repostDetails(of: group, includeAdmins: false)) != nil else { continue }
                forgetLinkInvitee(invitee.handle, in: invitee.room)
            default:
                forgetLinkInvitee(invitee.handle, in: invitee.room)
            }
        }
    }

    public func originalInviteURL(for linkId: String, now: Date = Date()) -> String? {
        guard !closed, let link = activeInviteLinks.values.lazy.flatMap({ $0 }).first(where: { $0.id == linkId }),
              let live = group(link.groupRoomId), live.room == link.groupRoomId, !stale.contains(live.room),
              !live.listingIncomplete, ownRole(in: live)?.manages == true,
              link.role == "member", link.hasEnded != true, link.revokedAt == nil,
              link.expiresAt > now, link.usesCount < link.maxUses else { return nil }
        return link.originalURL
    }

    /// Recheck at the tap, even when the row was drawn before a demotion.
    func copyableURL(for link: StoredCreatedInviteLink) async -> String? {
        guard activeInviteLinks[link.groupRoomId]?.contains(where: { $0.id == link.id }) == true,
              let url = originalInviteURL(for: link.id),
              let members = try? await rooms.freshMembers(of: link.groupRoomId),
              members.contains(where: {
                  !$0.isInvited && $0.username.lowercased() == ownUsername?.lowercased() && $0.level >= GroupRole.manageLevel
              }), originalInviteURL(for: link.id) == url else { return nil }
        if let account = inviteAccountID, let inviteKeychain {
            // Made here, or sent to this phone in the admins' room.
            guard inviteKeychain.originalURL(for: link.id, account: account) == url
                    || sharedInviteLinks[link.groupRoomId]?.contains(where: { $0.id == link.id && $0.originalURL == url }) == true
            else { return nil }
        }
        return url
    }

    @discardableResult
    public func createInviteLink(
        for shown: Group,
        ttl: GroupInviteTTL = .day,
        maxUses: GroupInviteMaxUses = .one,
        now: Date = Date()
    ) async throws -> StoredCreatedInviteLink {
        guard !closed else { throw GroupInviteServiceError.unavailable }
        guard let service = inviteService, let signer = inviteSigner else {
            throw GroupInviteServiceError.unavailable
        }
        guard let group = await current(shown) else {
            throw GroupInviteServiceError.failed("\(shown.name) didn't load just now. Try again in a moment.")
        }
        guard !stale.contains(group.room), !group.listingIncomplete else {
            throw GroupInviteServiceError.failed("\(group.name) didn't load just now. Try again in a moment.")
        }
        guard ownRole(in: group)?.manages == true else {
            throw GroupInviteServiceError.forbidden
        }

        try await signer.registerDeviceIfNeeded()
        let identity = try await signer.identity()
        let link = InviteLink.generate()
        let linkId = UUID().uuidString.lowercased()
        let nowSec = Int64(floor(now.timeIntervalSince1970))
        let expiresAtSec = nowSec + Int64(ttl.rawValue)
        let authorityGeneration: Int64 = 1

        let inviterName = ownUsername ?? Self.mxidLocalpart(identity.mxid) ?? identity.mxid
        let payload = InvitePreviewPayload(groupName: group.name, inviterName: inviterName)
        let (nonce, sealed) = try InviteLinkCrypto.sealPreview(
            payload,
            previewKey: link.previewKey,
            linkId: linkId,
            groupRoomId: group.room,
            creatorId: identity.userId.uuidString.lowercased(),
            creatorMxid: identity.mxid,
            role: "member",
            expiresAtSec: expiresAtSec,
            maxUses: maxUses.rawValue,
            authorityGeneration: authorityGeneration
        )

        let immutable = ImmutableLinkFields(
            linkId: linkId,
            groupRoomId: group.room,
            creatorId: identity.userId.uuidString.lowercased(),
            creatorMxid: identity.mxid,
            role: "member",
            expiresAtSec: expiresAtSec,
            maxUses: maxUses.rawValue,
            authorityGeneration: authorityGeneration,
            redemptionPub: link.redemptionPublicKey,
            previewNonce: nonce,
            sealedPreview: sealed
        )
        let createMsg = try InviteLinkCrypto.creatorSignedMessage(immutable)
        let creatorSig = try await signer.sign(createMsg)

        let created = try await service.create(CreateGroupInviteRequest(
            linkId: linkId,
            groupRoomId: group.room,
            role: "member",
            maxUses: maxUses.rawValue,
            ttlSeconds: ttl.rawValue,
            expiresAtSec: expiresAtSec,
            authorityGeneration: authorityGeneration,
            code: link.code,
            redemptionPub: link.redemptionPublicKey,
            creatorDevicePub: identity.devicePublicKey,
            sealedPreview: sealed,
            previewNonce: nonce,
            creatorSignature: creatorSig
        ))

        let expiresDate = InviteLinkCrypto.parseISO8601EpochSeconds(created.expiresAt)
            .map { Date(timeIntervalSince1970: TimeInterval($0)) }
            ?? Date(timeIntervalSince1970: TimeInterval(expiresAtSec))
        var stored = StoredCreatedInviteLink(
            id: created.id.lowercased(),
            groupRoomId: created.groupRoomId,
            role: created.role,
            maxUses: created.maxUses,
            usesCount: created.usesCount,
            authorityGeneration: created.authorityGeneration,
            expiresAt: expiresDate,
            createdAt: now,
            revokedAt: nil,
            originalURL: link.urlString
        )
        stored.shared = true
        if let account = inviteAccountID, let keychain = inviteKeychain {
            keychain.saveCreatedLink(stored, account: account)
            activeInviteLinks[group.room] = keychain.createdLinks(account: account, groupRoomId: group.room, now: now)
        } else {
            var currentLinks = activeInviteLinks[group.room] ?? []
            currentLinks.insert(stored, at: 0)
            activeInviteLinks[group.room] = currentLinks
        }
        await syncLinkKeys(in: group.room, now: now)
        return stored
    }

    public func revokeInviteLink(_ link: StoredCreatedInviteLink, in group: Group, now: Date = Date()) async throws {
        guard !closed, let service = inviteService else {
            throw GroupInviteServiceError.unavailable
        }
        guard ownRole(in: group)?.manages == true else {
            throw GroupInviteServiceError.forbidden
        }
        _ = try await service.revoke(linkId: link.id, groupRoomId: group.room)
        // Kept as revoked, so reading the admins' room again doesn't bring it back.
        if let index = sharedInviteLinks[group.room]?.firstIndex(where: { $0.id == link.id }) {
            sharedInviteLinks[group.room]?[index].revokedAt = now
        }
        if let account = inviteAccountID, let keychain = inviteKeychain {
            keychain.markRevoked(linkId: link.id, account: account)
            activeInviteLinks[group.room] = shownLinks(in: group.room, keychain: keychain, account: account, now: now)
        } else {
            activeInviteLinks[group.room] = (activeInviteLinks[group.room] ?? []).filter { $0.id != link.id }
        }
        await linkRevoked(link.id, in: self.group(group.room) ?? group)
    }

    // MARK: Applicant — Lookup, Ask to Join, Status

    public func lookupInviteLink(from rawInput: String, now: Date = Date()) async throws -> LookedUpInvitePreview {
        guard let parsed = InviteLink.parse(rawInput) else {
            throw GroupInviteServiceError.unusableCode
        }
        guard let service = inviteService else {
            throw GroupInviteServiceError.unavailable
        }
        let serverLink = try await service.lookup(code: parsed.code)
        let nowSec = Int64(floor(now.timeIntervalSince1970))

        guard serverLink.role == "member",
              serverLink.signedFieldsVersion == 1,
              serverLink.authorityGeneration >= 1,
              serverLink.redemptionPub.count == 32,
              serverLink.creatorDevicePub.count == 32,
              serverLink.previewNonce.count == 12,
              serverLink.sealedPreview.count >= 16,
              serverLink.expiresAtSec > nowSec,
              InviteLinkCrypto.constantTimeEqual(parsed.redemptionPublicKey, serverLink.redemptionPub) else {
            throw GroupInviteServiceError.unusableCode
        }

        let hasLiveRequest = serverLink.myRequest.map { $0.status != "cancelled" && $0.status != "expired" } ?? false
        guard serverLink.usesCount < serverLink.maxUses || hasLiveRequest else {
            throw GroupInviteServiceError.unusableCode
        }

        let createMsg: Data
        let preview: InvitePreviewPayload
        do {
            createMsg = try InviteLinkCrypto.creatorSignedMessage(serverLink.immutableFields)
            guard InviteLinkCrypto.verifyEd25519(
                signature: serverLink.creatorSignature,
                message: createMsg,
                publicKey: serverLink.creatorDevicePub
            ) else {
                throw GroupInviteServiceError.unusableCode
            }
            preview = try InviteLinkCrypto.openPreview(
                nonce: serverLink.previewNonce,
                sealed: serverLink.sealedPreview,
                previewKey: parsed.previewKey,
                linkId: serverLink.id,
                groupRoomId: serverLink.groupRoomId,
                creatorId: serverLink.creatorId,
                creatorMxid: serverLink.creatorMxid,
                role: serverLink.role,
                expiresAtSec: serverLink.expiresAtSec,
                maxUses: serverLink.maxUses,
                authorityGeneration: serverLink.authorityGeneration
            )
        } catch {
            throw GroupInviteServiceError.unusableCode
        }

        var existing: PersistedJoinRequest?
        if let account = inviteAccountID, let keychain = inviteKeychain {
            existing = keychain.joinRequest(account: account, linkId: serverLink.id)
        }
        return LookedUpInvitePreview(
            parsedLink: parsed,
            serverLink: serverLink,
            preview: preview,
            existingRequest: existing
        )
    }

    @discardableResult
    public func askToJoin(_ lookedUp: LookedUpInvitePreview, now: Date = Date()) async throws -> PersistedJoinRequest {
        let link = lookedUp.serverLink
        let key = link.id.lowercased()
        guard !lookedUp.isUsedUp, !lookedUp.isAsked, link.role == "member",
              link.expiresAtSec > Int64(now.timeIntervalSince1970), link.usesCount < link.maxUses,
              !pendingJoinRequests.contains(where: { $0.linkId.lowercased() == key && $0.status != "staged" }),
              redeemingLinks.insert(key).inserted else { throw GroupInviteServiceError.unusableCode }
        defer { redeemingLinks.remove(key) }
        guard !closed else { throw GroupInviteServiceError.unavailable }
        guard let service = inviteService, let signer = inviteSigner else {
            throw GroupInviteServiceError.unavailable
        }
        try await signer.registerDeviceIfNeeded()
        let identity = try await signer.identity()
        guard identity.userId.uuidString.lowercased() != lookedUp.serverLink.creatorId.lowercased() else {
            throw GroupInviteServiceError.unusableCode
        }

        let nowSec = Int64(floor(now.timeIntervalSince1970))
        let authHash = try InviteLinkCrypto.computeAuthHash(lookedUp.serverLink.immutableFields)

        // Persist the request ID, challenge, and deadline locally BEFORE calling redeem so an
        // uncertain network outcome retries with the exact same idempotency payload and receipt.
        let staged: PersistedJoinRequest
        if let account = inviteAccountID,
           let keychain = inviteKeychain,
           let existing = keychain.joinRequest(account: account, linkId: lookedUp.serverLink.id),
           existing.status != "cancelled",
           existing.status != "expired",
           InviteLinkCrypto.constantTimeEqual(existing.authHash, authHash),
           existing.proofDeadlineSec > nowSec + 30 {
            var answered = existing
            answered.joinsByItself = true
            keychain.saveJoinRequest(answered, account: account)
            staged = answered
        } else {
            let requestId = UUID().uuidString.lowercased()
            let challenge = UUID().uuidString.lowercased() + "-" + UUID().uuidString.lowercased()
            let proofDeadlineSec = nowSec + 300
            let expiresDate = Date(timeIntervalSince1970: TimeInterval(lookedUp.serverLink.expiresAtSec))
            let newRequest = PersistedJoinRequest(
                id: requestId,
                linkId: lookedUp.serverLink.id.lowercased(),
                groupRoomId: lookedUp.serverLink.groupRoomId,
                code: lookedUp.parsedLink.code,
                authHash: authHash,
                challenge: challenge,
                proofDeadlineSec: proofDeadlineSec,
                status: "staged",
                receipt: nil,
                senderMxid: nil,
                groupInviteEventId: nil,
                groupName: lookedUp.preview.groupName,
                creatorHandle: lookedUp.serverLink.creatorHandle,
                createdAt: now,
                expiresAt: expiresDate,
                joinsByItself: true
            )
            if let account = inviteAccountID, let keychain = inviteKeychain {
                keychain.saveJoinRequest(newRequest, account: account)
                pendingJoinRequests = keychain.joinRequests(account: account, now: now)
            }
            staged = newRequest
        }

        let proofFields = RedeemProofFields(
            authHash: staged.authHash,
            requestId: staged.id,
            applicantId: identity.userId.uuidString.lowercased(),
            applicantMxid: identity.mxid,
            challenge: staged.challenge,
            proofDeadlineSec: staged.proofDeadlineSec
        )
        let seedMsg = try InviteLinkCrypto.redeemSignedMessage(
            purpose: InviteLinkCrypto.redeemSeedPurpose,
            fields: proofFields
        )
        let deviceMsg = try InviteLinkCrypto.redeemSignedMessage(
            purpose: InviteLinkCrypto.redeemDevicePurpose,
            fields: proofFields
        )
        let seedProof = try InviteLinkCrypto.signEd25519(
            message: seedMsg,
            privateKey: lookedUp.parsedLink.redemptionPrivateKey
        )
        let deviceProof = try await signer.sign(deviceMsg)

        let result = try await service.redeem(RedeemGroupInviteRequest(
            code: lookedUp.parsedLink.code,
            requestId: staged.id,
            applicantDevicePub: identity.devicePublicKey,
            authHash: staged.authHash,
            challenge: staged.challenge,
            proofDeadlineSec: staged.proofDeadlineSec,
            redemptionProof: seedProof,
            deviceProof: deviceProof
        ))

        var updated = staged
        updated.status = result.status
        updated.receipt = result.receipt
        if let account = inviteAccountID, let keychain = inviteKeychain {
            keychain.saveJoinRequest(updated, account: account)
            pendingJoinRequests = keychain.joinRequests(account: account, now: now)
        }
        return updated
    }

    func refreshApplicantStatusesIfNeeded(now: Date = Date()) async {
        guard let service = inviteService, let account = inviteAccountID, let keychain = inviteKeychain else {
            return
        }
        var current = keychain.joinRequests(account: account, now: now)
        pendingJoinRequests = current
        guard current.contains(where: { !$0.isTerminal }) else { return }
        guard let remote = try? await service.status(requestId: nil) else { return }
        // Read again: they may have answered while this waited.
        current = keychain.joinRequests(account: account, now: now)
        let byId = Dictionary(remote.map { ($0.requestId.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        for idx in current.indices {
            if let match = byId[current[idx].id.lowercased()] {
                current[idx].status = match.status
                current[idx].receipt = match.receipt
                current[idx].senderMxid = match.senderMxid ?? current[idx].senderMxid
                current[idx].groupInviteEventId = match.groupInviteEventId ?? current[idx].groupInviteEventId
                keychain.saveJoinRequest(current[idx], account: account)
            }
        }
        pendingJoinRequests = keychain.joinRequests(account: account, now: now)
    }

    /// Declined, or in: the answer they gave is used up, so a later invitation to the same group asks again.
    func forgetAsking(in room: String) {
        for request in pendingJoinRequests where request.groupRoomId == room && request.joinsByItself == true {
            var answered = request
            answered.joinsByItself = nil
            if let account = inviteAccountID, let keychain = inviteKeychain { keychain.saveJoinRequest(answered, account: account) }
            if let index = pendingJoinRequests.firstIndex(where: { $0.id == request.id }) { pendingJoinRequests[index] = answered }
        }
        for (invite, link) in verifiedLinkInvites where invite.room == room { verifiedLinkInvites[invite] = { var link = link; link.joinsByItself = nil; return link }() }
    }

    /// Whether pressing Join on a link already answered this invitation: their own request, which the server says it came from.
    func hasAnswered(_ invite: SharedRoomInvite) -> Bool {
        guard let link = verifiedLinkInvites[invite], link.joinsByItself == true, link.status == "invited",
              let sender = link.senderMxid.flatMap(Self.mxidLocalpart) else { return false }
        return sender.lowercased() == invite.inviter?.lowercased()
    }

    func matchTrackedLinkInvite(for invite: SharedRoomInvite) async -> PersistedJoinRequest? {
        guard let inviterHandle = invite.inviter?.lowercased(), !inviterHandle.isEmpty else { return nil }
        if let account = inviteAccountID, let keychain = inviteKeychain {
            pendingJoinRequests = keychain.joinRequests(account: account)
        }
        var candidates = pendingJoinRequests.filter {
            $0.groupRoomId == invite.room && !$0.isTerminal
        }
        if candidates.contains(where: { $0.senderMxid == nil }), let service = inviteService {
            if let remote = try? await service.status(requestId: nil) {
                for row in remote {
                    if let idx = candidates.firstIndex(where: { $0.id.lowercased() == row.requestId.lowercased() }) {
                        candidates[idx].status = row.status
                        candidates[idx].senderMxid = row.senderMxid
                        candidates[idx].groupInviteEventId = row.groupInviteEventId
                        // They may have declined while this waited.
                        candidates[idx].joinsByItself = pendingJoinRequests.first { $0.id == candidates[idx].id }?.joinsByItself
                        if let account = inviteAccountID, let keychain = inviteKeychain {
                            keychain.saveJoinRequest(candidates[idx], account: account)
                        }
                    }
                }
                if let account = inviteAccountID, let keychain = inviteKeychain {
                    pendingJoinRequests = keychain.joinRequests(account: account)
                }
            }
        }
        return candidates.first { req in
            guard req.status == "invited" || req.status == "claimed" || req.status == "pending" else { return false }
            if let senderMxid = req.senderMxid, let sender = Self.mxidLocalpart(senderMxid)?.lowercased() {
                return sender == inviterHandle
            }
            return req.creatorHandle.lowercased() == inviterHandle
        }
    }

    // MARK: Admin Background Processing

    /// Processes claimed link requests for manageable groups: verifies all signatures/bindings, reconciles
    /// Matrix state, sends group-room-only invites (never granting Member before manual join), grants
    /// Member + eligible channels after confirmed join, and completes with the lease generation.
    public func processClaimedInviteRequests(now: Date = Date()) async {
        guard !processingClaimedInvites, !closed,
              let service = inviteService, let signer = inviteSigner else {
            return
        }
        processingClaimedInvites = true
        processingInviteLinks = true
        defer {
            processingClaimedInvites = false
            processingInviteLinks = false
        }

        await claimInviteRequests(now: now, service: service, signer: signer)
        await finishLinkInvitees()
        for group in groups { await syncLinkKeys(in: group.room, now: now) }
    }

    private func claimInviteRequests(now: Date, service: any GroupInviteService, signer: any GroupInviteSigner) async {
        guard let ownIdentity = try? await signer.identity() else { return }
        let manageableGroups = groups.filter {
            ownRole(in: $0)?.manages == true && !stale.contains($0.room) && !$0.listingIncomplete
        }

        for group in manageableGroups {
            guard !closed else { return }
            let claimed: [ClaimedJoinRequest]
            do {
                claimed = try await service.claim(groupRoomId: group.room, leaseSeconds: 60)
            } catch {
                continue
            }
            guard !claimed.isEmpty else { continue }

            for req in claimed {
                guard !closed else { return }
                await processSingleClaimedRequest(req, in: group.room, ownIdentity: ownIdentity, service: service, now: now)
            }
        }
    }

    private func processSingleClaimedRequest(
        _ req: ClaimedJoinRequest,
        in roomId: String,
        ownIdentity: GroupInviteIdentity,
        service: any GroupInviteService,
        now: Date
    ) async {
        // Re-read authoritative group history right before acting so stale/demoted state stops immediately.
        guard let latestHistory = try? await rooms.history(of: roomId),
              let latestGroup = readGroup(latestHistory, room: roomId),
              !latestGroup.listingIncomplete,
              ownRole(in: latestGroup)?.manages == true else {
            return
        }

        guard verifyClaimedRequest(req, in: latestGroup, now: now) else {
            _ = try? await service.complete(
                requestId: req.requestId,
                groupRoomId: latestGroup.room,
                leaseGeneration: req.leaseGeneration,
                outcome: .cancelled,
                groupInviteEventId: nil,
                historyCheckpoint: "invalid-proofs"
            )
            return
        }

        guard let applicantHandle = Self.mxidLocalpart(req.applicantMxid) else {
            _ = try? await service.complete(
                requestId: req.requestId,
                groupRoomId: latestGroup.room,
                leaseGeneration: req.leaseGeneration,
                outcome: .cancelled,
                groupInviteEventId: nil,
                historyCheckpoint: "invalid-mxid"
            )
            return
        }

        let state: GroupRoomMemberState?
        do {
            state = try await rooms.roomMemberState(for: req.applicantMxid, in: latestGroup.room)
        } catch {
            return
        }
        await reconcileAndAdvance(
            req: req,
            state: state,
            applicantHandle: applicantHandle,
            group: latestGroup,
            ownIdentity: ownIdentity,
            service: service
        )
    }

    private func verifyClaimedRequest(_ req: ClaimedJoinRequest, in group: Group, now: Date) -> Bool {
        let nowSec = Int64(floor(now.timeIntervalSince1970))
        guard req.groupRoomId == group.room,
              req.role == "member",
              req.signedFieldsVersion == 1,
              req.authorityGeneration >= 1,
              req.expiresAtSec > nowSec,
              !req.receipt.isEmpty,
              req.creatorId.lowercased() != req.applicantId.lowercased(),
              req.creatorMxid.lowercased() != req.applicantMxid.lowercased() else {
            return false
        }
        // Creator must still have admin/owner authority in the group roster.
        guard let creatorHandle = Self.mxidLocalpart(req.creatorMxid),
              group.role(of: creatorHandle)?.manages == true else {
            return false
        }
        do {
            let immutable = req.immutableFields
            let createMsg = try InviteLinkCrypto.creatorSignedMessage(immutable)
            guard InviteLinkCrypto.verifyEd25519(
                signature: req.creatorSignature,
                message: createMsg,
                publicKey: req.creatorDevicePub
            ) else {
                return false
            }
            let expectedHash = try InviteLinkCrypto.computeAuthHash(immutable)
            guard InviteLinkCrypto.constantTimeEqual(req.authHash, expectedHash) else {
                return false
            }
            let proofFields = req.redeemProofFields
            let seedMsg = try InviteLinkCrypto.redeemSignedMessage(
                purpose: InviteLinkCrypto.redeemSeedPurpose,
                fields: proofFields
            )
            let deviceMsg = try InviteLinkCrypto.redeemSignedMessage(
                purpose: InviteLinkCrypto.redeemDevicePurpose,
                fields: proofFields
            )
            let seedValid = InviteLinkCrypto.verifyEd25519(
                signature: req.redemptionProof,
                message: seedMsg,
                publicKey: req.redemptionPub
            )
            let deviceValid = InviteLinkCrypto.verifyEd25519(
                signature: req.deviceProof,
                message: deviceMsg,
                publicKey: req.applicantDevicePub
            )
            return seedValid && deviceValid
        } catch {
            return false
        }
    }

    private func reconcileAndAdvance(
        req: ClaimedJoinRequest,
        state: GroupRoomMemberState?,
        applicantHandle: String,
        group: Group,
        ownIdentity: GroupInviteIdentity,
        service: any GroupInviteService
    ) async {
        // Banned applicants can never be re-invited.
        if state?.membership == "ban" {
            _ = try? await service.complete(
                requestId: req.requestId,
                groupRoomId: group.room,
                leaseGeneration: req.leaseGeneration,
                outcome: .cancelled,
                groupInviteEventId: nil,
                historyCheckpoint: "banned"
            )
            return
        }

        // Pre-existing member or unrelated pending invite: never alter existing roles or act on unrelated invites.
        if req.status == "claimed" && (state?.membership == "join" || state?.membership == "invite") {
            _ = try? await service.complete(
                requestId: req.requestId,
                groupRoomId: group.room,
                leaseGeneration: req.leaseGeneration,
                outcome: .cancelled,
                groupInviteEventId: nil,
                historyCheckpoint: state?.membership == "join" ? "already-member" : "unrelated-invite"
            )
            return
        }

        // Previously invited via link, now declined or withdrawn before joining.
        if req.status == "invited" && (state == nil || state?.membership == "leave") {
            _ = try? await service.complete(
                requestId: req.requestId,
                groupRoomId: group.room,
                leaseGeneration: req.leaseGeneration,
                outcome: .cancelled,
                groupInviteEventId: nil,
                historyCheckpoint: "declined-or-withdrawn"
            )
            return
        }

        // Pending link invite already waiting for the applicant to manually tap Join.
        if req.status == "invited" && state?.membership == "invite" {
            if let expectedEvent = req.groupInviteEventId,
               let actualEvent = state?.eventId,
               actualEvent != expectedEvent {
                _ = try? await service.complete(
                    requestId: req.requestId,
                    groupRoomId: group.room,
                    leaseGeneration: req.leaseGeneration,
                    outcome: .cancelled,
                    groupInviteEventId: nil,
                    historyCheckpoint: "mismatched-invite-event"
                )
            } else {
                remember(req, handle: applicantHandle, in: group.room, event: state?.eventId)
            }
            return
        }

        // Applicant confirmed joined after link invite: promote to Member(50) and deliver channels.
        if state?.membership == "join" && (req.status == "invited" || req.groupInviteEventId != nil) {
            // They came in on a later invitation, such as one another admin sent, so what that one gave stands.
            if let expected = req.groupInviteEventId, let state, Self.tookAnother(than: expected, state) {
                forgetLinkInvitee(applicantHandle, in: group.room)
                _ = try? await service.complete(
                    requestId: req.requestId,
                    groupRoomId: group.room,
                    leaseGeneration: req.leaseGeneration,
                    outcome: .cancelled,
                    groupInviteEventId: nil,
                    historyCheckpoint: "mismatched-invite-event"
                )
                return
            }
            await finalizeJoinedMember(
                req: req,
                state: state,
                applicantHandle: applicantHandle,
                group: group,
                service: service
            )
            return
        }

        // Initial invite delivery: send group-room-only invite with zero power level (manual acceptance).
        if req.status == "claimed" && (state == nil || state?.membership == "leave") {
            guard await rooms.isRoomEncrypted(group.room) else {
                _ = try? await service.complete(
                    requestId: req.requestId,
                    groupRoomId: group.room,
                    leaseGeneration: req.leaseGeneration,
                    outcome: .cancelled,
                    groupInviteEventId: nil,
                    historyCheckpoint: "room-not-encrypted"
                )
                return
            }

            // Re-check latest local admin authority right before sending the Matrix invite.
            guard let liveHistory = try? await rooms.history(of: group.room),
                  let liveGroup = readGroup(liveHistory, room: group.room),
                  !liveGroup.listingIncomplete,
                  ownRole(in: liveGroup)?.manages == true,
                  let creatorHandle = Self.mxidLocalpart(req.creatorMxid),
                  liveGroup.role(of: creatorHandle)?.manages == true else {
                return
            }

            // A role from an earlier time in the group doesn't come back with them, and neither does a level.
            if liveGroup.roles.everExisted {
                guard liveGroup.roles.removed[applicantHandle.lowercased()] == nil,
                      (try? await endEarlierRole(of: applicantHandle.lowercased(), in: liveGroup)) != nil else { return }
            }
            guard await hasNoOldLevel(applicantHandle, mxid: req.applicantMxid, state: state, in: liveGroup.room) else { return }

            let eventId: String
            do {
                eventId = try await rooms.inviteViaLink(
                    req.applicantMxid,
                    to: liveGroup.room,
                    receipt: req.receipt,
                    linkId: req.linkId,
                    requestId: req.requestId
                )
            } catch {
                // Reconcile if another worker or partial send already placed the invite on Matrix.
                if let reconciled = try? await rooms.roomMemberState(for: req.applicantMxid, in: liveGroup.room),
                   reconciled.membership == "invite",
                   reconciled.sender == ownIdentity.mxid,
                   let foundEvent = reconciled.eventId {
                    await confirmInvite(foundEvent, for: req, handle: applicantHandle, in: liveGroup.room, as: "reconciled-invite", with: service, own: ownIdentity.mxid)
                }
                return
            }

            await confirmInvite(eventId, for: req, handle: applicantHandle, in: liveGroup.room, as: "group-invited", with: service, own: ownIdentity.mxid)
        }
    }

    /// Whether someone joined with a different invitation from the one a link sent.
    static func tookAnother(than sent: String, _ state: GroupRoomMemberState) -> Bool {
        state.previousMembership == "invite" && state.previousEventId.map { $0 != sent } == true
    }

    /// Tells the server an invitation went out. Only once it agrees is the person remembered as coming by the link.
    private func confirmInvite(
        _ event: String, for req: ClaimedJoinRequest, handle: String, in room: String, as checkpoint: String, with service: any GroupInviteService,
        own: String
    ) async {
        do {
            _ = try await service.complete(
                requestId: req.requestId,
                groupRoomId: room,
                leaseGeneration: req.leaseGeneration,
                outcome: .invited,
                groupInviteEventId: event,
                historyCheckpoint: checkpoint
            )
            remember(req, handle: handle, in: room, event: event)
        } catch GroupInviteServiceError.unusableCode, GroupInviteServiceError.forbidden,
                GroupInviteServiceError.staleLease, GroupInviteServiceError.terminalOutcome {
            // Link was revoked/expired or our lease was superseded while sending; withdraw if still pending.
            forgetLinkInvitee(handle, in: room)
            if let now = try? await rooms.roomMemberState(for: req.applicantMxid, in: room),
               now.membership == "invite",
               now.sender == own,
               // Never a newer invitation this person sent them by hand.
               now.eventId == nil || now.eventId == event {
                _ = await removeAndCheck(handle, from: room)
            }
        } catch {
            // Lease remains on `.claimed`; the next claim finds the invitation and tries again.
        }
    }

    /// Leaving keeps a person's level, so a former admin would come back as one. It's lowered first, and checked.
    /// An admin can't lower another admin, so that request waits for the owner's phone.
    func hasNoOldLevel(_ username: String, mxid: String, state: GroupRoomMemberState?, in room: String) async -> Bool {
        guard let state, state.powerLevel > 0 else { return true }
        try? await rooms.setLevel(0, for: username, in: room)
        guard let now = try? await rooms.roomMemberState(for: mxid, in: room) else { return false }
        return now.powerLevel == 0 && now.membership != "join" && now.membership != "invite"
    }

    /// A link only ever makes a Member, or what a custom role given since allows. Any more is from before, or from an app
    /// that didn't lower it, so it's taken back. Says whether this phone changed it, or nil while it isn't right: an admin
    /// can't lower another, so that waits for the owner's phone.
    func makeLinkMember(_ username: String, mxid: String, in room: String) async -> Bool? {
        let member = GroupRole.member.rawValue
        guard let history = try? await rooms.historyForAccessCheck(of: room), let group = readGroup(history, room: room),
              !group.listingIncomplete, !group.roles.isIncomplete,
              let state = try? await rooms.roomMemberState(for: mxid, in: room) else { return nil }
        let most = max(member, group.roles.role(group.roles.assigned[username.lowercased()])?.groupLevel ?? member)
        if (member...most).contains(state.powerLevel) { return false }
        guard (try? await rooms.setLevel(member, for: username, in: room)) != nil,
              let now = try? await rooms.roomMemberState(for: mxid, in: room), now.powerLevel == member else { return nil }
        return true
    }

    private func finalizeJoinedMember(
        req: ClaimedJoinRequest,
        state: GroupRoomMemberState?,
        applicantHandle: String,
        group: Group,
        service: any GroupInviteService
    ) async {
        guard unchecked(in: group).isEmpty, !group.listingIncomplete, !group.roles.isIncomplete else { return }
        guard await rooms.isRoomEncrypted(group.room) else { return }

        // Once only: more than that later is something the owner or an admin gave them on purpose.
        var promotedHere = false
        if !linkMembersMade.contains(req.requestId) {
            guard let changed = await makeLinkMember(applicantHandle, mxid: req.applicantMxid, in: group.room) else { return }
            promotedHere = changed
            linkMembersMade.insert(req.requestId)
        }

        // Leave lease at `.invited` so next cycle retries missing channels.
        guard await openChannels(to: applicantHandle.lowercased(), in: group) else { return }

        // Confirm applicant remained joined during channel invites; otherwise roll back channel invites.
        let confirmed: GroupRoomMemberState?
        do {
            confirmed = try await rooms.roomMemberState(for: req.applicantMxid, in: group.room)
        } catch {
            return
        }
        guard confirmed?.membership == "join" else {
            for channel in channels(of: group) where channel.kind != .adminWiki {
                _ = await removeAndCheck(applicantHandle, from: channel.room)
            }
            if promotedHere {
                try? await rooms.setLevel(0, for: applicantHandle, in: group.room)
            }
            _ = try? await service.complete(
                requestId: req.requestId,
                groupRoomId: group.room,
                leaseGeneration: req.leaseGeneration,
                outcome: .cancelled,
                groupInviteEventId: nil,
                historyCheckpoint: "departed-mid-delivery"
            )
            return
        }

        do {
            try await repostDetails(of: group, includeAdmins: false)
        } catch {
            return
        }
        _ = try? await service.complete(
            requestId: req.requestId,
            groupRoomId: group.room,
            leaseGeneration: req.leaseGeneration,
            outcome: .completed,
            groupInviteEventId: state?.eventId ?? req.groupInviteEventId,
            historyCheckpoint: "channels-delivered"
        )
        forgetLinkInvitee(applicantHandle, in: group.room)
    }

    /// Invites someone who joined by link into the channels their role opens, at its level: the same plan settling
    /// roles uses. False if it has to be tried again.
    func openChannels(to handle: String, in group: Group) async -> Bool {
        for channel in channels(of: group) where channel.kind != .adminWiki {
            guard await rooms.isRoomEncrypted(channel.room) else { continue }
            do {
                let members = try await rooms.members(of: channel.room)
                if !members.contains(where: { $0.username.lowercased() == handle }) {
                    // An admin may have given them a role, or taken them out, since the last channel.
                    guard let now = readGroup(try await rooms.historyForAccessCheck(of: group.room), room: group.room), !now.listingIncomplete,
                          !now.roles.isIncomplete,
                          let person = now.members.first(where: { $0.username.lowercased() == handle }),
                          person.role >= .member else { return false }
                    guard !now.roles.isLeaving(handle),
                          let level = GroupRolePlan.channelLevel(person.customRole, in: channel.room) else { continue }
                    try await rooms.invite(handle, level: level, to: channel.room)
                }
                try await rooms.post(GroupPost.binding(to: group.room, kind: channel.kind).encoded(), to: channel.room)
            } catch {
                return false
            }
        }
        return true
    }
}
