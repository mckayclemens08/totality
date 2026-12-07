import Foundation
import TotalityCore

/// Private choices sealed on the device, using the same content key and cipher as other synced modules.
public struct BlueskyActivity: Sendable {
    public enum List: String, Sendable {
        case saves, hidden

        var purpose: KeyPurpose { self == .saves ? .blueskySave : .blueskyHide }
        var table: String { "social_bluesky_" + rawValue }
    }

    public struct Row: Decodable, Sendable {
        let digest: UUID
        let ciphertext: String
    }

    let owner: UUID
    private let rootKey: ContentRootKey
    private static let payloadSize = 384
    private static let ciphertextSize = payloadSize + 41

    public init(owner: UUID, rootKey: ContentRootKey) {
        self.owner = owner
        self.rootKey = rootKey
    }

    func digest(for identifier: String, in list: List) -> UUID {
        rootKey.derivedID(from: "\(list.purpose.rawValue)/\(owner.uuidString)/\(identifier)")
    }

    func seal(_ identifier: String, in list: List) throws -> Row {
        var payload = Data(identifier.utf8)
        guard !payload.isEmpty, !payload.contains(0), payload.count <= Self.payloadSize else {
            throw SocialError.failed("That Bluesky address couldn't be saved.")
        }
        // Fixed-size ciphertext also keeps the length of the identifier private.
        payload.append(Data(repeating: 0, count: Self.payloadSize - payload.count))
        let digest = digest(for: identifier, in: list)
        let sealed = try ContentCipher.seal(payload, key: rootKey.objectKey(for: digest, purpose: list.purpose), objectID: digest)
        return Row(digest: digest, ciphertext: "\\x" + sealed.hexString)
    }

    func open(_ row: Row, in list: List) throws -> String {
        guard row.ciphertext.hasPrefix("\\x"),
              let sealed = Data(hex: String(row.ciphertext.dropFirst(2)), count: Self.ciphertextSize) else {
            throw CryptoError.malformedCiphertext
        }
        let payload = try ContentCipher.open(sealed, key: rootKey.objectKey(for: row.digest, purpose: list.purpose), objectID: row.digest)
        guard let identifier = String(data: Data(payload.prefix { $0 != 0 }), encoding: .utf8), !identifier.isEmpty,
              digest(for: identifier, in: list) == row.digest else {
            throw CryptoError.authenticationFailed
        }
        return identifier
    }
}
