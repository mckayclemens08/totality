import CryptoKit
import Foundation
import SwiftUI

extension GroupDocKind {
    /// The sealed room beside a database that holds the views only its editors use. People who can only view the
    /// database are never in it, so their phones never receive those views.
    public static let databaseViews = GroupDocKind(rawValue: "databaseviews")

    /// Rooms that belong to another doc and are never listed, searched, exported or opened on their own.
    public var isCompanion: Bool { self == .databaseViews }

    /// The one editors' views room a database can have, worked out from the database's ID and its room, so two
    /// databases that say they have the same ID never share one.
    public static func editorViewsID(for database: UUID, in room: String) -> UUID {
        let hash = SHA256.hash(data: Data("app.totality.database.editor-views.\(database.uuidString.lowercased()).\(room)".utf8))
        var bytes = Array(hash.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
    }
}

/// Where a database keeps its editors' views. Groups provides it, so the database never deals with rooms or access.
public struct EditorViewsStore: Sendable {
    /// The ID everything in the room is posted under.
    public let id: UUID
    /// What the room holds, or nil when it doesn't exist yet.
    public let load: @MainActor @Sendable () async throws -> GroupDocReplay?
    /// Makes the room with its first posts. Only an admin or the owner can.
    public let make: @MainActor @Sendable (_ firstPosts: [String]) async throws -> Void
    public let post: @MainActor @Sendable (String) async throws -> Void
    public let canMake: Bool
    /// Goes up when something new arrives in the room, so the screen reads it again.
    public let changes: Int

    public init(
        id: UUID, canMake: Bool, changes: Int,
        load: @escaping @MainActor @Sendable () async throws -> GroupDocReplay?,
        make: @escaping @MainActor @Sendable ([String]) async throws -> Void,
        post: @escaping @MainActor @Sendable (String) async throws -> Void
    ) {
        self.id = id
        self.canMake = canMake
        self.changes = changes
        self.load = load
        self.make = make
        self.post = post
    }
}

extension EnvironmentValues {
    @Entry public var editorViews: EditorViewsStore? = nil
}
