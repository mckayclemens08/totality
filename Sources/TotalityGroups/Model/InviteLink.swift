import CryptoKit
import Foundation
import Security

/// Strict canonical unpadded base64url and Postgres bytea hex helpers matching the server contract.
public enum InviteBase64URL {
    private static let allowedChars = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
    )

    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decodes canonical unpadded base64url only, verifying round-trip re-encoding.
    public static func decode(_ raw: String) -> Data? {
        guard !raw.isEmpty, raw.unicodeScalars.allSatisfy(allowedChars.contains) else { return nil }
        let mod = raw.count % 4
        if mod == 1 { return nil }
        var base64 = raw
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        if mod > 0 {
            base64 += String(repeating: "=", count: 4 - mod)
        }
        guard let decoded = Data(base64Encoded: base64), encode(decoded) == raw else {
            return nil
        }
        return decoded
    }

    public static func decodeFixed32(_ raw: String) -> Data? {
        guard let data = decode(raw), data.count == 32 else { return nil }
        return data
    }

    /// Decodes bytes returned either as canonical base64url or PostgREST `\x...` / `\\x...` hex.
    public static func decodeServerBytes(_ raw: String) -> Data? {
        let hexString: Substring?
        if raw.hasPrefix("\\\\x") {
            hexString = raw.dropFirst(3)
        } else if raw.hasPrefix("\\x") {
            hexString = raw.dropFirst(2)
        } else {
            hexString = nil
        }
        if let hex = hexString {
            guard !hex.isEmpty, hex.count.isMultiple(of: 2) else { return nil }
            var out = Data(capacity: hex.count / 2)
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
                out.append(byte)
                index = next
            }
            return out
        }
        if let b64url = decode(raw) {
            return b64url
        }
        return Data(base64Encoded: raw)
    }
}

/// A parsed or generated group invite link of the form:
/// `https://invite.usetotality.com/g#code.previewKey.redemptionSeed`
public struct InviteLink: Sendable, Equatable {
    public static let origin = "https://invite.usetotality.com"
    public static let path = "/g"
    public static let host = "invite.usetotality.com"
    public static let prefix = "https://invite.usetotality.com/g#"

    public let code: Data
    public let previewKey: Data
    public let redemptionSeed: Data

    public init?(code: Data, previewKey: Data, redemptionSeed: Data) {
        guard code.count == 32, previewKey.count == 32, redemptionSeed.count == 32 else {
            return nil
        }
        self.code = code
        self.previewKey = previewKey
        self.redemptionSeed = redemptionSeed
    }

    public static func generate() -> InviteLink {
        InviteLink(
            code: random32Bytes(),
            previewKey: random32Bytes(),
            redemptionSeed: random32Bytes()
        )!
    }

    public static func parse(_ raw: String) -> InviteLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix),
              let components = URLComponents(string: trimmed),
              components.scheme == "https",
              components.user == nil,
              components.password == nil,
              components.host == host,
              components.port == nil,
              components.path == path,
              components.query == nil,
              components.percentEncodedQuery == nil else {
            return nil
        }
        let fragment = String(trimmed.dropFirst(prefix.count))
        guard !fragment.isEmpty,
              components.fragment == fragment,
              components.percentEncodedFragment == fragment else {
            return nil
        }
        let parts = fragment.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let code = InviteBase64URL.decodeFixed32(String(parts[0])),
              let previewKey = InviteBase64URL.decodeFixed32(String(parts[1])),
              let redemptionSeed = InviteBase64URL.decodeFixed32(String(parts[2])) else {
            return nil
        }
        return InviteLink(code: code, previewKey: previewKey, redemptionSeed: redemptionSeed)
    }

    public static func parse(_ url: URL) -> InviteLink? {
        parse(url.absoluteString)
    }

    public var urlString: String {
        Self.prefix
            + InviteBase64URL.encode(code)
            + "."
            + InviteBase64URL.encode(previewKey)
            + "."
            + InviteBase64URL.encode(redemptionSeed)
    }

    public var url: URL {
        URL(string: urlString)!
    }

    public var redemptionPrivateKey: Curve25519.Signing.PrivateKey {
        // 32-byte raw seeds are always valid Curve25519 Ed25519 seeds in CryptoKit.
        try! Curve25519.Signing.PrivateKey(rawRepresentation: redemptionSeed)
    }

    public var redemptionPublicKey: Data {
        redemptionPrivateKey.publicKey.rawRepresentation
    }

    private static func random32Bytes() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return Data(bytes)
        }
        return SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}

/// Creator-supplied encrypted preview metadata displayed before requesting access.
public struct InvitePreviewPayload: Codable, Sendable, Equatable {
    public let groupName: String
    public let inviterName: String

    public init(groupName: String, inviterName: String) {
        self.groupName = groupName
        self.inviterName = inviterName
    }
}

/// Immutable signed link fields matching `ImmutableLinkFields` in `supabase/functions/group-invites/lib.ts`.
public struct ImmutableLinkFields: Sendable, Equatable {
    public let linkId: String
    public let groupRoomId: String
    public let creatorId: String
    public let creatorMxid: String
    public let role: String
    public let expiresAtSec: Int64
    public let maxUses: Int
    public let authorityGeneration: Int64
    public let redemptionPub: Data
    public let previewNonce: Data
    public let sealedPreview: Data

    public init(
        linkId: String,
        groupRoomId: String,
        creatorId: String,
        creatorMxid: String,
        role: String = "member",
        expiresAtSec: Int64,
        maxUses: Int,
        authorityGeneration: Int64,
        redemptionPub: Data,
        previewNonce: Data,
        sealedPreview: Data
    ) {
        self.linkId = linkId
        self.groupRoomId = groupRoomId
        self.creatorId = creatorId
        self.creatorMxid = creatorMxid
        self.role = role
        self.expiresAtSec = expiresAtSec
        self.maxUses = maxUses
        self.authorityGeneration = authorityGeneration
        self.redemptionPub = redemptionPub
        self.previewNonce = previewNonce
        self.sealedPreview = sealedPreview
    }
}

/// Applicant proof fields matching `RedeemProofFields` in `supabase/functions/group-invites/lib.ts`.
public struct RedeemProofFields: Sendable, Equatable {
    public let authHash: Data
    public let requestId: String
    public let applicantId: String
    public let applicantMxid: String
    public let challenge: String
    public let proofDeadlineSec: Int64

    public init(
        authHash: Data,
        requestId: String,
        applicantId: String,
        applicantMxid: String,
        challenge: String,
        proofDeadlineSec: Int64
    ) {
        self.authHash = authHash
        self.requestId = requestId
        self.applicantId = applicantId
        self.applicantMxid = applicantMxid
        self.challenge = challenge
        self.proofDeadlineSec = proofDeadlineSec
    }
}

public enum InviteLinkCryptoError: Error, Equatable {
    case invalidField(String)
    case invalidPreviewKey
    case invalidNonce
    case invalidCiphertext
    case invalidSignature
}

/// Canonical encodings, Ed25519 signing/verification, and AES-GCM preview encryption.
public enum InviteLinkCrypto {
    public static let createPurpose = "totality/group-invite/create/v1"
    public static let authHashPurpose = "totality/group-invite/auth-hash/v1"
    public static let redeemSeedPurpose = "totality/group-invite/redeem-seed/v1"
    public static let redeemDevicePurpose = "totality/group-invite/redeem-device/v1"
    public static let previewAADPurpose = "totality/group-invite/preview/v1"

    public static func uint32BE(_ value: UInt32) -> Data {
        var big = value.bigEndian
        return Data(bytes: &big, count: 4)
    }

    public static func uint64BE(_ value: UInt64) -> Data {
        var big = value.bigEndian
        return Data(bytes: &big, count: 8)
    }

    public static func encodeLengthPrefixed(_ parts: [Data]) throws -> Data {
        var total = 0
        for part in parts {
            guard part.count <= Int(UInt32.max) else {
                throw InviteLinkCryptoError.invalidField("Part exceeds 32-bit length")
            }
            total += 4 + part.count
        }
        var out = Data(capacity: total)
        for part in parts {
            out.append(uint32BE(UInt32(part.count)))
            out.append(part)
        }
        return out
    }

    public static func immutableFieldParts(_ fields: ImmutableLinkFields) throws -> [Data] {
        guard fields.expiresAtSec >= 0 else {
            throw InviteLinkCryptoError.invalidField("expiresAtSec")
        }
        guard fields.maxUses >= 1, fields.maxUses <= Int(UInt32.max) else {
            throw InviteLinkCryptoError.invalidField("maxUses")
        }
        guard fields.authorityGeneration >= 1 else {
            throw InviteLinkCryptoError.invalidField("authorityGeneration")
        }
        guard fields.redemptionPub.count == 32 else {
            throw InviteLinkCryptoError.invalidField("redemptionPub")
        }
        guard fields.previewNonce.count == 12 else {
            throw InviteLinkCryptoError.invalidField("previewNonce")
        }
        guard fields.sealedPreview.count >= 16, fields.sealedPreview.count <= 512 else {
            throw InviteLinkCryptoError.invalidField("sealedPreview")
        }
        return [
            Data(fields.linkId.lowercased().utf8),
            Data(fields.groupRoomId.utf8),
            Data(fields.creatorId.lowercased().utf8),
            Data(fields.creatorMxid.utf8),
            Data(fields.role.utf8),
            uint64BE(UInt64(fields.expiresAtSec)),
            uint32BE(UInt32(fields.maxUses)),
            uint64BE(UInt64(fields.authorityGeneration)),
            fields.redemptionPub,
            fields.previewNonce,
            fields.sealedPreview,
        ]
    }

    public static func creatorSignedMessage(_ fields: ImmutableLinkFields) throws -> Data {
        try encodeLengthPrefixed([Data(createPurpose.utf8)] + immutableFieldParts(fields))
    }

    public static func computeAuthHash(_ fields: ImmutableLinkFields) throws -> Data {
        let encoded = try encodeLengthPrefixed([Data(authHashPurpose.utf8)] + immutableFieldParts(fields))
        return Data(SHA256.hash(data: encoded))
    }

    public static func redeemSignedMessage(purpose: String, fields: RedeemProofFields) throws -> Data {
        guard purpose == redeemSeedPurpose || purpose == redeemDevicePurpose else {
            throw InviteLinkCryptoError.invalidField("purpose")
        }
        guard fields.authHash.count == 32 else {
            throw InviteLinkCryptoError.invalidField("authHash")
        }
        guard fields.proofDeadlineSec >= 0 else {
            throw InviteLinkCryptoError.invalidField("proofDeadlineSec")
        }
        return try encodeLengthPrefixed([
            Data(purpose.utf8),
            fields.authHash,
            Data(fields.requestId.lowercased().utf8),
            Data(fields.applicantId.lowercased().utf8),
            Data(fields.applicantMxid.utf8),
            Data(fields.challenge.utf8),
            uint64BE(UInt64(fields.proofDeadlineSec)),
        ])
    }

    /// Associated data binding all immutable preview parameters from the design:
    /// link ID, exact group room ID, creator account, creator Matrix ID, role, expiry, max uses, and authority generation.
    public static func previewAssociatedData(
        linkId: String,
        groupRoomId: String,
        creatorId: String,
        creatorMxid: String,
        role: String,
        expiresAtSec: Int64,
        maxUses: Int,
        authorityGeneration: Int64
    ) throws -> Data {
        guard expiresAtSec >= 0 else { throw InviteLinkCryptoError.invalidField("expiresAtSec") }
        guard maxUses >= 1, maxUses <= Int(UInt32.max) else { throw InviteLinkCryptoError.invalidField("maxUses") }
        guard authorityGeneration >= 1 else { throw InviteLinkCryptoError.invalidField("authorityGeneration") }
        return try encodeLengthPrefixed([
            Data(previewAADPurpose.utf8),
            Data(linkId.lowercased().utf8),
            Data(groupRoomId.utf8),
            Data(creatorId.lowercased().utf8),
            Data(creatorMxid.utf8),
            Data(role.utf8),
            uint64BE(UInt64(expiresAtSec)),
            uint32BE(UInt32(maxUses)),
            uint64BE(UInt64(authorityGeneration)),
        ])
    }

    public static func sealPreview(
        _ payload: InvitePreviewPayload,
        previewKey: Data,
        linkId: String,
        groupRoomId: String,
        creatorId: String,
        creatorMxid: String,
        role: String = "member",
        expiresAtSec: Int64,
        maxUses: Int,
        authorityGeneration: Int64,
        nonce: AES.GCM.Nonce = AES.GCM.Nonce()
    ) throws -> (nonce: Data, sealed: Data) {
        guard previewKey.count == 32 else { throw InviteLinkCryptoError.invalidPreviewKey }
        let aad = try previewAssociatedData(
            linkId: linkId,
            groupRoomId: groupRoomId,
            creatorId: creatorId,
            creatorMxid: creatorMxid,
            role: role,
            expiresAtSec: expiresAtSec,
            maxUses: maxUses,
            authorityGeneration: authorityGeneration
        )
        let plaintext = try JSONEncoder().encode(payload)
        let box = try AES.GCM.seal(
            plaintext,
            using: SymmetricKey(data: previewKey),
            nonce: nonce,
            authenticating: aad
        )
        let sealed = Data([UInt8](box.ciphertext) + [UInt8](box.tag))
        guard sealed.count <= 512 else {
            throw InviteLinkCryptoError.invalidField("sealedPreview")
        }
        return (Data(box.nonce), sealed)
    }

    public static func openPreview(
        nonce: Data,
        sealed: Data,
        previewKey: Data,
        linkId: String,
        groupRoomId: String,
        creatorId: String,
        creatorMxid: String,
        role: String = "member",
        expiresAtSec: Int64,
        maxUses: Int,
        authorityGeneration: Int64
    ) throws -> InvitePreviewPayload {
        guard previewKey.count == 32 else { throw InviteLinkCryptoError.invalidPreviewKey }
        guard nonce.count == 12 else { throw InviteLinkCryptoError.invalidNonce }
        guard sealed.count >= 16 else { throw InviteLinkCryptoError.invalidCiphertext }
        let aad = try previewAssociatedData(
            linkId: linkId,
            groupRoomId: groupRoomId,
            creatorId: creatorId,
            creatorMxid: creatorMxid,
            role: role,
            expiresAtSec: expiresAtSec,
            maxUses: maxUses,
            authorityGeneration: authorityGeneration
        )
        let box = try AES.GCM.SealedBox(
            nonce: try AES.GCM.Nonce(data: nonce),
            ciphertext: sealed.dropLast(16),
            tag: sealed.suffix(16)
        )
        let plaintext = try AES.GCM.open(box, using: SymmetricKey(data: previewKey), authenticating: aad)
        return try JSONDecoder().decode(InvitePreviewPayload.self, from: plaintext)
    }

    public static func signEd25519(message: Data, privateKey: Curve25519.Signing.PrivateKey) throws -> Data {
        try privateKey.signature(for: message)
    }

    public static func verifyEd25519(signature: Data, message: Data, publicKey: Data) -> Bool {
        guard signature.count == 64, publicKey.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else {
            return false
        }
        return key.isValidSignature(signature, for: message)
    }

    /// Fixed-length constant-time comparison for 32-byte digests and keys.
    public static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= a ^ b
        }
        return diff == 0
    }

    public static func parseISO8601EpochSeconds(_ iso: String) -> Int64? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: iso) {
            return Int64(floor(date.timeIntervalSince1970))
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: iso) {
            return Int64(floor(date.timeIntervalSince1970))
        }
        return nil
    }
}
