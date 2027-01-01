import Foundation
import TotalityCore

/// Where each group doc's files came from, one sealed record a doc, under its own key purpose. Like the marks, they
/// sync as rows of the reading places' kind, which today's server already holds; only the key tells them apart.
struct GroupOriginStore: Sendable {
    static let suffix = ".origin"

    let store: any BlobStore
    let rootKey: ContentRootKey

    private func name(_ id: UUID) -> String { id.uuidString.lowercased() + Self.suffix }

    func ids() throws -> [UUID] {
        try store.names().filter { $0.hasSuffix(Self.suffix) }.compactMap { UUID(uuidString: String($0.dropLast(Self.suffix.count))) }
    }

    func has(_ id: UUID) throws -> Bool { try store.read(name(id)) != nil }

    func open(_ sealed: Data, id: UUID) throws -> GroupOrigin {
        let key = rootKey.objectKey(for: id, purpose: .groupOrigins)
        return try JSONDecoder().decode(GroupOrigin.self, from: ContentCipher.open(sealed, key: key, objectID: id))
    }

    private func seal(_ origin: GroupOrigin, id: UUID) throws -> Data {
        try ContentCipher.seal(JSONEncoder().encode(origin), key: rootKey.objectKey(for: id, purpose: .groupOrigins), objectID: id)
    }

    /// Every copy for the doc is read, since a key change can leave a second one.
    func load(_ doc: String) throws -> GroupOrigin? {
        var result: GroupOrigin?
        for id in try ids() {
            guard let data = try store.read(name(id)), let origin = try? open(data, id: id), origin.doc == doc else { continue }
            result = result.map { GroupOrigin.merged($0, origin) } ?? origin
        }
        return result
    }

    /// Adds to what's kept for the doc.
    func keep(_ origin: GroupOrigin) throws {
        let id = rootKey.derivedID(from: "group-origin/" + origin.doc)
        var merged = try load(origin.doc).map { GroupOrigin.merged($0, origin) } ?? origin
        if merged.folder == nil { merged.folder = origin.folder }
        // Never write over a record that can't be read.
        if let data = try store.read(name(id)) { _ = try open(data, id: id) }
        try store.write(try seal(merged, id: id), as: name(id))
    }

    func object(_ id: UUID) throws -> SealedObject? {
        try store.read(name(id)).map { SealedObject(id: id, kind: .readerPlaces, meta: $0, body: nil) }
    }

    /// A copy from the server is merged into this device's, never written over it.
    func take(_ object: SealedObject, ifLocalHash expected: String?) throws {
        guard try self.object(object.id)?.hash == expected else { throw SyncError.changedLocally }
        let incoming = try open(object.meta, id: object.id)
        guard let data = try store.read(name(object.id)) else { return try store.write(object.meta, as: name(object.id)) }
        let merged = GroupOrigin.merged(try open(data, id: object.id), incoming)
        try store.write(merged == incoming ? object.meta : try seal(merged, id: object.id), as: name(object.id))
    }
}

extension ReadingPlaceBook: GroupOriginKeeping {
    public func groupOrigin(_ doc: String) async -> GroupOrigin? { try? origins.load(doc) }
    public func keepGroupOrigin(_ origin: GroupOrigin) async throws { try origins.keep(origin) }
}
