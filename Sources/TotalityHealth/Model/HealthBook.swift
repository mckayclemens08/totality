import Foundation
import TotalityCore

public enum HealthError: Error, Equatable {
    case closed, unavailable, denied, failed
}

/// Health's goals and body details, sealed with the content key on this iPhone (issue 304). Nothing here is
/// uploaded: Health's sync is its own later step. The blob's name is an ID derived from the key, so the
/// folder says nothing about what's inside.
public actor HealthBook {
    public static let suffix = ".healthdevice"
    /// How a key move finds the blob to seal again.
    public static let sealedPurposes: [String: KeyPurpose] = [suffix: .healthDevice]

    private let store: any BlobStore
    private let rootKey: ContentRootKey
    private var isClosed = false

    public init(store: any BlobStore, rootKey: ContentRootKey) {
        self.store = store
        self.rootKey = rootKey
    }

    // The label gives the blob's ID with the key. Never change it.
    private var id: UUID { rootKey.derivedID(from: "health-device:settings") }
    private var name: String { id.uuidString.lowercased() + Self.suffix }

    public func load() -> HealthSettings {
        guard let sealed = try? store.read(name) else { return HealthSettings() }
        let key = rootKey.objectKey(for: id, purpose: .healthDevice)
        return (try? ContentCipher.open(sealed, key: key, objectID: id))
            .flatMap { try? JSONDecoder().decode(HealthSettings.self, from: $0) } ?? HealthSettings()
    }

    public func save(_ settings: HealthSettings) throws {
        guard !isClosed else { throw HealthError.closed }
        let key = rootKey.objectKey(for: id, purpose: .healthDevice)
        try store.write(try ContentCipher.seal(JSONEncoder().encode(settings), key: key, objectID: id), as: name)
    }

    /// Refuses all further writes, for a key move.
    public func close() {
        isClosed = true
    }
}
