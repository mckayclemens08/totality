import SwiftUI
import TotalityCore

/// The views only a database's editors use. They're kept in a room of their own that people who can only view
/// or comment are never in (decision A16), which Groups finds, makes and keeps to editors.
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
        var older = (state.schema?.views ?? []).map { view in
            var view = view
            view.wasForEveryone = true
            return (original: view, moved: view)
        }
        do {
            var room = try await store.load()
            if room == nil {
                guard store.canMake else {
                    editorList = []
                    editorViews = .missing("Editors’ views are ready once an admin opens this database.")
                    return
                }
                do {
                    try await store.make([try Self.openingPost(older.map(\.moved), docID: store.id).encoded()])
                } catch {
                    editorViews = .missing(Self.describe(error))
                    return
                }
                room = try await store.load()
            }
            var views = Self.views(in: room)
            older = Self.apart(older, from: views)
            // What the room holds is what counts, not what this phone sent: another phone may have started it too.
            let missing = Self.unmoved(older.map(\.moved), in: views)
            if !missing.isEmpty {
                for view in missing { try await store.post(try DatabasePost(kind: .dbView, docID: store.id, view: view).encoded()) }
                views = Self.views(in: try await store.load())
            }
            showEditorViews(views)
        } catch {
            // What was read before stays, unless this account isn't let in any more.
            if case .notAllowed = error as? SharedRoomError { editorList = [] }
            if !Task.isCancelled {
                if case .failed(let reason) = error as? SharedRoomError { editorProblem = reason } else { editorProblem = nil }
                editorViews = .failed
            }
            return
        }
        // Only the ones read back from the editors' room exactly as they were.
        let kept = Self.safelyMoved(older.map(\.moved), in: editorList)
        for (original, moved) in older where kept.contains(moved) {
            // An older version of the app may have changed it meanwhile. That one is moved next time.
            guard var now = state.schema?.views.first(where: { $0.id == original.id }) else { continue }
            now.wasForEveryone = true
            guard now == original else { continue }
            let gone = DatabasePost(kind: .dbRemoveView, docID: docID, viewID: original.id)
            guard let body = try? gone.encoded(), (try? await post(body)) != nil else { return }
            state.apply(gone)
        }
    }

    /// The room's first post. A copy, so it also counts in a room whose earlier posts don't any more.
    static func openingPost(_ views: [DBView], docID: UUID) -> DatabasePost {
        DatabasePost(kind: .snapshot, docID: docID, schema: DBSchema(title: "Views", properties: [], views: views), rows: [])
    }

    static func views(in room: GroupDocReplay?) -> [DBView] {
        room.flatMap { DatabaseState.build(history: $0.sanitizedHistory).schema?.views } ?? []
    }

    /// What each older view moves as. One the editors' room already has differently was changed in both places, so it
    /// moves as a second view and neither change is lost. Every phone gives that one the same ID.
    static func apart(_ older: [(original: DBView, moved: DBView)], from views: [DBView]) -> [(original: DBView, moved: DBView)] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return older.map { pair in
            guard let there = views.first(where: { $0.id == pair.original.id }), there != pair.original,
                  let content = try? encoder.encode(pair.original) else { return pair }
            var copy = pair.original
            copy.id = UUID(derivedFrom: "totality/moved-view/v1/\(pair.original.id.uuidString.lowercased())/\(String(decoding: content, as: UTF8.self))")
            copy.name = pair.original.name.prefix(DBLimits.name - 2) + " 2"
            return (pair.original, copy)
        }
    }

    /// Older views the editors' room doesn't have, as many as fit.
    static func unmoved(_ older: [DBView], in views: [DBView]) -> [DBView] {
        Array(older.filter { old in !views.contains { $0.id == old.id } }.prefix(max(0, DBLimits.views - views.count)))
    }

    static func safelyMoved(_ older: [DBView], in views: [DBView]) -> [DBView] { older.filter(views.contains) }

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
        guard canEdit else { return false }
        if editorViews != .ready { await loadEditorViews() }
        guard editorViews == .ready, let store = editorStore else {
            if case .missing(let reason) = editorViews { errorMessage = reason } else { errorMessage = editorProblem ?? "Couldn’t reach the editors’ views. Try again." }
            return false
        }
        guard editorList.contains(where: { $0.id == view.id }) || editorList.count < DBLimits.views else {
            errorMessage = "Editors can share \(DBLimits.views) views. Delete one first."
            return false
        }
        guard await postToEditors(DatabasePost(kind: .dbView, docID: store.id, view: view), store) else { return false }
        if let index = editorList.firstIndex(where: { $0.id == view.id }) { editorList[index] = view } else { editorList.append(view) }
        return true
    }

    func removeFromEditors(_ view: DBView) async -> Bool {
        guard canEdit, let store = editorStore,
              await postToEditors(DatabasePost(kind: .dbRemoveView, docID: store.id, viewID: view.id), store) else { return false }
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
