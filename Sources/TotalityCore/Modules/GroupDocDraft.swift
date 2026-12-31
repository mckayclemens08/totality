import Foundation
import SwiftUI

/// A send attempt retains its exact block IDs and original "was" text across process death.
public struct GroupDocDraft: Codable, Sendable {
    public let id: UUID
    public let group: String
    public let room: String
    public let docID: UUID
    public let title: String
    public let text: String
    public let payloads: [String]
    public let original: Data?
    public init(group: String, room: String, docID: UUID, title: String, text: String, payloads: [String], original: Data? = nil) {
        self.original = original
        id = UUID()
        self.group = group
        self.room = room
        self.docID = docID
        self.title = title
        self.text = text
        self.payloads = payloads
    }
}

public extension SavedSnapshotStore {
    func docDrafts() -> [String: GroupDocDraft] {
        load([String: GroupDocDraft].self, key: "groups.edits") ?? [:]
    }

    func keepDraft(_ draft: GroupDocDraft) throws {
        var drafts = try existingValue([String: GroupDocDraft].self, key: "groups.edits") ?? [:]
        drafts[draft.room] = draft
        try save(drafts, key: "groups.edits")
    }

    func finishDraft(_ draft: GroupDocDraft) throws {
        var drafts = try existingValue([String: GroupDocDraft].self, key: "groups.edits") ?? [:]
        guard drafts[draft.room]?.id == draft.id else { return }
        drafts[draft.room] = nil
        try save(drafts, key: "groups.edits")
    }
}

extension EnvironmentValues {
    @Entry public var groupDraftStore: SavedSnapshotStore? = nil
    @Entry public var groupDraftRoom = ""
    @Entry public var groupAccessLine: AnyView? = nil
    @Entry public var docGroupName = ""
    @Entry public var docUsername: String? = nil
    @Entry public var changeDocComment: GroupDocCommentPoster? = nil
    /// This person's level in the open doc, read from its room now; nil when they can't read it. Asked before publishing.
    @Entry public var freshDocLevel: (@MainActor @Sendable () async -> Int?)? = nil
}
