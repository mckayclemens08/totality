import CryptoKit
import Foundation
import TotalityCore

/// A key that identifies this device to the server. It stays in the Keychain, and only the public
/// half is uploaded. It opens nothing: content keys are separate.
enum DeviceKey {
    private static let name = "device-signing-key"

    private static func privateKey(in store: any KeyStore) throws -> Curve25519.Signing.PrivateKey {
        if let stored = try store.load(name) {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: stored)
        }
        let key = Curve25519.Signing.PrivateKey()
        try store.save(key.rawRepresentation, as: name)
        return key
    }

    static func publicKey(in store: any KeyStore) throws -> Data {
        try privateKey(in: store).publicKey.rawRepresentation
    }

    /// Signs `message` with this device's Ed25519 key in `store`, creating it on first use.
    static func sign(_ message: Data, in store: any KeyStore) throws -> Data {
        try privateKey(in: store).signature(for: message)
    }
}
