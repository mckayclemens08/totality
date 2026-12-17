import Foundation
import TotalityAccount
import TotalityGroups

/// Bridges `TotalityAccount` device signing into `TotalityGroups` without cross-module imports.
struct AppGroupInviteSigner: GroupInviteSigner {
    func identity() async throws -> GroupInviteIdentity {
        guard let getUserID = await MainActor.run(body: { AccountSetup.currentUserID }),
              let getUsername = await MainActor.run(body: { AccountSetup.username }),
              let getDevicePub = await MainActor.run(body: { AccountSetup.devicePublicKey }) else {
            throw GroupInviteServiceError.unavailable
        }
        let userId = try await getUserID()
        guard let handle = await getUsername(), !handle.isEmpty else {
            throw GroupInviteServiceError.forbidden
        }
        let pub = try getDevicePub()
        return GroupInviteIdentity(
            userId: userId,
            mxid: "@\(handle):usetotality.com",
            devicePublicKey: pub
        )
    }

    func registerDeviceIfNeeded() async throws {
        guard let register = await MainActor.run(body: { AccountSetup.registerDevice }) else {
            throw GroupInviteServiceError.unavailable
        }
        try await register()
    }

    func sign(_ message: Data) async throws -> Data {
        guard let signWithDevice = await MainActor.run(body: { AccountSetup.signWithDeviceKey }) else {
            throw GroupInviteServiceError.unavailable
        }
        return try signWithDevice(message)
    }
}

/// Calls Supabase Edge Function `group-invites` with the user's Supabase session and, for
/// management actions, the active Matrix access token.
final class EdgeGroupInviteService: GroupInviteService, @unchecked Sendable {
    private let config: AccountConfig
    private let supabaseToken: @Sendable () async throws -> String
    private let matrixToken: @Sendable () async -> String?
    private let session: URLSession

    init(
        config: AccountConfig,
        supabaseToken: @escaping @Sendable () async throws -> String,
        matrixToken: @escaping @Sendable () async -> String?,
        session: URLSession = .shared
    ) {
        self.config = config
        self.supabaseToken = supabaseToken
        self.matrixToken = matrixToken
        self.session = session
    }

    func create(_ request: CreateGroupInviteRequest) async throws -> CreatedGroupInviteRecord {
        let mToken = try await requireMatrixToken()
        let body: [String: Any] = [
            "action": "create",
            "linkId": request.linkId.lowercased(),
            "groupRoomId": request.groupRoomId,
            "role": request.role,
            "maxUses": request.maxUses,
            "ttlSeconds": request.ttlSeconds,
            "expiresAtSec": request.expiresAtSec,
            "authorityGeneration": request.authorityGeneration,
            "code": InviteBase64URL.encode(request.code),
            "redemptionPub": InviteBase64URL.encode(request.redemptionPub),
            "creatorDevicePub": InviteBase64URL.encode(request.creatorDevicePub),
            "sealedPreview": InviteBase64URL.encode(request.sealedPreview),
            "previewNonce": InviteBase64URL.encode(request.previewNonce),
            "creatorSignature": InviteBase64URL.encode(request.creatorSignature),
            "matrixToken": mToken,
        ]
        struct Envelope: Decodable { let link: CreatedGroupInviteRecord }
        let data = try await post(body)
        return try decode(Envelope.self, from: data).link
    }

    func lookup(code: Data) async throws -> LookedUpInviteLink {
        let data = try await post([
            "action": "lookup",
            "code": InviteBase64URL.encode(code),
        ])
        do {
            return try GroupInviteCodec.decodeLookup(from: data)
        } catch let error as GroupInviteServiceError {
            throw error
        } catch {
            throw GroupInviteServiceError.invalidResponse
        }
    }

    func redeem(_ request: RedeemGroupInviteRequest) async throws -> RedeemGroupInviteResult {
        let body: [String: Any] = [
            "action": "redeem",
            "code": InviteBase64URL.encode(request.code),
            "requestId": request.requestId.lowercased(),
            "applicantDevicePub": InviteBase64URL.encode(request.applicantDevicePub),
            "authHash": InviteBase64URL.encode(request.authHash),
            "challenge": request.challenge,
            "proofDeadlineSec": request.proofDeadlineSec,
            "redemptionProof": InviteBase64URL.encode(request.redemptionProof),
            "deviceProof": InviteBase64URL.encode(request.deviceProof),
        ]
        struct Envelope: Decodable { let request: RedeemGroupInviteResult }
        let data = try await post(body)
        return try decode(Envelope.self, from: data).request
    }

    func revoke(linkId: String, groupRoomId: String) async throws -> RevokeGroupInviteResult {
        let mToken = try await requireMatrixToken()
        let data = try await post([
            "action": "revoke",
            "linkId": linkId.lowercased(),
            "matrixToken": mToken,
        ])
        struct Envelope: Decodable { let revocation: RevokeGroupInviteResult }
        return try decode(Envelope.self, from: data).revocation
    }

    func claim(groupRoomId: String, leaseSeconds: Int) async throws -> [ClaimedJoinRequest] {
        let mToken = try await requireMatrixToken()
        let data = try await post([
            "action": "claim",
            "groupRoomId": groupRoomId,
            "leaseSeconds": leaseSeconds,
            "matrixToken": mToken,
        ])
        do {
            return try GroupInviteCodec.decodeClaimed(from: data)
        } catch let error as GroupInviteServiceError {
            throw error
        } catch {
            throw GroupInviteServiceError.invalidResponse
        }
    }

    func complete(
        requestId: String,
        groupRoomId: String,
        leaseGeneration: Int64,
        outcome: CompleteOutcome,
        groupInviteEventId: String?,
        historyCheckpoint: String?
    ) async throws -> CompletedJoinRequest {
        let mToken = try await requireMatrixToken()
        var body: [String: Any] = [
            "action": "complete",
            "requestId": requestId.lowercased(),
            "leaseGeneration": leaseGeneration,
            "outcome": outcome.rawValue,
            "matrixToken": mToken,
        ]
        if let groupInviteEventId { body["groupInviteEventId"] = groupInviteEventId }
        if let historyCheckpoint { body["historyCheckpoint"] = historyCheckpoint }
        struct Envelope: Decodable { let request: CompletedJoinRequest }
        let data = try await post(body)
        return try decode(Envelope.self, from: data).request
    }

    func status(requestId: String?) async throws -> [ApplicantInviteStatus] {
        var body: [String: Any] = ["action": "status"]
        if let requestId { body["requestId"] = requestId.lowercased() }
        struct Envelope: Decodable { let requests: [ApplicantInviteStatus] }
        let data = try await post(body)
        return try decode(Envelope.self, from: data).requests
    }

    private func requireMatrixToken() async throws -> String {
        guard let token = await matrixToken(), !token.isEmpty else {
            throw GroupInviteServiceError.unavailable
        }
        return token
    }

    private func post(_ payload: [String: Any]) async throws -> Data {
        let jwt: String
        do {
            jwt = try await supabaseToken()
        } catch {
            throw GroupInviteServiceError.forbidden
        }
        var request = URLRequest(url: config.url.appending(path: "functions/v1/group-invites"))
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        request.setValue(config.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost:
                throw GroupInviteServiceError.offline
            default:
                throw GroupInviteServiceError.unavailable
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw GroupInviteServiceError.unavailable
        }
        if http.statusCode == 200 {
            return data
        }
        struct ErrorReply: Decodable { let error: String? }
        let code = (try? JSONDecoder().decode(ErrorReply.self, from: data))?.error
        switch code {
        case "unusable_code", "link_unusable":
            throw GroupInviteServiceError.unusableCode
        case "limit_reached":
            throw GroupInviteServiceError.limitReached
        case "forbidden", "invalid_signature", "invalid_proof":
            throw GroupInviteServiceError.forbidden
        case "stale_lease":
            throw GroupInviteServiceError.staleLease
        case "terminal_outcome":
            throw GroupInviteServiceError.terminalOutcome
        case "not_found":
            throw GroupInviteServiceError.notFound
        default:
            if http.statusCode == 429 { throw GroupInviteServiceError.limitReached }
            if http.statusCode == 401 || http.statusCode == 403 { throw GroupInviteServiceError.forbidden }
            if http.statusCode >= 500 { throw GroupInviteServiceError.unavailable }
            throw GroupInviteServiceError.failed(code ?? "http_\(http.statusCode)")
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GroupInviteServiceError.invalidResponse
        }
    }
}
