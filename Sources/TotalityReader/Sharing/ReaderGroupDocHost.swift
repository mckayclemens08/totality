import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// Group doc host registered by `TotalityReader` via `ModuleRegistry` so Groups can create,
/// preview, snapshot, view, edit, and comment on group docs without importing `TotalityReader`.
public struct ReaderGroupDocHost: GroupDocHosting, Sendable {
    public let docKind: GroupDocKind = .reader
    private let loadContent: (@Sendable (ContentRef) async throws -> (title: String, body: String)?)?

    public init(loadContent: (@Sendable (ContentRef) async throws -> (title: String, body: String)?)? = nil) {
        self.loadContent = loadContent
    }

    public func preview(room: String, replay: GroupDocReplay) -> GroupDocPreview {
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        let parts = GroupDocAttachmentCrypto.partition(state.visibleBlocks.map(\.text))
        let excerpt: String? = if let firstLine = parts.prose
            .flatMap({ $0.components(separatedBy: .newlines) })
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) {
            String(firstLine.prefix(120))
        } else if let attachment = parts.attachments.first {
            attachment.caption ?? attachment.formattedSize
        } else {
            nil
        }
        return GroupDocPreview(
            docID: state.docID ?? replay.docID,
            title: state.displayTitle,
            excerpt: excerpt,
            itemCount: nil,
            ref: nil,
            isComplete: state.isComplete && !replay.isVoided,
            isClosed: state.isClosed || replay.isClosed,
            hasUnreadable: replay.hasUnreadable || state.unreadable > 0
        )
    }

    public func snapshotPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        guard !replay.isVoided, !replay.isClosed else { return [] }
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        guard let docID = state.docID ?? replay.docID, state.isComplete, !state.isClosed else {
            return []
        }
        let first = SharedDocPost(kind: .snapshot, docID: docID, title: state.title, titleRev: state.titleRev)
        guard let posts = try SharedDocPost.chunked(state.visibleBlocks, first: first, rest: .snapshot) else {
            throw SharedRoomError.failed("This doc is too big to snapshot.")
        }
        return posts
    }

    public func export(room: String, replay: GroupDocReplay) -> GroupDocExport? {
        guard !replay.isVoided else { return nil }
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        guard state.isComplete else { return nil }
        let parts = GroupDocAttachmentCrypto.partition(state.visibleBlocks.map(\.text))
        var text = "# \(state.displayTitle)\n\n" + parts.prose.joined(separator: "\n\n")
        if !parts.attachments.isEmpty {
            text += "\n\n" + parts.attachments.map { "- \($0.filename)" + ($0.caption.map { " — \($0)" } ?? "") }.joined(separator: "\n")
        }
        return GroupDocExport(title: state.displayTitle, fileExtension: "md", text: text + "\n", attachments: parts.attachments)
    }

    public func initialPayloads(title: String, from ref: ContentRef?) async throws -> (docID: UUID, payloads: [String]) {
        var effectiveTitle = title
        var body = ""
        if let ref, let loadContent, let loaded = try await loadContent(ref) {
            if effectiveTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                effectiveTitle = loaded.title
            }
            body = loaded.body
        }
        let docID = UUID()
        let cleanTitle = String(effectiveTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SharedDocPost.titleLimit))
        let splitBlocks = DocBlocks.split(body).enumerated().map { index, blockText in
            SharedBlock(order: Double(index + 1), text: blockText)
        }
        let first = SharedDocPost(kind: .doc, docID: docID, title: cleanTitle, titleRev: 1)
        guard let posts = try SharedDocPost.chunked(splitBlocks, first: first, rest: .blocks) else {
            throw SharedRoomError.failed("This doc is too big to start.")
        }
        return (docID, posts)
    }

    public func initialPayloads(for attachment: GroupDocAttachment) async throws -> (docID: UUID, payloads: [String]) {
        let docID = UUID()
        let cleanTitle = String(attachment.filename.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SharedDocPost.titleLimit))
        var blocks: [SharedBlock] = [
            SharedBlock(order: 1, text: try GroupDocAttachmentCrypto.blockText(for: attachment))
        ]
        if let caption = attachment.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
            blocks.append(SharedBlock(order: 2, text: caption))
        }
        let first = SharedDocPost(kind: .doc, docID: docID, title: cleanTitle, titleRev: 1)
        guard let posts = try SharedDocPost.chunked(blocks, first: first, rest: .blocks) else {
            throw SharedRoomError.failed("This attachment is too big to link.")
        }
        return (docID, posts)
    }

    @MainActor
    public func view(
        room: String,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) -> AnyView {
        AnyView(ReaderGroupDocView(
            room: room,
            accessLevel: accessLevel,
            replay: replay,
            postMutation: postMutation,
            postComment: postComment
        ))
    }
}

private struct ReaderGroupDocView: View {
    let room: String
    let accessLevel: Int
    let postMutation: GroupDocEventPoster
    let postComment: GroupDocCommentPoster

    private static let savePause = Duration.milliseconds(900)

    @State private var docState: SharedDocState
    @State private var comments: [GroupDocComment]
    @State private var isVoided: Bool
    @State private var accessLost = false
    @State private var showingComments = false
    @State private var editor = WritingEditorController()
    @State private var baseProse: [SharedBlock]?
    @State private var savedRevision = 0
    @State private var isSaving = false
    @State private var title: String
    @State private var postedTitle: String
    @State private var titleRev: Int
    @State private var commentDraft = ""
    @State private var isPostingComment = false
    @State private var errorMessage: String?

    init(
        room: String,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) {
        self.room = room
        self.accessLevel = accessLevel
        self.postMutation = postMutation
        self.postComment = postComment
        let built = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        _docState = State(initialValue: built)
        _comments = State(initialValue: replay.comments)
        _isVoided = State(initialValue: replay.isVoided)
        _title = State(initialValue: built.title)
        _postedTitle = State(initialValue: built.title)
        _titleRev = State(initialValue: built.titleRev)
    }

    private var canEdit: Bool {
        accessLevel >= 50 && !docState.isClosed && !isVoided && !accessLost
    }

    private var canComment: Bool {
        accessLevel >= 25 && !docState.isClosed && !isVoided && !accessLost
    }

    private var visibleAttachments: [GroupDocAttachment] {
        docState.visibleBlocks.compactMap { GroupDocAttachmentCrypto.parseBlock($0.text) }
    }

    private var visibleProseBlocks: [SharedBlock] {
        docState.visibleBlocks.filter { GroupDocAttachmentCrypto.parseBlock($0.text) == nil }
    }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: 0) {
            if accessLost {
                ProblemCard(
                    "No access",
                    systemImage: "lock.slash",
                    detail: "Your access changed, so this document closed on this device."
                )
                .padding(Space.s4)
            } else if isVoided {
                ProblemCard(
                    "Couldn’t open document",
                    systemImage: "exclamationmark.triangle",
                    detail: GroupDocReplay.voidMessage
                )
                .padding(Space.s4)
            } else if !docState.isComplete {
                EmptyCard(
                    "Waiting for a copy",
                    systemImage: "hourglass",
                    detail: "This device doesn’t have the start of this document yet."
                )
                .padding(Space.s4)
            } else if canEdit {
                VStack(alignment: .leading, spacing: Space.s2) {
                    TextField("", text: $title, prompt: placeholder("Title"))
                        .font(Typeface.title)
                        .textFieldStyle(.plain)
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(.horizontal, Space.s4)
                        .padding(.top, Space.s3)
                        .onSubmit { Task { await saveTitle() } }
                    statusRow
                        .padding(.horizontal, Space.s4)
                    if !visibleAttachments.isEmpty {
                        attachmentStrip
                            .padding(.horizontal, Space.s4)
                    }
                    WritingEditorView(controller: editor, webView: editor.webView)
                        .frame(maxHeight: .infinity)
                        .overlay {
                            if baseProse == nil || editor.phase == .starting {
                                ProgressView()
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Backdrop())
                            }
                        }
                }
                .safeAreaInset(edge: .bottom) {
                    WritingFormatBar(controller: editor, onCite: {}, onCrossRef: {}, onDocLink: {})
                        .background(Backdrop())
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        Text(docState.displayTitle)
                            .font(Typeface.title)
                            .foregroundStyle(theme.textPrimary.color)
                        statusRow
                        if !visibleAttachments.isEmpty {
                            attachmentStrip
                        }
                        ForEach(visibleProseBlocks) { block in
                            SharedBlockText(text: block.text)
                        }
                        commentsSection
                    }
                    .padding(Space.s4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.danger.color)
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Backdrop())
        .sheet(isPresented: $showingComments) {
            commentsSheet
        }
        .task {
            await openEditorIfNeeded()
        }
        .task(id: editor.revision) {
            guard canEdit, baseProse != nil, editor.revision != savedRevision else { return }
            try? await Task.sleep(for: Self.savePause)
            guard !Task.isCancelled else { return }
            await saveBlocks()
        }
        .onDisappear {
            GroupDocAttachmentCrypto.cleanupDecryptedLaunchDirectory()
            guard canEdit else { return }
            Task { await flushAll() }
        }
    }

    private var statusRow: some View {
        let theme = Theme.current
        let modeText = canEdit
            ? (isSaving ? "Saving…" : (editor.revision == savedRevision ? "Saved" : "Editing"))
            : (canComment ? "Can comment" : "View only")
        return HStack(spacing: Space.s3) {
            Label(modeText, systemImage: "lock")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            Spacer(minLength: 0)
            if canEdit {
                HeaderPill(
                    comments.isEmpty ? "Comments" : "Comments (\(comments.count))",
                    systemImage: "bubble.left"
                ) {
                    showingComments = true
                }
            }
        }
    }

    private var commentsSheet: some View {
        NavigationStack {
            ScrollView {
                commentsSection
                    .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle("Comments")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { showingComments = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var attachmentStrip: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            ForEach(visibleAttachments) { attachment in
                GroupDocAttachmentCard(attachment: attachment)
            }
        }
    }

    private var commentsSection: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            if !comments.isEmpty || canComment {
                Text("Comments")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }
            ForEach(comments) { comment in
                VStack(alignment: .leading, spacing: Space.s1) {
                    HStack(spacing: Space.s2) {
                        Text(comment.author)
                            .font(Typeface.caption.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                        Text(comment.date.formatted(date: .abbreviated, time: .shortened))
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Text(comment.text)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .itemCard()
            }
            if canComment {
                HStack(alignment: .bottom, spacing: Space.s2) {
                    TextField("", text: $commentDraft, prompt: placeholder("Write a comment…"), axis: .vertical)
                        .font(Typeface.callout)
                        .lineLimit(1...4)
                        .raisedField()
                    HeaderPill("Post", isProminent: true) {
                        Task { await sendComment() }
                    }
                    .disabled(isPostingComment || commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func openEditorIfNeeded() async {
        guard canEdit, docState.isComplete, baseProse == nil else { return }
        await editor.start()
        guard canEdit, !accessLost else { return }
        let prose = visibleProseBlocks
        let text = DocBlocks.join(prose.map(\.text))
        editor.load(text, docs: [])
        baseProse = prose
        savedRevision = editor.revision
    }

    private func flushAll() async {
        await editor.flush()
        await saveBlocks()
        await saveTitle()
    }

    private func saveTitle() async {
        guard canEdit, let docID = docState.docID else { return }
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SharedDocPost.titleLimit))
        guard trimmed != postedTitle else { return }
        let nextRev = max(docState.titleRev, titleRev) + 1
        do {
            errorMessage = nil
            let payload = try SharedDocPost(
                kind: .title,
                docID: docID,
                title: trimmed,
                titleRev: nextRev
            ).encoded()
            try await postMutation(payload)
            titleRev = nextRev
            postedTitle = trimmed
            title = trimmed
        } catch SharedRoomError.notAllowed {
            wipeLocalStateForAccessLoss()
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func saveBlocks() async {
        guard canEdit, !isSaving, let docID = docState.docID, let currentBase = baseProse else { return }
        guard editor.revision != savedRevision else { return }
        isSaving = true
        defer { isSaving = false }
        let revision = editor.revision
        let text = editor.text
        let proseMap = Dictionary(uniqueKeysWithValues: visibleProseBlocks.map { ($0.id, $0) })
        let changed = DocBlocks.changes(from: currentBase, to: text, current: proseMap)
        guard !changed.isEmpty else {
            savedRevision = revision
            return
        }
        do {
            errorMessage = nil
            let first = SharedDocPost(kind: .blocks, docID: docID)
            guard let payloads = try SharedDocPost.chunked(changed, first: first, rest: .blocks) else {
                errorMessage = "That paragraph is too long to send."
                return
            }
            for payload in payloads {
                try await postMutation(payload)
            }
            // Advance local base so repeated saves produce incremental diffs cleanly.
            let nextBlocks = updatedBlocks(current: currentBase, changes: changed)
            baseProse = nextBlocks
            savedRevision = revision
        } catch SharedRoomError.notAllowed {
            wipeLocalStateForAccessLoss()
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func updatedBlocks(current: [SharedBlock], changes: [SharedBlock]) -> [SharedBlock] {
        var map = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        for block in changes {
            map[block.id] = block
        }
        return map.values
            .filter { !$0.deleted }
            .sorted { $0.order == $1.order ? $0.id.uuidString < $1.id.uuidString : $0.order < $1.order }
    }

    private func sendComment() async {
        guard canComment, !isPostingComment else { return }
        let trimmed = commentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isPostingComment = true
        defer { isPostingComment = false }
        do {
            errorMessage = nil
            let body = try GroupDocCommentPost(targetID: nil, text: trimmed).encoded()
            try await postComment(body)
            comments.append(GroupDocComment(
                id: UUID().uuidString,
                targetID: nil,
                author: "You",
                date: Date(),
                text: String(trimmed.prefix(GroupDocCommentPost.maxLength))
            ))
            commentDraft = ""
        } catch SharedRoomError.notAllowed {
            wipeLocalStateForAccessLoss()
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func wipeLocalStateForAccessLoss() {
        accessLost = true
        showingComments = false
        docState = SharedDocState(room: room, isEncrypted: true)
        baseProse = nil
        comments = []
        title = ""
        postedTitle = ""
        titleRev = 0
        commentDraft = ""
        errorMessage = nil
        editor.load("", docs: [])
        GroupDocAttachmentCrypto.cleanupDecryptedLaunchDirectory()
    }
}

private struct GroupDocAttachmentCard: View {
    let attachment: GroupDocAttachment
    @Environment(\.groupDocBlobDownloader) private var downloadBlob
    @State private var busy = false
    @State private var exportedURL: URL?
    @State private var errorMessage: String?
    @State private var decryptTask: Task<Void, Never>?

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s3) {
                Image(systemName: "doc")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.accent.color)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(attachment.filename)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(attachment.formattedSize)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                if busy {
                    ProgressView()
                } else if let exportedURL {
                    ShareLink(item: exportedURL) {
                        Label("Save", systemImage: "square.and.arrow.up")
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.accentOn.color)
                            .padding(.horizontal, Space.s3)
                            .padding(.vertical, Space.s2)
                            .background(theme.accent.color, in: Capsule())
                    }
                    .buttonStyle(SoftPress())
                } else if downloadBlob != nil {
                    HeaderPill("Open", isProminent: true) {
                        startPrepareDecryptedFile()
                    }
                }
            }
            if let caption = attachment.caption, !caption.isEmpty {
                Text(caption)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.danger.color)
            }
        }
        .itemCard()
        .onDisappear {
            decryptTask?.cancel()
            decryptTask = nil
            cleanupExportedFile()
        }
    }

    private func startPrepareDecryptedFile() {
        decryptTask?.cancel()
        decryptTask = Task {
            await prepareDecryptedFile()
        }
    }

    private func prepareDecryptedFile() async {
        guard let downloadBlob, !busy else { return }
        busy = true
        defer {
            busy = false
            decryptTask = nil
        }
        do {
            errorMessage = nil
            let sealed = try await downloadBlob(attachment.location)
            try Task.checkCancellation()
            let dest = try await Task.detached(priority: .userInitiated) {
                try GroupDocAttachmentCrypto.openToLaunchTemp(sealed, attachment: attachment)
            }.value
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: dest.deletingLastPathComponent())
                return
            }
            exportedURL = dest
        } catch is CancellationError {
            cleanupExportedFile()
        } catch {
            if !Task.isCancelled {
                errorMessage = "Couldn’t decrypt attachment."
            }
        }
    }

    private func cleanupExportedFile() {
        guard let url = exportedURL else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        exportedURL = nil
    }
}
