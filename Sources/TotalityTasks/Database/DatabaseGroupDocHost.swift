import SwiftUI
import TotalityCore
import TotalityUI

/// Group doc host for databases, registered with `ModuleRegistry` so Groups can make, preview, snapshot,
/// export and open them without importing `TotalityTasks`.
public struct DatabaseGroupDocHost: GroupDocHosting, Sendable {
    public let docKind: GroupDocKind = .database

    private let publishing: PublishingContext?

    public init(publishing: PublishingContext? = nil) {
        self.publishing = publishing
    }

    public func preview(room: String, replay: GroupDocReplay) -> GroupDocPreview {
        let state = DatabaseState.build(history: replay.sanitizedHistory)
        let count = state.rows.count
        return GroupDocPreview(
            docID: state.docID ?? replay.docID,
            title: state.title,
            excerpt: state.isComplete ? (count == 1 ? "1 row" : "\(count) rows") : nil,
            itemCount: state.isComplete ? count : nil,
            ref: nil,
            isComplete: state.isComplete && !replay.isVoided,
            isClosed: replay.isClosed,
            hasUnreadable: replay.hasUnreadable || state.refused > 0
        )
    }

    public func snapshotPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        guard !replay.isVoided, !replay.isClosed else { return [] }
        let state = DatabaseState.build(history: replay.sanitizedHistory)
        return try state.snapshot().map { try $0.encoded() }
    }

    public func export(room: String, replay: GroupDocReplay) -> GroupDocExport? {
        guard !replay.isVoided else { return nil }
        let state = DatabaseState.build(history: replay.sanitizedHistory)
        guard state.isComplete else { return nil }
        return GroupDocExport(title: state.title, fileExtension: "csv", text: state.csv())
    }

    public func initialPayloads(title: String, from ref: ContentRef?) async throws -> (docID: UUID, payloads: [String]) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let docID = UUID()
        let schema = DBSchema.starter(title: clean.isEmpty ? "Database" : String(clean.prefix(DBLimits.name)))
        return (docID, [try DatabasePost(kind: .doc, docID: docID, schema: schema).encoded()])
    }

    @MainActor
    public func view(
        room: String,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) -> AnyView {
        AnyView(DatabaseDocView(room: room, accessLevel: accessLevel, replay: replay, post: postMutation, postComment: postComment,
                                     publishing: publishing)
            .id(SharedContainer.signedInAccount))
    }
}
