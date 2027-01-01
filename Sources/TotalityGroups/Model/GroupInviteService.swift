import Foundation
import TotalityCore

/// Identity details required for creator and applicant Ed25519 link proofs.
public struct GroupInviteIdentity: Sendable, Equatable {
    public let userId: UUID
    public let mxid: String
    public let devicePublicKey: Data

    public init(userId: UUID, mxid: String, devicePublicKey: Data) {
        self.userId = userId
        self.mxid = mxid
        self.devicePublicKey = devicePublicKey
    }
}

/// Abstracts device-key signing so `TotalityGroups` never imports `TotalityAccount`.
public protocol GroupInviteSigner: Sendable {
    func identity() async throws -> GroupInviteIdentity
    func registerDeviceIfNeeded() async throws
    func sign(_ message: Data) async throws -> Data
}

public enum GroupInviteTTL: Int, CaseIterable, Codable, Sendable, Identifiable {
    case day = 86_400
    case week = 604_800
    case month = 2_592_000

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .day: "24 hours"
        case .week: "7 days"
        case .month: "30 days"
        }
    }
}

public enum GroupInviteMaxUses: Int, CaseIterable, Codable, Sendable, Identifiable {
    case one = 1
    case five = 5
    case twentyFive = 25

    public var id: Int { rawValue }

    public var label: String {
        "\(rawValue)"
    }
}

public enum GroupInviteServiceError: Error, Sendable, Equatable, LocalizedError {
    case unusableCode
    case limitReached
    case forbidden
    case staleLease
    case terminalOutcome
    case notFound
    case offline
    case unavailable
    case invalidResponse
    case failed(String)

    public static let unusableCodeMessage = "This invite link isn't working. Ask whoever sent it for a new one."

    /// What to tell the person who makes or manages links, who has nobody to ask for a new one.
    public static func managing(_ error: any Error, otherwise: String) -> String {
        switch error as? GroupInviteServiceError {
        // The app's own sentences have spaces; the server's codes don't.
        case .failed(let said) where said.contains(" "): said
        case nil, .failed, .unusableCode, .invalidResponse: otherwise
        case let known?: known.errorDescription ?? otherwise
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unusableCode:
            Self.unusableCodeMessage
        case .limitReached:
            "Too many invite requests right now. Try again later."
        case .forbidden:
            "Only group owners and admins can manage invite links."
        case .staleLease, .terminalOutcome, .notFound:
            "That invite request is no longer active."
        case .offline:
            "You're offline. Try again once connected."
        case .unavailable:
            "Invite service isn't available right now."
        case .invalidResponse, .failed:
            Self.unusableCodeMessage
        }
    }
}

public struct CreateGroupInviteRequest: Sendable, Equatable {
    public let linkId: String
    public let groupRoomId: String
    public let role: String
    public let maxUses: Int
    public let ttlSeconds: Int
    public let expiresAtSec: Int64
    public let authorityGeneration: Int64
    public let code: Data
    public let redemptionPub: Data
    public let creatorDevicePub: Data
    public let sealedPreview: Data
    public let previewNonce: Data
    public let creatorSignature: Data

    public init(
        linkId: String,
        groupRoomId: String,
        role: String = "member",
        maxUses: Int,
        ttlSeconds: Int,
        expiresAtSec: Int64,
        authorityGeneration: Int64,
        code: Data,
        redemptionPub: Data,
        creatorDevicePub: Data,
        sealedPreview: Data,
        previewNonce: Data,
        creatorSignature: Data
    ) {
        self.linkId = linkId
        self.groupRoomId = groupRoomId
        self.role = role
        self.maxUses = maxUses
        self.ttlSeconds = ttlSeconds
        self.expiresAtSec = expiresAtSec
        self.authorityGeneration = authorityGeneration
        self.code = code
        self.redemptionPub = redemptionPub
        self.creatorDevicePub = creatorDevicePub
        self.sealedPreview = sealedPreview
        self.previewNonce = previewNonce
        self.creatorSignature = creatorSignature
    }
}

public struct CreatedGroupInviteRecord: Codable, Sendable, Equatable {
    public let id: String
    public let ownerId: String
    public let groupRoomId: String
    public let creatorMxid: String
    public let role: String
    public let maxUses: Int
    public let usesCount: Int
    public let authorityGeneration: Int64
    public let expiresAt: String
    public let activatedAt: String
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case ownerId = "owner_id"
        case groupRoomId = "group_room_id"
        case creatorMxid = "creator_mxid"
        case role
        case maxUses = "max_uses"
        case usesCount = "uses_count"
        case authorityGeneration = "authority_generation"
        case expiresAt = "expires_at"
        case activatedAt = "activated_at"
        case createdAt = "created_at"
    }

    public init(
        id: String,
        ownerId: String,
        groupRoomId: String,
        creatorMxid: String,
        role: String,
        maxUses: Int,
        usesCount: Int,
        authorityGeneration: Int64,
        expiresAt: String,
        activatedAt: String,
        createdAt: String
    ) {
        self.id = id
        self.ownerId = ownerId
        self.groupRoomId = groupRoomId
        self.creatorMxid = creatorMxid
        self.role = role
        self.maxUses = maxUses
        self.usesCount = usesCount
        self.authorityGeneration = authorityGeneration
        self.expiresAt = expiresAt
        self.activatedAt = activatedAt
        self.createdAt = createdAt
    }
}

public struct InviteRequestSummary: Codable, Sendable, Equatable {
    public let id: String
    public let status: String

    public init(id: String, status: String) {
        self.id = id
        self.status = status
    }
}

public struct LookedUpInviteLink: Sendable, Equatable {
    public let id: String
    public let groupRoomId: String
    public let creatorId: String
    public let creatorHandle: String
    public let creatorMxid: String
    public let role: String
    public let maxUses: Int
    public let usesCount: Int
    public let authorityGeneration: Int64
    public let redemptionPub: Data
    public let creatorDevicePub: Data
    public let sealedPreview: Data
    public let previewNonce: Data
    public let creatorSignature: Data
    public let signedFieldsVersion: Int
    public let expiresAt: String
    public let expiresAtSec: Int64
    public let myRequest: InviteRequestSummary?

    public init(
        id: String,
        groupRoomId: String,
        creatorId: String,
        creatorHandle: String,
        creatorMxid: String,
        role: String,
        maxUses: Int,
        usesCount: Int,
        authorityGeneration: Int64,
        redemptionPub: Data,
        creatorDevicePub: Data,
        sealedPreview: Data,
        previewNonce: Data,
        creatorSignature: Data,
        signedFieldsVersion: Int,
        expiresAt: String,
        expiresAtSec: Int64,
        myRequest: InviteRequestSummary?
    ) {
        self.id = id
        self.groupRoomId = groupRoomId
        self.creatorId = creatorId
        self.creatorHandle = creatorHandle
        self.creatorMxid = creatorMxid
        self.role = role
        self.maxUses = maxUses
        self.usesCount = usesCount
        self.authorityGeneration = authorityGeneration
        self.redemptionPub = redemptionPub
        self.creatorDevicePub = creatorDevicePub
        self.sealedPreview = sealedPreview
        self.previewNonce = previewNonce
        self.creatorSignature = creatorSignature
        self.signedFieldsVersion = signedFieldsVersion
        self.expiresAt = expiresAt
        self.expiresAtSec = expiresAtSec
        self.myRequest = myRequest
    }

    public var immutableFields: ImmutableLinkFields {
        ImmutableLinkFields(
            linkId: id,
            groupRoomId: groupRoomId,
            creatorId: creatorId,
            creatorMxid: creatorMxid,
            role: role,
            expiresAtSec: expiresAtSec,
            maxUses: maxUses,
            authorityGeneration: authorityGeneration,
            redemptionPub: redemptionPub,
            previewNonce: previewNonce,
            sealedPreview: sealedPreview
        )
    }
}

public struct RedeemGroupInviteRequest: Sendable, Equatable {
    public let code: Data
    public let requestId: String
    public let applicantDevicePub: Data
    public let authHash: Data
    public let challenge: String
    public let proofDeadlineSec: Int64
    public let redemptionProof: Data
    public let deviceProof: Data

    public init(
        code: Data,
        requestId: String,
        applicantDevicePub: Data,
        authHash: Data,
        challenge: String,
        proofDeadlineSec: Int64,
        redemptionProof: Data,
        deviceProof: Data
    ) {
        self.code = code
        self.requestId = requestId
        self.applicantDevicePub = applicantDevicePub
        self.authHash = authHash
        self.challenge = challenge
        self.proofDeadlineSec = proofDeadlineSec
        self.redemptionProof = redemptionProof
        self.deviceProof = deviceProof
    }
}

public struct RedeemGroupInviteResult: Codable, Sendable, Equatable {
    public let requestId: String
    public let linkId: String
    public let groupRoomId: String
    public let status: String
    public let receipt: String
    public let usesCount: Int
    public let maxUses: Int
    public let isRetry: Bool

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case linkId = "link_id"
        case groupRoomId = "group_room_id"
        case status
        case receipt
        case usesCount = "uses_count"
        case maxUses = "max_uses"
        case isRetry = "is_retry"
    }

    public init(
        requestId: String,
        linkId: String,
        groupRoomId: String,
        status: String,
        receipt: String,
        usesCount: Int,
        maxUses: Int,
        isRetry: Bool
    ) {
        self.requestId = requestId
        self.linkId = linkId
        self.groupRoomId = groupRoomId
        self.status = status
        self.receipt = receipt
        self.usesCount = usesCount
        self.maxUses = maxUses
        self.isRetry = isRetry
    }
}

public struct RevokeGroupInviteResult: Codable, Sendable, Equatable {
    public let linkId: String
    public let revokedAt: String

    enum CodingKeys: String, CodingKey {
        case linkId = "link_id"
        case revokedAt = "revoked_at"
    }

    public init(linkId: String, revokedAt: String) {
        self.linkId = linkId
        self.revokedAt = revokedAt
    }
}

public struct ClaimedJoinRequest: Sendable, Equatable {
    public let requestId: String
    public let linkId: String
    public let groupRoomId: String
    public let creatorId: String
    public let creatorMxid: String
    public let role: String
    public let maxUses: Int
    public let authorityGeneration: Int64
    public let redemptionPub: Data
    public let creatorDevicePub: Data
    public let sealedPreview: Data
    public let previewNonce: Data
    public let creatorSignature: Data
    public let signedFieldsVersion: Int
    public let expiresAt: String
    public let expiresAtSec: Int64
    public let applicantId: String
    public let applicantMxid: String
    public let applicantDevicePub: Data
    public let authHash: Data
    public let challenge: String
    public let proofDeadlineSec: Int64
    public let redemptionProof: Data
    public let deviceProof: Data
    public let receipt: String
    public let historyCheckpoint: String?
    public let status: String
    public let leaseHolder: String?
    public let leaseDeadline: String?
    public let leaseGeneration: Int64
    public let senderId: String?
    public let senderMxid: String?
    public let groupInviteEventId: String?

    public init(
        requestId: String,
        linkId: String,
        groupRoomId: String,
        creatorId: String,
        creatorMxid: String,
        role: String,
        maxUses: Int,
        authorityGeneration: Int64,
        redemptionPub: Data,
        creatorDevicePub: Data,
        sealedPreview: Data,
        previewNonce: Data,
        creatorSignature: Data,
        signedFieldsVersion: Int,
        expiresAt: String,
        expiresAtSec: Int64,
        applicantId: String,
        applicantMxid: String,
        applicantDevicePub: Data,
        authHash: Data,
        challenge: String,
        proofDeadlineSec: Int64,
        redemptionProof: Data,
        deviceProof: Data,
        receipt: String,
        historyCheckpoint: String?,
        status: String,
        leaseHolder: String?,
        leaseDeadline: String?,
        leaseGeneration: Int64,
        senderId: String?,
        senderMxid: String?,
        groupInviteEventId: String?
    ) {
        self.requestId = requestId
        self.linkId = linkId
        self.groupRoomId = groupRoomId
        self.creatorId = creatorId
        self.creatorMxid = creatorMxid
        self.role = role
        self.maxUses = maxUses
        self.authorityGeneration = authorityGeneration
        self.redemptionPub = redemptionPub
        self.creatorDevicePub = creatorDevicePub
        self.sealedPreview = sealedPreview
        self.previewNonce = previewNonce
        self.creatorSignature = creatorSignature
        self.signedFieldsVersion = signedFieldsVersion
        self.expiresAt = expiresAt
        self.expiresAtSec = expiresAtSec
        self.applicantId = applicantId
        self.applicantMxid = applicantMxid
        self.applicantDevicePub = applicantDevicePub
        self.authHash = authHash
        self.challenge = challenge
        self.proofDeadlineSec = proofDeadlineSec
        self.redemptionProof = redemptionProof
        self.deviceProof = deviceProof
        self.receipt = receipt
        self.historyCheckpoint = historyCheckpoint
        self.status = status
        self.leaseHolder = leaseHolder
        self.leaseDeadline = leaseDeadline
        self.leaseGeneration = leaseGeneration
        self.senderId = senderId
        self.senderMxid = senderMxid
        self.groupInviteEventId = groupInviteEventId
    }

    public var immutableFields: ImmutableLinkFields {
        ImmutableLinkFields(
            linkId: linkId,
            groupRoomId: groupRoomId,
            creatorId: creatorId,
            creatorMxid: creatorMxid,
            role: role,
            expiresAtSec: expiresAtSec,
            maxUses: maxUses,
            authorityGeneration: authorityGeneration,
            redemptionPub: redemptionPub,
            previewNonce: previewNonce,
            sealedPreview: sealedPreview
        )
    }

    public var redeemProofFields: RedeemProofFields {
        RedeemProofFields(
            authHash: authHash,
            requestId: requestId,
            applicantId: applicantId,
            applicantMxid: applicantMxid,
            challenge: challenge,
            proofDeadlineSec: proofDeadlineSec
        )
    }
}

public enum CompleteOutcome: String, Codable, Sendable {
    case invited
    case completed
    case cancelled
}

public struct CompletedJoinRequest: Codable, Sendable, Equatable {
    public let requestId: String
    public let linkId: String
    public let groupRoomId: String
    public let status: String
    public let leaseGeneration: Int64
    public let senderId: String?
    public let senderMxid: String?
    public let groupInviteEventId: String?
    public let historyCheckpoint: String?
    public let closedAt: String?
    public let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case linkId = "link_id"
        case groupRoomId = "group_room_id"
        case status
        case leaseGeneration = "lease_generation"
        case senderId = "sender_id"
        case senderMxid = "sender_mxid"
        case groupInviteEventId = "group_invite_event_id"
        case historyCheckpoint = "history_checkpoint"
        case closedAt = "closed_at"
        case updatedAt = "updated_at"
    }

    public init(
        requestId: String,
        linkId: String,
        groupRoomId: String,
        status: String,
        leaseGeneration: Int64,
        senderId: String?,
        senderMxid: String?,
        groupInviteEventId: String?,
        historyCheckpoint: String?,
        closedAt: String?,
        updatedAt: String
    ) {
        self.requestId = requestId
        self.linkId = linkId
        self.groupRoomId = groupRoomId
        self.status = status
        self.leaseGeneration = leaseGeneration
        self.senderId = senderId
        self.senderMxid = senderMxid
        self.groupInviteEventId = groupInviteEventId
        self.historyCheckpoint = historyCheckpoint
        self.closedAt = closedAt
        self.updatedAt = updatedAt
    }
}

public struct ApplicantInviteStatus: Codable, Sendable, Equatable, Identifiable {
    public var id: String { requestId }

    public let requestId: String
    public let linkId: String
    public let groupRoomId: String
    public let role: String
    public let status: String
    public let receipt: String
    public let senderMxid: String?
    public let groupInviteEventId: String?
    public let closedAt: String?
    public let createdAt: String
    public let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case requestId = "request_id"
        case linkId = "link_id"
        case groupRoomId = "group_room_id"
        case role
        case status
        case receipt
        case senderMxid = "sender_mxid"
        case groupInviteEventId = "group_invite_event_id"
        case closedAt = "closed_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        requestId: String,
        linkId: String,
        groupRoomId: String,
        role: String,
        status: String,
        receipt: String,
        senderMxid: String?,
        groupInviteEventId: String?,
        closedAt: String?,
        createdAt: String,
        updatedAt: String
    ) {
        self.requestId = requestId
        self.linkId = linkId
        self.groupRoomId = groupRoomId
        self.role = role
        self.status = status
        self.receipt = receipt
        self.senderMxid = senderMxid
        self.groupInviteEventId = groupInviteEventId
        self.closedAt = closedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Edge-backed service for creating, looking up, redeeming, revoking, claiming, and completing group invite links.
public protocol GroupInviteService: Sendable {
    func create(_ request: CreateGroupInviteRequest) async throws -> CreatedGroupInviteRecord
    func lookup(code: Data) async throws -> LookedUpInviteLink
    func redeem(_ request: RedeemGroupInviteRequest) async throws -> RedeemGroupInviteResult
    func revoke(linkId: String, groupRoomId: String) async throws -> RevokeGroupInviteResult
    func claim(groupRoomId: String, leaseSeconds: Int) async throws -> [ClaimedJoinRequest]
    func complete(
        requestId: String,
        groupRoomId: String,
        leaseGeneration: Int64,
        outcome: CompleteOutcome,
        groupInviteEventId: String?,
        historyCheckpoint: String?
    ) async throws -> CompletedJoinRequest
    func status(requestId: String?) async throws -> [ApplicantInviteStatus]
}

public extension GroupInviteService {
    func claim(groupRoomId: String) async throws -> [ClaimedJoinRequest] {
        try await claim(groupRoomId: groupRoomId, leaseSeconds: 60)
    }

    func status() async throws -> [ApplicantInviteStatus] {
        try await status(requestId: nil)
    }
}

/// Active invite link persisted on the phone that created it.
public struct StoredCreatedInviteLink: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let groupRoomId: String
    public let role: String
    public let maxUses: Int
    public var usesCount: Int
    /// The server no longer takes it: every use is taken, or another admin revoked it.
    public var hasEnded: Bool?
    public let authorityGeneration: Int64
    public let expiresAt: Date
    public let createdAt: Date
    public var revokedAt: Date?
    public var originalURL: String?
    /// Made by a version that sends it to the other admins. Older links stay where they were made.
    public var shared: Bool?

    public init(
        id: String,
        groupRoomId: String,
        role: String,
        maxUses: Int,
        usesCount: Int,
        authorityGeneration: Int64,
        expiresAt: Date,
        createdAt: Date,
        revokedAt: Date? = nil,
        originalURL: String? = nil
    ) {
        self.id = id
        self.groupRoomId = groupRoomId
        self.role = role
        self.maxUses = maxUses
        self.usesCount = usesCount
        self.authorityGeneration = authorityGeneration
        self.expiresAt = expiresAt
        self.createdAt = createdAt
        self.revokedAt = revokedAt
        self.originalURL = originalURL
    }

    public var isActive: Bool {
        revokedAt == nil && expiresAt > Date()
    }
}

/// Someone this phone invited because they asked with a link. Links make Members, but the invitation itself gives
/// nothing, so this phone raises them once they join. The server only lists requests while their link still works, and
/// an invitation can be accepted after that, so the phone remembers it.
public struct LinkInvitee: Codable, Sendable, Hashable {
    public let requestId: String
    public let room: String
    /// Lowercased.
    public let handle: String
    public let mxid: String
    public let inviteEventId: String?
    public let invitedAt: Date
    /// They've been made a Member once. A role given since is on purpose.
    public var isMember = false
}

/// Applicant-side staged or sent join request persisted before sending `redeem` so retries reuse `requestId`.
public struct PersistedJoinRequest: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let linkId: String
    public let groupRoomId: String
    public let code: Data
    public let authHash: Data
    public let challenge: String
    public let proofDeadlineSec: Int64
    public var status: String
    public var receipt: String?
    public var senderMxid: String?
    public var groupInviteEventId: String?
    public var groupName: String
    public var creatorHandle: String
    public let createdAt: Date
    public let expiresAt: Date
    /// Join was pressed knowing it's the whole answer, so the invitation it brings is accepted for them. Nil for a request
    /// from before Join meant that, and gone once they decline or are in.
    public var joinsByItself: Bool?

    public init(
        id: String,
        linkId: String,
        groupRoomId: String,
        code: Data,
        authHash: Data,
        challenge: String,
        proofDeadlineSec: Int64,
        status: String,
        receipt: String? = nil,
        senderMxid: String? = nil,
        groupInviteEventId: String? = nil,
        groupName: String,
        creatorHandle: String,
        createdAt: Date,
        expiresAt: Date,
        joinsByItself: Bool? = nil
    ) {
        self.joinsByItself = joinsByItself
        self.id = id
        self.linkId = linkId
        self.groupRoomId = groupRoomId
        self.code = code
        self.authHash = authHash
        self.challenge = challenge
        self.proofDeadlineSec = proofDeadlineSec
        self.status = status
        self.receipt = receipt
        self.senderMxid = senderMxid
        self.groupInviteEventId = groupInviteEventId
        self.groupName = groupName
        self.creatorHandle = creatorHandle
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }

    /// It reached the server and still stands. One that never got there can be sent again as it is.
    var isSent: Bool { status != "staged" && status != "cancelled" && status != "expired" }

    public var isTerminal: Bool {
        status == "completed" || status == "cancelled" || status == "expired"
    }
}

/// Account-scoped, device-only Keychain storage for created invite links and applicant join requests.
/// Original link URLs live strictly in this device store and are removed on revocation, expiry, or sign-out.
public final class GroupInviteKeychainStore: Sendable {
    private static let linksKeyPrefix = "invite-links-v1"
    private static let requestsKeyPrefix = "join-requests-v1"
    private static let inviteesKeyPrefix = "link-invitees-v1"

    private let store: any KeyStore

    public init(store: any KeyStore) {
        self.store = store
    }

    private func scopedStore(for account: UUID) -> AccountKeyStore {
        AccountKeyStore(store, account: account.uuidString.lowercased())
    }

    public func createdLinks(account: UUID, groupRoomId: String, now: Date = Date()) -> [StoredCreatedInviteLink] {
        var links = loadLinks(account: account)
        let before = links.count
        links.removeAll { $0.revokedAt != nil || $0.expiresAt <= now }
        if links.count != before {
            saveLinks(links, account: account)
        }
        return links
            .filter { $0.groupRoomId == groupRoomId }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func saveCreatedLink(_ link: StoredCreatedInviteLink, account: UUID) {
        var links = loadLinks(account: account)
        links.removeAll { $0.id.lowercased() == link.id.lowercased() || $0.revokedAt != nil }
        links.append(link)
        saveLinks(links, account: account)
    }

    public func markRevoked(linkId: String, account: UUID) {
        var links = loadLinks(account: account)
        links.removeAll { $0.id.lowercased() == linkId.lowercased() }
        saveLinks(links, account: account)
    }

    public func originalURL(for linkId: String, account: UUID, now: Date = Date()) -> String? {
        let links = loadLinks(account: account)
        guard let found = links.first(where: { $0.id.lowercased() == linkId.lowercased() }),
              found.revokedAt == nil,
              found.expiresAt > now else {
            return nil
        }
        return found.originalURL
    }

    public func joinRequests(account: UUID, now: Date = Date()) -> [PersistedJoinRequest] {
        var requests = loadRequests(account: account)
        let before = requests.count
        requests.removeAll { $0.expiresAt <= now && $0.status == "staged" }
        if requests.count != before {
            saveRequests(requests, account: account)
        }
        return requests.sorted { $0.createdAt > $1.createdAt }
    }

    public func joinRequest(account: UUID, linkId: String) -> PersistedJoinRequest? {
        loadRequests(account: account).first {
            $0.linkId.lowercased() == linkId.lowercased() && !$0.isTerminal
        }
    }

    public func saveJoinRequest(_ request: PersistedJoinRequest, account: UUID) {
        var requests = loadRequests(account: account)
        requests.removeAll { $0.id.lowercased() == request.id.lowercased() }
        requests.append(request)
        saveRequests(requests, account: account)
    }

    public func clearAll(account: UUID) {
        let scoped = scopedStore(for: account)
        try? scoped.delete(Self.linksKeyPrefix)
        try? scoped.delete(Self.requestsKeyPrefix)
        try? scoped.delete(Self.inviteesKeyPrefix)
    }

    public func linkInvitees(account: UUID) -> [LinkInvitee] {
        guard let data = try? scopedStore(for: account).load(Self.inviteesKeyPrefix) else { return [] }
        return (try? JSONDecoder().decode([LinkInvitee].self, from: data)) ?? []
    }

    public func saveLinkInvitees(_ invitees: [LinkInvitee], account: UUID) {
        let scoped = scopedStore(for: account)
        guard !invitees.isEmpty, let data = try? JSONEncoder().encode(invitees) else {
            try? scoped.delete(Self.inviteesKeyPrefix)
            return
        }
        try? scoped.save(data, as: Self.inviteesKeyPrefix)
    }

    private func loadLinks(account: UUID) -> [StoredCreatedInviteLink] {
        let scoped = scopedStore(for: account)
        guard let data = try? scoped.load(Self.linksKeyPrefix),
              let decoded = try? JSONDecoder().decode([StoredCreatedInviteLink].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveLinks(_ links: [StoredCreatedInviteLink], account: UUID) {
        let scoped = scopedStore(for: account)
        if links.isEmpty {
            try? scoped.delete(Self.linksKeyPrefix)
            return
        }
        if let data = try? JSONEncoder().encode(links) {
            try? scoped.save(data, as: Self.linksKeyPrefix)
        }
    }

    private func loadRequests(account: UUID) -> [PersistedJoinRequest] {
        let scoped = scopedStore(for: account)
        guard let data = try? scoped.load(Self.requestsKeyPrefix),
              let decoded = try? JSONDecoder().decode([PersistedJoinRequest].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveRequests(_ requests: [PersistedJoinRequest], account: UUID) {
        let scoped = scopedStore(for: account)
        if requests.isEmpty {
            try? scoped.delete(Self.requestsKeyPrefix)
            return
        }
        if let data = try? JSONEncoder().encode(requests) {
            try? scoped.save(data, as: Self.requestsKeyPrefix)
        }
    }
}

/// Wire JSON decoders shared between Edge client code and tests.
public enum GroupInviteCodec {
    public struct LookupEnvelope: Decodable {
        public let link: LookupLinkDTO

        public init(link: LookupLinkDTO) {
            self.link = link
        }
    }

    public struct LookupLinkDTO: Decodable {
        public let id: String
        public let groupRoomId: String
        public let creatorId: String
        public let creatorHandle: String
        public let creatorMxid: String
        public let role: String
        public let maxUses: Int
        public let usesCount: Int
        public let authorityGeneration: Int64
        public let redemptionPub: String
        public let creatorDevicePub: String
        public let sealedPreview: String
        public let previewNonce: String
        public let creatorSignature: String
        public let signedFieldsVersion: Int
        public let expiresAt: String
        public let myRequest: InviteRequestSummary?
    }

    public struct ClaimEnvelope: Decodable {
        public let requests: [ClaimRowDTO]
    }

    public struct ClaimRowDTO: Decodable {
        public let request_id: String
        public let link_id: String
        public let group_room_id: String
        public let creator_id: String
        public let creator_mxid: String
        public let role: String
        public let max_uses: Int
        public let authority_generation: Int64
        public let redemption_pub: String
        public let creator_device_pub: String
        public let sealed_preview: String
        public let preview_nonce: String
        public let creator_signature: String
        public let signed_fields_version: Int
        public let expires_at: String
        public let applicant_id: String
        public let applicant_mxid: String
        public let applicant_device_pub: String
        public let auth_hash: String
        public let challenge: String
        public let proof_deadline: String
        public let redemption_proof: String
        public let device_proof: String
        public let receipt: String
        public let history_checkpoint: String?
        public let status: String
        public let lease_holder: String?
        public let lease_deadline: String?
        public let lease_generation: Int64
        public let sender_id: String?
        public let sender_mxid: String?
        public let group_invite_event_id: String?
    }

    public static func decodeLookup(from data: Data) throws -> LookedUpInviteLink {
        let dto = try JSONDecoder().decode(LookupEnvelope.self, from: data).link
        guard let redemptionPub = InviteBase64URL.decode(dto.redemptionPub),
              let creatorDevicePub = InviteBase64URL.decode(dto.creatorDevicePub),
              let sealedPreview = InviteBase64URL.decode(dto.sealedPreview),
              let previewNonce = InviteBase64URL.decode(dto.previewNonce),
              let creatorSignature = InviteBase64URL.decode(dto.creatorSignature),
              let expiresAtSec = InviteLinkCrypto.parseISO8601EpochSeconds(dto.expiresAt) else {
            throw GroupInviteServiceError.invalidResponse
        }
        return LookedUpInviteLink(
            id: dto.id,
            groupRoomId: dto.groupRoomId,
            creatorId: dto.creatorId,
            creatorHandle: dto.creatorHandle,
            creatorMxid: dto.creatorMxid,
            role: dto.role,
            maxUses: dto.maxUses,
            usesCount: dto.usesCount,
            authorityGeneration: dto.authorityGeneration,
            redemptionPub: redemptionPub,
            creatorDevicePub: creatorDevicePub,
            sealedPreview: sealedPreview,
            previewNonce: previewNonce,
            creatorSignature: creatorSignature,
            signedFieldsVersion: dto.signedFieldsVersion,
            expiresAt: dto.expiresAt,
            expiresAtSec: expiresAtSec,
            myRequest: dto.myRequest
        )
    }

    public static func decodeClaimed(from data: Data) throws -> [ClaimedJoinRequest] {
        let rows = try JSONDecoder().decode(ClaimEnvelope.self, from: data).requests
        return try rows.map { row in
            guard let redemptionPub = InviteBase64URL.decodeServerBytes(row.redemption_pub),
                  let creatorDevicePub = InviteBase64URL.decodeServerBytes(row.creator_device_pub),
                  let sealedPreview = InviteBase64URL.decodeServerBytes(row.sealed_preview),
                  let previewNonce = InviteBase64URL.decodeServerBytes(row.preview_nonce),
                  let creatorSignature = InviteBase64URL.decodeServerBytes(row.creator_signature),
                  let applicantDevicePub = InviteBase64URL.decodeServerBytes(row.applicant_device_pub),
                  let authHash = InviteBase64URL.decodeServerBytes(row.auth_hash),
                  let redemptionProof = InviteBase64URL.decodeServerBytes(row.redemption_proof),
                  let deviceProof = InviteBase64URL.decodeServerBytes(row.device_proof),
                  let expiresAtSec = InviteLinkCrypto.parseISO8601EpochSeconds(row.expires_at),
                  let proofDeadlineSec = InviteLinkCrypto.parseISO8601EpochSeconds(row.proof_deadline) else {
                throw GroupInviteServiceError.invalidResponse
            }
            return ClaimedJoinRequest(
                requestId: row.request_id,
                linkId: row.link_id,
                groupRoomId: row.group_room_id,
                creatorId: row.creator_id,
                creatorMxid: row.creator_mxid,
                role: row.role,
                maxUses: row.max_uses,
                authorityGeneration: row.authority_generation,
                redemptionPub: redemptionPub,
                creatorDevicePub: creatorDevicePub,
                sealedPreview: sealedPreview,
                previewNonce: previewNonce,
                creatorSignature: creatorSignature,
                signedFieldsVersion: row.signed_fields_version,
                expiresAt: row.expires_at,
                expiresAtSec: expiresAtSec,
                applicantId: row.applicant_id,
                applicantMxid: row.applicant_mxid,
                applicantDevicePub: applicantDevicePub,
                authHash: authHash,
                challenge: row.challenge,
                proofDeadlineSec: proofDeadlineSec,
                redemptionProof: redemptionProof,
                deviceProof: deviceProof,
                receipt: row.receipt,
                historyCheckpoint: row.history_checkpoint,
                status: row.status,
                leaseHolder: row.lease_holder,
                leaseDeadline: row.lease_deadline,
                leaseGeneration: row.lease_generation,
                senderId: row.sender_id,
                senderMxid: row.sender_mxid,
                groupInviteEventId: row.group_invite_event_id
            )
        }
    }
}
