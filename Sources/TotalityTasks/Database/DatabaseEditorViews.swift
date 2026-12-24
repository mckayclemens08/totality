import SwiftUI
import TotalityCore

/// The views only a database's editors use. They're kept in a room of their own that people who can only view
/// or comment are never in (decision A16), under an ID worked out from the database's.
extension DatabaseDocView {
    /// Reads the editors' room. An admin's phone makes it the first time, and any editor's phone moves over views
    /// still in the database's own room from before there was one.
    func loadEditorViews() async {
        guard canEdit else {
            forgetEditorViews()
            return
        }
        guard let store = editorStore, let docID = state.docID, state.isComplete else { return }
        if editorViews != .ready { editorViews = .waiting }
        // Everyone in the database has these already, and they say so from now on.
        let older = (state.schema?.views ?? []).map { view in
            var view = view
            view.wasForEveryone = true
            return view
        }
        let roomID = GroupDocKind.editorViewsID(for: docID)
        do {
            if let replay = try await store.load() {
                var views = DatabaseState.build(history: replay.sanitizedHistory).schema?.views ?? []
                for view in older where !views.contains(where: { $0.id == view.id }) && views.count < DBLimits.views {
                    try await store.post(try DatabasePost(kind: .dbView, docID: roomID, view: view).encoded())
                    views.append(view)
                }
                showEditorViews(views)
            } else if store.canMake {
                do {
                    try await store.make([try DatabasePost(kind: .doc, docID: roomID, schema: DBSchema(title: "Views", properties: [], views: older)).encoded()])
                } catch {
                    editorViews = .missing(Self.describe(error))
                    return
                }
                showEditorViews(older)
            } else {
                editorList = []
                editorViews = .missing("Editors’ views are ready once an admin opens this database.")
                return
            }
        } catch {
            // What was read before stays, unless this account isn't let in any more.
            if case .notAllowed = error as? SharedRoomError { editorList = [] }
            if !Task.isCancelled { editorViews = .failed }
            return
        }
        // Only once they're safely in the editors' room.
        for view in older where editorList.contains(where: { $0.id == view.id }) {
            let gone = DatabasePost(kind: .dbRemoveView, docID: docID, viewID: view.id)
            guard let body = try? gone.encoded(), (try? await post(body)) != nil else { return }
            state.apply(gone)
        }
    }

    private func showEditorViews(_ views: [DBView]) {
        let before = saved
        editorList = views
        editorViews = .ready
        if let before, current == before {
            // The one on screen follows its new version, or goes if it was removed.
            if let after = saved { current = after } else { resetView() }
        } else if savedID == nil, current == DBView(id: current.id, name: "All rows") {
            resetView()
        }
    }

    /// Nothing the editors share stays on screen once this account can't edit.
    func forgetEditorViews() {
        let wasShowing = editorList.contains { $0.id == savedID }
        editorList = []
        editorViews = .waiting
        if wasShowing { resetView() }
    }

    func sendToEditors(_ view: DBView) async -> Bool {
        guard canEdit, let docID = state.docID else { return false }
        if editorViews != .ready { await loadEditorViews() }
        guard editorViews == .ready, let store = editorStore else {
            if case .missing(let reason) = editorViews { errorMessage = reason } else { errorMessage = "Couldn’t reach the editors’ views. Try again." }
            return false
        }
        guard editorList.contains(where: { $0.id == view.id }) || editorList.count < DBLimits.views else {
            errorMessage = "Editors can share \(DBLimits.views) views. Delete one first."
            return false
        }
        guard await postToEditors(DatabasePost(kind: .dbView, docID: GroupDocKind.editorViewsID(for: docID), view: view), store) else { return false }
        if let index = editorList.firstIndex(where: { $0.id == view.id }) { editorList[index] = view } else { editorList.append(view) }
        return true
    }

    func removeFromEditors(_ view: DBView) async -> Bool {
        guard canEdit, let docID = state.docID, let store = editorStore,
              await postToEditors(DatabasePost(kind: .dbRemoveView, docID: GroupDocKind.editorViewsID(for: docID), viewID: view.id), store) else { return false }
        editorList.removeAll { $0.id == view.id }
        return true
    }

    private func postToEditors(_ change: DatabasePost, _ store: EditorViewsStore) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            errorMessage = nil
            try await store.post(try change.encoded())
            return true
        } catch {
            // The reason matters here: someone may still have to be taken out before anything is sent.
            if case .failed(let reason) = error as? SharedRoomError { errorMessage = reason } else {
                errorMessage = "Couldn’t save. Your change is still here; try again."
            }
            return false
        }
    }

    private static func describe(_ error: Error) -> String {
        switch error as? SharedRoomError {
        case .failed(let reason), .unavailable(let reason): reason
        default: "Editors’ views aren’t ready right now. Try again."
        }
    }
}

/// The host for the editors' room: it only makes copies of it, for someone who becomes an editor later.
public struct DatabaseViewsDocHost: GroupDocHosting, Sendable {
    public let docKind: GroupDocKind = .databaseViews

    public init() {}

    public func preview(room: String, replay: GroupDocReplay) -> GroupDocPreview {
        let state = DatabaseState.build(history: replay.sanitizedHistory)
        return GroupDocPreview(docID: state.docID ?? replay.docID, title: state.title, isComplete: state.isComplete && !replay.isVoided,
                               isClosed: replay.isClosed, hasUnreadable: replay.hasUnreadable)
    }

    public func snapshotPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        guard !replay.isVoided, !replay.isClosed else { return [] }
        return try DatabaseState.build(history: replay.sanitizedHistory).snapshot().map { try $0.encoded() }
    }

    public func initialPayloads(title: String, from ref: ContentRef?) async throws -> (docID: UUID, payloads: [String]) {
        throw SharedRoomError.notAllowed
    }

    @MainActor
    public func view(room: String, accessLevel: Int, replay: GroupDocReplay, postMutation: @escaping GroupDocEventPoster,
                     postComment: @escaping GroupDocCommentPoster) -> AnyView { AnyView(EmptyView()) }
}
