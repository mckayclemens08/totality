import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// Group doc host registered by `TotalityReader` via `ModuleRegistry` so Groups can create,
/// preview, snapshot, view, edit, and comment on group docs without importing `TotalityReader`.
public struct ReaderGroupDocHost: GroupDocHosting, Sendable {
    public let docKind: GroupDocKind = .reader
    private let loadContent: (@Sendable (ContentRef) async throws -> (title: String, body: String)?)?
    private let syncedBlocks: SyncedBlockLookup?
    private let publishing: PublishingContext?
    private let articles: (@MainActor @Sendable () -> ReaderModel?)?

    public init(loadContent: (@Sendable (ContentRef) async throws -> (title: String, body: String)?)? = nil,
                syncedBlocks: SyncedBlockLookup? = nil, publishing: PublishingContext? = nil,
                articles: (@MainActor @Sendable () -> ReaderModel?)? = nil) {
        self.loadContent = loadContent
        self.syncedBlocks = syncedBlocks
        self.publishing = publishing
        self.articles = articles
    }

    @MainActor public func keepPrivateCopy(title: String, text: String) async -> Bool {
        await articles?()?.newNote(title: title + " — Your own copy", body: text) != nil
    }

    @MainActor public func hasMarks(on doc: UUID) async -> Bool {
        guard let model = articles?() else { return false }
        return await !model.movingMarks(of: doc).isEmpty
    }

    /// The doc's new posts with the person's marks, if they said so. Otherwise the marks stay theirs, kept
    /// under the new doc.
    @MainActor func carrying(
        _ writing: GroupDocText, _ made: (docID: UUID, payloads: [String])
    ) async throws -> (docID: UUID, payloads: [String]) {
        guard let source = writing.source, let model = articles?() else { return made }
        let marks = await model.movingMarks(of: source)
        guard writing.sharesMarks else {
            await model.keepPrivately(marks, on: made.docID)
            return made
        }
        return (made.docID, made.payloads + (try marks.map { try RoomMarkPost.adding($0, to: made.docID) }))
    }

    #if DEBUG
    static func sampleCaret(room: String, state: String?, block: SharedBlock) -> Bool {
        room == "!sample-doc-notes:totality.app" && state == "sample"
            && block.order == 2 && block.text.hasPrefix("Dana is typing here")
    }
    #endif

    static func warningText(_ text: String) -> String? {
        let prefix = "> [!WARNING]\n> "
        guard text.hasPrefix(prefix) else { return nil }
        return String(text.dropFirst(prefix.count)).replacingOccurrences(of: "\n> ", with: "\n")
    }

    /// Blocks a reader sees as text: not attachments, synced-block references or a source's marker.
    static func proseText(_ blocks: [SharedBlock]) -> [String] {
        blocks.map(\.text).filter {
            SyncedBlockText.referencedRoom($0) == nil && !SyncedBlockText.sourceMark($0).isSource
        }
    }

    /// The file a doc is, when it's nothing but one the Reader can show. A caption isn't something written about it.
    static func soleFile(_ state: SharedDocState, inFolder: Bool = false) -> GroupDocAttachment? {
        guard state.isComplete, let first = state.visibleBlocks.first, let file = GroupDocAttachmentCrypto.parseBlock(first.text),
              inFolder || file.inFolderDoc != true else { return nil }
        let words = state.visibleBlocks.dropFirst().map(\.text).joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty || words == file.caption?.trimmingCharacters(in: .whitespacesAndNewlines) ? file : nil
    }

    @MainActor
    public func fillsPage(room: String, replay: GroupDocReplay) -> Bool {
        guard articles?() != nil, !replay.isVoided else { return false }
        return Self.soleFile(SharedDocState.build(room: room, history: replay.sanitizedHistory)) != nil
    }

    static func folderFiles(_ state: SharedDocState) -> [GroupDocFile]? {
        let files = state.visibleBlocks.compactMap { block in
            GroupDocAttachmentCrypto.parseBlock(block.text).flatMap { $0.inFolderDoc == true ? GroupDocFile(id: block.id, attachment: $0, place: block.order) : nil }
        }
        guard files.isEmpty else { return files }
        return state.blocks.values.contains(where: \.isRemovedFile) ? [] : nil
    }

    public func hasMoreThanFiles(room: String, replay: GroupDocReplay) -> Bool {
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        return state.visibleBlocks.contains { GroupDocAttachmentCrypto.parseBlock($0.text)?.inFolderDoc != true }
    }

    public func files(room: String, replay: GroupDocReplay) -> [GroupDocFile]? {
        guard !replay.isVoided else { return nil }
        return Self.folderFiles(SharedDocState.build(room: room, history: replay.sanitizedHistory))
    }

    private static func blocks(_ files: [GroupDocAttachment], places: [Double]) throws -> [SharedBlock] {
        // Under the file's own ID, so sending it again after a lost answer never makes a second.
        try zip(files, places).map { file, place in
            var file = file
            file.inFolderDoc = true
            return SharedBlock(id: file.id, order: place, text: try GroupDocAttachmentCrypto.blockText(for: file))
        }
    }

    public func initialPayloads(folder name: String, files: [GroupDocAttachment], places: [Double]) throws -> (docID: UUID, payloads: [String]) {
        let docID = UUID()
        let cleanTitle = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SharedDocPost.titleLimit))
        let first = SharedDocPost(kind: .doc, docID: docID, title: cleanTitle, titleRev: 1)
        guard let posts = try SharedDocPost.chunked(try Self.blocks(files, places: places), first: first, rest: .blocks) else {
            throw SharedRoomError.failed("A file’s name is too long to add.")
        }
        return (docID, posts)
    }

    public func payloads(adding files: [GroupDocAttachment], places: [Double], to docID: UUID) throws -> [String] {
        guard !files.isEmpty else { return [] }
        let first = SharedDocPost(kind: .blocks, docID: docID)
        guard let posts = try SharedDocPost.chunked(try Self.blocks(files, places: places), first: first, rest: .blocks) else {
            throw SharedRoomError.failed("A file’s name is too long to add.")
        }
        return posts
    }

    public func payloads(removing files: [UUID], room: String, replay: GroupDocReplay) throws -> [String] {
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        guard let docID = state.docID ?? replay.docID else { throw SharedRoomError.notAllowed }
        let gone = files.compactMap { state.blocks[$0] }.filter { !$0.deleted }.map {
            SharedBlock(id: $0.id, order: $0.order, text: GroupDocAttachmentCrypto.removedFile, rev: $0.rev + 1, deleted: true)
        }
        guard !gone.isEmpty else { return [] }
        return try SharedDocPost.chunked(gone, first: SharedDocPost(kind: .blocks, docID: docID), rest: .blocks) ?? []
    }

    /// The block that holds a doc's file: the named one in a folder's doc, else the first that is a file.
    private static func fileBlock(_ file: UUID?, _ state: SharedDocState) -> SharedBlock? {
        if let file { return state.blocks[file].flatMap { $0.deleted ? nil : $0 } }
        return state.visibleBlocks.first { GroupDocAttachmentCrypto.parseBlock($0.text) != nil }
    }

    public func currentFile(_ file: UUID?, room: String, replay: GroupDocReplay) -> (place: UUID, attachment: GroupDocAttachment)? {
        guard !replay.isVoided else { return nil }
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        guard state.isComplete, let block = Self.fileBlock(file, state),
              let attachment = GroupDocAttachmentCrypto.parseBlock(block.text) else { return nil }
        return (block.id, attachment)
    }

    /// One post that changes one file's contents, so it's either the old file or the new one wherever this stops.
    /// Its place, folder, caption and name stay, and so do the comments, which name its place.
    public func payloads(replacing file: UUID, with new: GroupDocAttachment, room: String, replay: GroupDocReplay) throws -> [String] {
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        guard let docID = state.docID ?? replay.docID, state.isComplete, !state.isClosed,
              let block = Self.fileBlock(file, state), let old = GroupDocAttachmentCrypto.parseBlock(block.text)
        else { throw SharedRoomError.notAllowed }
        let changed = SharedBlock(
            id: block.id, order: block.order, text: try GroupDocAttachmentCrypto.blockText(for: new.replacing(old)), rev: block.rev + 1
        )
        guard let posts = try SharedDocPost.chunked([changed], first: SharedDocPost(kind: .blocks, docID: docID), rest: .blocks),
              posts.count == 1 else { throw SharedRoomError.failed("This file couldn’t be updated.") }
        return posts
    }

    /// Every file that has been at this place, oldest first, from the room's own word on who sent each and when.
    public func versions(of file: UUID, room: String, replay: GroupDocReplay) -> [GroupFileVersion] {
        Self.history(of: file, room: room, replay: replay)
    }

    static func history(of file: UUID?, room: String, replay: GroupDocReplay) -> [GroupFileVersion] {
        guard !replay.isVoided else { return [] }
        guard let file = file ?? fileBlock(nil, SharedDocState.build(room: room, history: replay.sanitizedHistory))?.id else { return [] }
        var versions: [GroupFileVersion] = [], rev = 0
        for event in replay.sanitizedHistory.events {
            guard case .post(let event, let sender, let date, let body) = event, let post = SharedDocPost.decode(body) else { continue }
            for block in post.blocks ?? [] where block.id == file && !block.deleted && block.rev >= rev {
                guard let attachment = GroupDocAttachmentCrypto.parseBlock(block.text) else { continue }
                rev = block.rev
                // A copy for someone who joined later repeats the file, and a new name isn't a new file.
                if versions.last?.attachment.keyData != attachment.keyData {
                    versions.append(GroupFileVersion(attachment: attachment, author: sender, date: date, id: event))
                }
            }
        }
        return versions
    }

    /// Whether the doc was made as a synced-block source: its owner's opening post starts with the marker.
    /// An editor adding a marker later can't turn an ordinary doc into one.
    static func isSource(_ replay: GroupDocReplay) -> Bool {
        for event in replay.sanitizedHistory.events {
            guard case .post(_, _, _, let body) = event, let post = SharedDocPost.decode(body), post.kind == .doc else { continue }
            let first = (post.blocks ?? []).filter { !$0.deleted }
                .min { $0.order == $1.order ? $0.id.uuidString < $1.id.uuidString : $0.order < $1.order }
            return first.map { SyncedBlockText.sourceMark($0.text).isSource } ?? false
        }
        return false
    }

    public func preview(room: String, replay: GroupDocReplay) -> GroupDocPreview {
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        let parts = GroupDocAttachmentCrypto.partition(Self.proseText(state.visibleBlocks))
        let excerpt: String? = if let firstLine = parts.prose
            .flatMap({ $0.components(separatedBy: .newlines) })
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty && !$0.hasPrefix("![") }) {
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
            itemCount: Self.folderFiles(state).flatMap { $0.isEmpty ? nil : $0.count },
            ref: nil,
            isComplete: state.isComplete && !replay.isVoided,
            isClosed: state.isClosed || replay.isClosed,
            hasUnreadable: replay.hasUnreadable || state.unreadable > 0,
            folder: parts.attachments.first?.inFolderDoc == true ? [] : GroupDocAttachment.shownFolder(parts.attachments.first?.folder)
        )
    }

    public func snapshotPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        guard !replay.isVoided, !replay.isClosed else { return [] }
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        guard let docID = state.docID ?? replay.docID, state.isComplete, !state.isClosed else {
            return []
        }
        return try Self.wholeDoc(
            docID: docID, title: state.title, titleRev: state.titleRev, blocks: state.blocksToCopy, photos: state.shownPhotos
        )
    }

    /// The words and photos, then each mark under the name that made it.
    public func handoverPayloads(room: String, replay: GroupDocReplay) throws -> [String] {
        let words = try snapshotPayloads(room: room, replay: replay)
        guard !words.isEmpty else { return [] }
        let docID = replay.docID ?? SharedDocState.build(room: room, history: replay.sanitizedHistory).docID
        return words + (try RoomMarkList.read(replay.sanitizedHistory).marks.map {
            try RoomMarkPost.adding($0.mark, to: docID, by: $0.author)
        })
    }

    public func export(room: String, replay: GroupDocReplay) -> GroupDocExport? {
        guard !replay.isVoided else { return nil }
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        guard state.isComplete else { return nil }
        // References name another room; the export holds only this doc's own text.
        let parts = GroupDocAttachmentCrypto.partition(Self.proseText(state.visibleBlocks))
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
        return try initialPayloads(title: effectiveTitle, text: body)
    }

    public func initialPayloads(title: String, text: String) throws -> (docID: UUID, payloads: [String]) {
        let docID = UUID()
        let cleanTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SharedDocPost.titleLimit))
        let splitBlocks = DocBlocks.split(text).enumerated().map { index, blockText in
            SharedBlock(order: Double(index + 1), text: blockText)
        }
        let first = SharedDocPost(kind: .doc, docID: docID, title: cleanTitle, titleRev: 1)
        guard let posts = try SharedDocPost.chunked(splitBlocks, first: first, rest: .blocks) else {
            throw SharedRoomError.failed("This doc is too big to start.")
        }
        return (docID, posts)
    }

    public func initialPayloads(
        writing: GroupDocText, store: @escaping @Sendable (Data) async throws -> String
    ) async throws -> (docID: UUID, payloads: [String]) {
        let shown = PhotoReferences.ids(in: writing.text)
        let going = writing.photos.filter { shown.contains($0.id) }
        guard !going.isEmpty else { return try await carrying(writing, try initialPayloads(title: writing.title, text: writing.text)) }
        let docID = UUID()
        let title = String(writing.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SharedDocPost.titleLimit))
        let blocks = DocBlocks.split(writing.text).enumerated().map { SharedBlock(order: Double($0.offset + 1), text: $0.element) }
        var sent: [SharedDocPhoto] = []
        for photo in going {
            sent.append(try await SharedDocPhoto.sealed(NotePhoto(id: photo.id, data: photo.data, isPNG: photo.isPNG), store: store))
        }
        return try await carrying(writing, (docID, try Self.wholeDoc(docID: docID, title: title, titleRev: 1, blocks: blocks, photos: sent)))
    }

    /// A doc with photos, as a copy in parts: it reads as not here yet until the last part lands, so nobody sees
    /// half of it. The photos go between the parts, where someone who joined later may read them too.
    static func wholeDoc(docID: UUID, title: String, titleRev: Int, blocks: [SharedBlock], photos: [SharedDocPhoto]) throws -> [String] {
        let first = SharedDocPost(kind: .snapshot, docID: docID, title: title, titleRev: titleRev)
        guard let words = try SharedDocPost.chunked(blocks, first: first, rest: .snapshot) else {
            throw SharedRoomError.failed("One paragraph is too long. Break it into shorter paragraphs.")
        }
        guard !photos.isEmpty else { return words }
        var parts = words.compactMap(SharedDocPost.decode)
        parts.append(SharedDocPost(kind: .snapshot, docID: docID, blocks: []))
        let copy = UUID()
        for index in parts.indices { parts[index].copy = CopyPart(id: copy, part: index + 1, of: parts.count) }
        var posts = try parts.map { try $0.encoded() }
        posts.insert(contentsOf: try SharedDocPhoto.posts(photos, docID: docID).map { try $0.encoded() }, at: posts.count - 1)
        return posts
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

    public func syncedBlock(room: String, replay: GroupDocReplay) -> SyncedBlockContent? {
        guard !replay.isVoided, Self.isSource(replay) else { return nil }
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        guard state.isComplete, let first = state.visibleBlocks.first else { return nil }
        let mark = SyncedBlockText.sourceMark(first.text)
        guard mark.isSource else { return nil }
        let text = state.visibleBlocks.dropFirst().map(\.text).joined(separator: "\n\n")
        return SyncedBlockContent(name: state.displayTitle, text: mark.deleted ? "" : text, deleted: mark.deleted)
    }

    public func initialPayloads(syncedBlock name: String, text: String) throws -> (docID: UUID, payloads: [String]) {
        let cleanName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SyncedBlockText.nameLimit))
        let cleanText = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SyncedBlockText.textLimit))
        guard !cleanName.isEmpty, !cleanText.isEmpty else { throw SharedRoomError.failed("Add a name and some text.") }
        let docID = UUID()
        let blocks = [SharedBlock(order: 1, text: SyncedBlockText.sourceMarker()), SharedBlock(order: 2, text: cleanText)]
        let first = SharedDocPost(kind: .doc, docID: docID, title: cleanName, titleRev: 1)
        guard let posts = try SharedDocPost.chunked(blocks, first: first, rest: .blocks) else {
            throw SharedRoomError.failed("This block is too long.")
        }
        return (docID, posts)
    }

    public func syncedBlockEdit(room: String, replay: GroupDocReplay, text: String?, deleted: Bool) throws -> [String] {
        guard Self.isSource(replay) else { throw SharedRoomError.notAllowed }
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        guard let docID = state.docID, state.isComplete, let marker = state.visibleBlocks.first,
              SyncedBlockText.sourceMark(marker.text).isSource else { throw SharedRoomError.notAllowed }
        var changed: [SharedBlock] = []
        let body = Array(state.visibleBlocks.dropFirst())
        if deleted {
            var mark = marker
            mark.text = SyncedBlockText.sourceMarker(deleted: true)
            mark.rev += 1
            changed.append(mark)
            for var block in body {
                block.deleted = true
                block.rev += 1
                changed.append(block)
            }
        } else if let text {
            let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SyncedBlockText.textLimit))
            guard !clean.isEmpty else { throw SharedRoomError.failed("A synced block needs some text.") }
            if var main = body.first {
                guard main.text != clean || body.count > 1 else { return [] }
                main.text = clean
                main.rev += 1
                changed.append(main)
                for var extra in body.dropFirst() {
                    extra.deleted = true
                    extra.rev += 1
                    changed.append(extra)
                }
            } else {
                changed.append(SharedBlock(order: marker.order + 1, text: clean))
            }
        }
        guard !changed.isEmpty else { return [] }
        guard let posts = try SharedDocPost.chunked(changed, first: SharedDocPost(kind: .blocks, docID: docID), rest: .blocks) else {
            throw SharedRoomError.failed("This block is too long.")
        }
        return posts
    }

    public func referencedSyncedBlocks(room: String, replay: GroupDocReplay) -> [String] {
        guard !replay.isVoided else { return [] }
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        return SyncedBlockText.referencedRooms(inBlocks: state.visibleBlocks.map(\.text))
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
            blocks: syncedBlocks,
            publishing: publishing,
            articles: articles?(),
            accessLevel: accessLevel,
            replay: replay,
            postMutation: postMutation,
            postComment: postComment
        ))
    }

    @MainActor
    public func view(
        file: UUID,
        room: String,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) -> AnyView {
        AnyView(ReaderGroupDocView(
            room: room,
            fileID: file,
            blocks: nil,
            publishing: nil,
            articles: articles?(),
            accessLevel: accessLevel,
            replay: replay,
            postMutation: postMutation,
            postComment: postComment
        ))
    }
}

private struct ReaderGroupDocView: View {
    let room: String
    /// The one file shown, when the doc is a whole folder.
    let fileID: UUID?
    let blocks: SyncedBlockLookup?
    let publishing: PublishingContext?
    let articles: ReaderModel?
    let accessLevel: Int
    let replay: GroupDocReplay
    @State private var fileVersions: [GroupFileVersion]?
    let postMutation: GroupDocEventPoster
    let postComment: GroupDocCommentPoster
    @Environment(\.freshDocLevel) private var freshLevel

    private static let savePause = Duration.milliseconds(900)

    @State private var docState: SharedDocState
    @State private var comments: [GroupDocComment]
    @State private var isVoided: Bool
    @State private var accessLost = false
    @State private var showingComments = false
    @State private var editingBody = false
    @State private var editor = WritingEditorController()
    /// Someone else's change came while something here was unsaved, so the page doesn't show it yet.
    @State private var theirChangesWait = false
    @State private var baseProse: [SharedBlock]?
    @State private var photos: [UUID: NotePhoto] = [:]
    @State private var savedRevision = 0
    @State private var isSaving = false
    @State private var title: String
    @State private var postedTitle: String
    @State private var titleRev: Int
    @Environment(\.groupAccessLine) private var accessLine
    @Environment(\.docUsername) private var username
    @Environment(\.docSampleState) private var sampleState
    @Environment(\.groupDraftStore) private var drafts
    @Environment(\.groupDraftRoom) private var groupRoom
    @Environment(\.docGroupName) private var groupName
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isOffline) private var offline
    @State private var pending: GroupDocDraft?
    @State private var savedCopy = false
    @State private var copiedText: String?
    @State private var rescuing = false
    @State private var showingCopy = false
    @State private var isPostingComment = false
    @State private var errorMessage: String?
    /// Selected text the picker will turn into a synced block, and where it was.
    @State private var pickerSelection: (from: Int, to: Int, text: String)?
    /// A synced block tapped in the editor, open in its detail sheet, and which copy of it was tapped.
    @State private var tappedBlock: SyncedBlockInfo?
    @State private var tappedIndex = 0
    @State private var showingBlockPicker = false
    @State private var showingPublish = false
    /// The doc's text on its way to being an article.
    @State private var article: DocArticle?
    @State private var isCopying = false
    @State private var renaming = false
    @Environment(\.groupDocMenu) private var groupMenu
    @State private var showsMarks = false
    /// The room's marks, and what was marked or removed here that the room hasn't shown back yet.
    @State private var roomMarks: [RoomMark]
    @State private var sentMarks: [RoomMark] = []
    #if DEBUG
    @State private var samplePrivate = Self.sampleJustMine()
    #endif
    @State private var unmarked: Set<UUID> = []
    @Environment(\.openURL) private var openURL

    init(
        room: String,
        fileID: UUID? = nil,
        blocks: SyncedBlockLookup?,
        publishing: PublishingContext?,
        articles: ReaderModel?,
        accessLevel: Int,
        replay: GroupDocReplay,
        postMutation: @escaping GroupDocEventPoster,
        postComment: @escaping GroupDocCommentPoster
    ) {
        self.room = room
        self.fileID = fileID
        self.blocks = blocks
        self.publishing = publishing
        self.articles = articles
        self.accessLevel = accessLevel
        self.replay = replay
        self.postMutation = postMutation
        self.postComment = postComment
        let built = Self.read(replay, room: room, fileID: fileID)
        _docState = State(initialValue: built)
        _comments = State(initialValue: Self.comments(replay, fileID: fileID))
        _isVoided = State(initialValue: replay.isVoided)
        _roomMarks = State(initialValue: RoomMarkList.read(replay.sanitizedHistory).marks)
        _title = State(initialValue: built.title)
        _postedTitle = State(initialValue: built.title)
        _titleRev = State(initialValue: built.titleRev)
    }

    private static func read(_ replay: GroupDocReplay, room: String, fileID: UUID?) -> SharedDocState {
        let state = SharedDocState.build(room: room, history: replay.sanitizedHistory)
        return fileID.map(state.showing(file:)) ?? state
    }

    private static func comments(_ replay: GroupDocReplay, fileID: UUID?) -> [GroupDocComment] {
        fileID.map { id in replay.comments.filter { $0.targetID == id } } ?? replay.comments
    }

    private var marksShown: [RoomMark] {
        let there = Set(roomMarks.map(\.mark.id))
        return (roomMarks + sentMarks.filter { !there.contains($0.mark.id) }).filter { !unmarked.contains($0.mark.id) }
    }

    private var markShelf: RoomMarkShelf {
        let id = docState.docID, model = articles
        return RoomMarkShelf(
            docID: id ?? UUID(), room: marksShown, own: username, level: accessLevel,
            post: canComment ? postComment : nil,
            privateMarks: { () async -> [ReaderMarks.Version] in
                #if DEBUG
                if ["gmarks", "gread"].contains(DebugSampleAssets.page) { return samplePrivate.shown }
                #endif
                guard let id, let model else { return [] }
                return await model.marks(of: id)
            },
            changePrivate: { (change: @escaping MarkingSession.Change) async -> [ReaderMarks.Version]? in
                #if DEBUG
                if ["gmarks", "gread"].contains(DebugSampleAssets.page) {
                    change(&samplePrivate)
                    return samplePrivate.shown
                }
                #endif
                guard let id, let model else { return nil }
                return await model.changeMarks(of: id, change)
            },
            failed: { errorMessage = $0 })
    }

    private var markSource: MarkSource {
        let shelf = markShelf
        return MarkSource(
            key: room + (docState.docID?.uuidString ?? "") + "\(accessLevel)", arrived: marksShown.map(\.mark.id),
            load: {
                let shelf = markShelf
                return shelf.versions(await shelf.privateMarks())
            },
            change: { change in
                var shelf = markShelf
                let before = Set(shelf.room.map(\.mark.id))
                let result = await shelf.apply(change)
                let after = Set(shelf.room.map(\.mark.id))
                sentMarks += shelf.room.filter { !before.contains($0.mark.id) }
                unmarked.formUnion(before.subtracting(after))
                return result
            },
            cannot: { errorMessage = "These words can’t be marked." },
            who: { shelf.who($0) }, author: { shelf.author($0) }, mayRemove: { shelf.mayRemove($0) })
    }

    #if DEBUG
    /// A mark only its maker sees, beside the two the sample room holds.
    private static func sampleJustMine() -> ReaderMarks {
        var marks = ReaderMarks(item: UUID())
        let words = "No fires above 10,000 feet."
        if let mark = ReaderMark.held(.highlight, over: (words as NSString).range(of: words), in: words) {
            marks.add(mark, as: mark.id)
        }
        return marks
    }
    #endif

    /// Whether its words can be changed here. A file has none.
    private var canEdit: Bool { fileID == nil && canChange }

    private var canChange: Bool {
        accessLevel >= 50 && !docState.isClosed && !isVoided && !accessLost
    }

    private var canComment: Bool {
        accessLevel >= 25 && !docState.isClosed && !isVoided && !accessLost
    }

    private var visibleAttachments: [GroupDocAttachment] {
        docState.visibleBlocks.compactMap { GroupDocAttachmentCrypto.parseBlock($0.text) }
    }

    private var visibleProseBlocks: [SharedBlock] {
        docState.visibleBlocks.filter {
            GroupDocAttachmentCrypto.parseBlock($0.text) == nil && !SyncedBlockText.sourceMark($0.text).isSource
        }
    }

    /// Keeps each card's name and text current, so edits made in other docs show up while this one is open.
    private func refreshEditorBlocks(_ rooms: [String]) async {
        guard !rooms.isEmpty else { return }
        while !Task.isCancelled {
            var found: [String: SyncedBlockInfo] = [:]
            for source in rooms {
                found[source] = await blocks?()?.syncedBlock(source, near: room) ?? .unavailable(source)
            }
            guard !Task.isCancelled else { return }
            editor.useSyncedBlocks(found)
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// Opens the picker, making a block from the selection when there is one. A selection longer than a block
    /// can hold is refused, so nothing past the limit is lost when the block takes its place.
    private func openPicker() async {
        let picked = await editor.selection()
        if let picked, picked.text.trimmingCharacters(in: .whitespacesAndNewlines).count > SyncedBlockText.textLimit {
            errorMessage = "A synced block holds up to \(SyncedBlockText.textLimit.formatted()) characters. Select less text."
            return
        }
        errorMessage = nil
        pickerSelection = picked
        showingBlockPicker = true
    }

    /// Puts the block where the selection was, if it's unchanged, or at the cursor. The editor's save posts it.
    private func insertSynced(_ source: String) async -> Bool {
        guard canEdit else { return false }
        if let picked = pickerSelection {
            pickerSelection = nil
            if await editor.placeSynced(source, from: picked.from, to: picked.to, expected: picked.text) { return true }
        }
        return await editor.placeSynced(source)
    }

    private func openTapped(_ source: String, index: Int) async {
        tappedIndex = index
        tappedBlock = await blocks?()?.syncedBlock(source, near: room) ?? .unavailable(source)
    }

    /// Replaces the reference with a plain copy that stops receiving edits.
    /// Admins publish (docs/publishing-spec.md).
    private var canPublish: Bool { canEdit && accessLevel >= 75 }

    /// Anyone who can edit the doc can start an article from a copy of it. It goes out under their own name, or the
    /// group's if they may publish as it.
    private var canStartArticle: Bool { canEdit && articles?.publishArticle != nil }

    private func startArticle() async {
        guard let articles, !isCopying else { return }
        isCopying = true
        defer { isCopying = false }
        if let refusal = await publishRefusal(50) {
            errorMessage = refusal
            return
        }
        guard let body = await publicBody() else {
            errorMessage = "The doc is still saving. Try again in a moment."
            return
        }
        errorMessage = nil
        article = DocArticle(title: postedTitle, body: body, group: await articles.articleGroupOfDoc?(room))
    }

    /// This doc's web page, where the server can make one.
    private var webPage: PublishPageSheet<SharedBlockText>? {
        guard let publishing, let docID = docState.docID else { return nil }
        return PublishPageSheet(
            docID: docID, title: Publishing.cleanTitle(postedTitle), groupName: Publishing.cleanGroup(publishing.groupName(room)),
            canPublish: canPublish, service: publishing.service,
            warning: "Anyone with the link can read the published page, which shows your username. Public content is not encrypted. Synced blocks go public with their text as it is now. Attachments and comments stay private.",
            refusal: { await publishRefusal(75) },
            preview: { SharedBlockText(text: $0) }
        ) { await publicBody() }
    }

    /// Whether this person still has `level` in the doc, read from the room now. No answer is never a yes.
    private func mayStill(_ level: Int) async -> Bool { await RightsCheck.ask(freshLevel, atLeast: level) == .yes }

    /// Why nothing may go public right now, or nil when it may.
    private func publishRefusal(_ level: Int) async -> String? {
        await RightsCheck.ask(freshLevel, atLeast: level).refusal
    }

    /// The doc as it goes public: saved text in order, synced blocks as their current text, no attachments.
    /// nil while typing is still unsaved, so the public copy never misses it.
    private func publicBody() async -> String? {
        var prose: [SharedBlock]
        if canEdit, let base = baseProse {
            while isSaving { try? await Task.sleep(for: .milliseconds(100)) }
            await flushAll()
            while isSaving { try? await Task.sleep(for: .milliseconds(100)) }
            guard editor.revision == savedRevision else { return nil }
            prose = baseProse ?? base
        } else {
            prose = visibleProseBlocks
        }
        prose.sort { $0.order == $1.order ? $0.id.uuidString < $1.id.uuidString : $0.order < $1.order }
        var parts: [String] = []
        for block in prose where !block.deleted && GroupDocAttachmentCrypto.parseBlock(block.text) == nil
            && !SyncedBlockText.sourceMark(block.text).isSource {
            if let source = SyncedBlockText.referencedRoom(block.text) {
                guard let info = await blocks?()?.syncedBlock(source, near: room), info.state == .ready else { continue }
                parts.append(info.text)
            } else {
                parts.append(block.text)
            }
        }
        return parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Swaps the tapped reference for a plain copy that stops receiving edits, or removes it when the block is
    /// gone or can't be read. It's an ordinary edit: the reference's block changes when the editor saves.
    private func unlink(_ info: SyncedBlockInfo) async -> Bool {
        guard canEdit else { return false }
        return await editor.replaceSynced(info.room, index: tappedIndex, with: info.state == .ready ? info.text : "")
    }

    /// The file this doc is, open on the Reader's pages.
    private var file: GroupDocAttachment? {
        accessLost || isVoided || articles == nil ? nil : ReaderGroupDocHost.soleFile(docState, inFolder: fileID != nil)
    }

    /// Its name as the Reader shows one: without the ending.
    private func fileTitle(_ file: GroupDocAttachment) -> String {
        let ending = (file.filename as NSString).pathExtension.lowercased(), name = docState.displayTitle as NSString
        return !ending.isEmpty && name.pathExtension.lowercased() == ending ? name.deletingPathExtension : docState.displayTitle
    }

    @ViewBuilder private var fileActions: some View {
        if !groupName.isEmpty { Text(groupName) }
        if canChange {
            Button("Rename…", systemImage: "pencil") { renaming = true }
        }
        if let groupMenu { groupMenu }
    }

    var body: some View {
        #if DEBUG
        if sampleState != nil, room == "!sample-doc-notes:totality.app",
           ["comments", "m-comment"].contains(DebugSampleAssets.page ?? "") {
            // The route already owns a sheet. Presenting a second one during its
            // transition can drop the request before the document appears.
            Group {
                if sampleState == "sample", DebugSampleAssets.page == "m-comment" {
                    sampleCommentMenu
                        .presentationBackground(.clear)
                        .presentationBackgroundInteraction(.enabled)
                        .presentationDragIndicator(.hidden)
                } else {
                    commentsContent.halfSheet()
                }
            }
            .onChange(of: replay) { comments = Self.comments(replay, fileID: fileID) }
        } else {
            document
        }
        #else
        document
        #endif
    }

    #if DEBUG
    @ViewBuilder private var sampleCommentMenu: some View {
        #if os(iOS)
        if #available(iOS 18, *) {
            commentsSection(titled: false).containerBackground(.clear, for: .navigation)
        } else {
            commentsSection(titled: false)
        }
        #else
        commentsSection(titled: false)
        #endif
    }
    #endif

    private var document: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: 0) {
            if offline { OfflineLine().padding(.horizontal, Space.s4) }
            if accessLost || isVoided {
                HeaderButton("Back", systemImage: "chevron.left") { dismiss() }.padding(Space.s4)
            } else if file == nil {
                PageBar(onBack: { dismiss() }) {
                    PageBarTitle(docState.displayTitle, detail: attribution)
                } trailing: {
                    HeaderButton("Comments", systemImage: "bubble.left") { showingComments = true }
                    HeaderMenu("More", systemImage: "ellipsis") { documentActions }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s3)
            }
            if sampleState == "loading" {
                LoadingCard("Docs", status: "Opening document")
            } else if sampleState == "failed" {
                ProblemCard("Couldn’t open document", systemImage: "exclamationmark.triangle", detail: "Check your connection and try again.")
            } else if let file, let articles {
                GroupFileView(attachment: file, title: fileTitle(file), model: articles, openComments: { showingComments = true }) { fileActions }
                    .id(file.id)
            } else if accessLost {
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
                        .font(Typeface.display)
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
                    ZStack(alignment: .topLeading) {
                        WritingEditorView(controller: editor, webView: editor.webView)
                            .opacity(previewing ? 0 : 1)
                            .accessibilityHidden(previewing)
                        if previewing {
                            documentPreview
                        }
                    }
                    .frame(maxHeight: .infinity)
                    if !previewing { privateCopyCard.padding(.horizontal, Space.s4) }
                }
                .safeAreaInset(edge: .bottom) {
                    WritingBar(controller: editor, place: .group, beginGroupEdit: beginEditing,
                               onSynced: blocks == nil ? nil : { Task { await openPicker() } })
                }
            } else {
                // The same page, which can't be typed in, so words can still be chosen and marked.
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(docState.displayTitle)
                        .font(Typeface.title)
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(.horizontal, Space.s4)
                        .padding(.top, Space.s3)
                    statusRow
                        .padding(.horizontal, Space.s4)
                    if !visibleAttachments.isEmpty {
                        attachmentStrip
                            .padding(.horizontal, Space.s4)
                    }
                    ZStack(alignment: .topLeading) {
                        if file == nil {
                            WritingEditorView(controller: editor, webView: editor.webView)
                                .opacity(editor.phase == .ready ? 1 : 0)
                                .accessibilityHidden(editor.phase != .ready)
                            if editor.phase != .ready { documentPreview }
                        }
                    }
                    .frame(maxHeight: .infinity)
                    privateCopyCard.padding(.horizontal, Space.s4)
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
        .task(id: docState.photos.count) { await openPhotos() }
        .sheet(isPresented: $showingCopy) {
            NavigationStack {
                ScrollView {
                    Text(pending?.text ?? copiedText ?? (baseProse == nil ? DocBlocks.join(visibleProseBlocks.map(\.text)) : editor.text))
                        .font(Typeface.body).padding(Space.s4).textSelection(.enabled)
                }
                    .sheetHeader("Your own copy", onClose: { showingCopy = false })
            }
        }
        .sheet(isPresented: $showingComments) {
            commentsSheet
        }
        .alert("Rename", isPresented: $renaming) {
            TextField("Name", text: $title)
            Button("Save") { Task { await saveTitle() } }
            Button("Cancel", role: .cancel) { title = postedTitle }
        }
        .sheet(isPresented: $showingBlockPicker) {
            SyncedBlockPicker(docRoom: room, lookup: blocks, onInsert: { source in await insertSynced(source) },
                              selectedText: pickerSelection?.text)
        }
        .sheet(item: $tappedBlock) { info in
            SyncedBlockDetail(info: info, docRoom: room, canEditDoc: canEdit, lookup: blocks) { current in
                await unlink(current)
            }
        }
        .task(id: editor.syncedRooms) { await refreshEditorBlocks(editor.syncedRooms) }
        .sheet(isPresented: $showingPublish) {
            if let page = webPage { page }
        }
        .sheet(item: $article) { article in
            if let articles { DocArticleView(article: article, model: articles, webPage: webPage) }
        }
        .modifier(WritingMarking(source: markSource, editor: editor, showsMarks: $showsMarks))
        .task {
            WritingTiming.tap()
            #if DEBUG
            if DebugSampleAssets.page == "gmarks" { showsMarks = true }
            #endif
            await openEditorIfNeeded()
        }
        .onChange(of: editor.phase) {
            if editingBody, editor.phase == .ready { editor.focus() }
        }
        .onChange(of: offline) { if !offline { Task { await flushAll() } } }
        .onChange(of: accessLevel) { old, new in
            guard (old >= 50) != (new >= 50) else { return }
            Task {
                if new < 50 { await rescue() }
                // The page is loaded again, to be typed in or not.
                baseProse = nil
                await openEditorIfNeeded()
            }
        }
        .task(id: replay) {
            await take(replay)
            if pending != nil, !offline, canEdit { await saveBlocks() }
        }
        .task(id: editor.revision) {
            guard canEdit, baseProse != nil, editor.revision != savedRevision else { return }
            await checkpointWords()
            try? await Task.sleep(for: Self.savePause)
            guard !Task.isCancelled else { return }
            // On its own, so typing on doesn't stop a save that's under way.
            await Task { await saveBlocks() }.value
        }
        .onDisappear {
            GroupDocAttachmentCrypto.cleanupDecryptedLaunchDirectory()
            guard canEdit else { return }
            Task { await flushAll() }
        }
    }

    private var previewing: Bool {
        editor.phase != .ready || (!editingBody && pending == nil && (savedCopy || showsSampleCopy))
    }

    private func beginEditing() {
        guard !editingBody else { return }
        editingBody = true
        if editor.phase == .ready { editor.focus() }
    }

    #if DEBUG
    @ScaledMetric(relativeTo: .body) private var caretHeight = Space.s5
    #endif

    /// A paragraph as its words and its photos, in order.
    private func wordsAndPhotos(_ text: String) -> some View {
        ForEach(Array(PhotoReferences.pieces(of: text).enumerated()), id: \.offset) { _, piece in
            switch piece {
            case .text(let words): DocWords.paragraph(words)
            case .photo(let id): DocPhotoView(isKnown: docState.photos[id] != nil) { try await photo(id) }
            }
        }
    }

    /// One of the room's photos. Nothing once this person has lost the doc.
    private func photo(_ id: UUID) async throws -> NotePhoto? {
        guard !accessLost, !isVoided else { return nil }
        if let kept = photos[id] { return kept }
        guard let record = docState.photos[id], let rooms = articles?.shared?.photoRooms else { return nil }
        let found = try await record.opened { try await rooms.fetchSealed($0) }
        guard !accessLost, !isVoided else { return nil }
        photos[id] = found
        return found
    }

    /// The editor shows a photo from what it was handed.
    private func openPhotos() async {
        for id in docState.photos.keys.sorted(by: { $0.uuidString < $1.uuidString }) { _ = try? await photo(id) }
        if !accessLost, !photos.isEmpty { editor.usePhotos(Array(photos.values)) }
    }

    /// The saved copy someone is reading keeps its warning cards. Otherwise it's only standing in for the page,
    /// so it lays the words out exactly as the page will.
    @ViewBuilder private var documentPreview: some View {
        if !editingBody && (savedCopy || showsSampleCopy) {
            copyPreview
        } else {
            openingPreview
        }
    }

    private var openingPreview: some View {
        let text = pending?.text ?? DocBlocks.join(visibleProseBlocks.map(\.text))
        let words = DocWords(text: text, photos: Array(photos.values), synced: previewSyncedBlock)
        let edit: (() -> Void)? = canEdit ? { beginEditing() } : nil
        return DocWordsPage(words: words, onTap: edit, footer: { previewFooter })
    }

    private func previewSyncedBlock(_ source: String) -> AnyView {
        let card = SyncedBlockCard(source: source, docRoom: room, canEditDoc: false, lookup: blocks) { _ in false }
        return AnyView(card)
    }

    private var previewFooter: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if case .failed(let message) = editor.phase {
                Text(message).font(Typeface.callout)
                Button("Try again") { Task { await editor.retry() } }
            }
            privateCopyCard
        }
        .padding(Space.s4)
    }

    private var copyPreview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if case .failed(let message) = editor.phase {
                    Text(message).font(Typeface.callout)
                    Button("Try again") { Task { await editor.retry() } }
                }
                LazyVStack(alignment: .leading, spacing: Space.s4) {
                    if let pending {
                        SharedBlockText(text: pending.text)
                    } else {
                        ForEach(visibleProseBlocks) { block in
                            if let source = SyncedBlockText.referencedRoom(block.text) {
                                SyncedBlockCard(source: source, docRoom: room, canEditDoc: false, lookup: blocks) { _ in false }
                            } else if let warning = ReaderGroupDocHost.warningText(block.text) {
                                HStack(spacing: Space.s3) {
                                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.current.gold.color)
                                    DocWords.paragraph(warning)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(Space.s4)
                                .background(Theme.current.chip.color, in: RoundedRectangle(cornerRadius: Space.s4))
                            } else {
                                #if DEBUG
                                if ReaderGroupDocHost.sampleCaret(room: room, state: sampleState, block: block) {
                                    wordsAndPhotos(block.text)
                                        .padding(.leading, Space.s1)
                                        .overlay(alignment: .topLeading) {
                                            Rectangle().fill(Theme.current.plum.color)
                                                .frame(width: Space.hairline * 2, height: caretHeight)
                                                .accessibilityHidden(true)
                                        }
                                } else {
                                    wordsAndPhotos(block.text)
                                }
                                #else
                                wordsAndPhotos(block.text)
                                #endif
                            }
                        }
                    }
                }
                .lineSpacing(Space.s1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: beginEditing)
                .accessibilityAction(named: "Edit document") { beginEditing() }
                privateCopyCard.padding(.top, Space.s3)
            }
            .padding(Space.s4)
        }
    }

    private var attribution: String {
        guard let latest = docState.editors.values.max(by: { $0.1 < $1.1 }) else { return groupName }
        let when = abs(latest.1.timeIntervalSinceNow) < 60 ? "now" : latest.1.formatted(.relative(presentation: .named))
        return latest.0 + ", " + when
    }

    @ViewBuilder private var documentActions: some View {
        if !groupName.isEmpty { Text(groupName) }
        if canChange { Button("Rename", systemImage: "pencil") { renaming = true } }
        if fileID == nil { Button("Marks", systemImage: "highlighter") { showsMarks = true } }
        if canEdit { Button("Synced block", systemImage: "arrow.triangle.2.circlepath") { beginEditing(); Task { await openPicker() } } }
        if let articles {
            Button("Save to my Reader", systemImage: "book") {
                Task {
                    await editor.flush()
                    let body = baseProse == nil ? DocBlocks.join(visibleProseBlocks.map(\.text)) : editor.text
                    savedCopy = await articles.newNote(title: title, body: body) != nil
                    if savedCopy { copiedText = body }
                    else { errorMessage = "Couldn’t save to Reader." }
                }
            }
        }
        if canStartArticle { Button("Publish as an article…", systemImage: "newspaper") { Task { await startArticle() } }.disabled(isCopying) }
        if publishing != nil && docState.docID != nil && !docState.isClosed {
            Button(canPublish ? "Publish to the web…" : "Web", systemImage: "globe") { showingPublish = true }
        }
        if let groupMenu { groupMenu }
    }

    private var showsSampleCopy: Bool {
        #if DEBUG
        return sampleState == "sample" && !["gmarks", "gread"].contains(DebugSampleAssets.page)
        #else
        return false
        #endif
    }

    private var statusRow: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            if let accessLine { accessLine }
            else {
                Label(canEdit ? (isSaving ? "Saving…" : (editor.revision == savedRevision ? "Can edit" : "Editing"))
                      : (canComment ? "Can comment" : "View only"), systemImage: "eye")
                    .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            }
        }
    }

    @ViewBuilder private var privateCopyCard: some View {
            if (pending != nil && (offline || errorMessage != nil)) || savedCopy || showsSampleCopy {
                Button { showingCopy = true } label: {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundStyle(Theme.current.plum.color)
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text("Your own copy").font(Typeface.headline)
                            #if DEBUG
                            if showsSampleCopy {
                                Text("Kept from Tuesday, when you were offline").font(Typeface.caption)
                                    .foregroundStyle(Theme.current.textSecondary.color)
                            }
                            #endif
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.itemCard()
                }
            }
    }

    private var commentsSheet: some View {
        NavigationStack { commentsContent }.halfSheet()
    }

    private var commentsContent: some View {
        Group {
            if sampleState == "loading" { LoadingCard("Comments", status: "Loading comments") }
            else if sampleState == "failed" {
                ProblemCard("Couldn’t load comments", systemImage: "exclamationmark.triangle", detail: "Check your connection and try again.")
            } else {
                commentsSection(titled: false)
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
            }
        }
        .sheetHeader("Comments", close: "Close", onClose: {
            if showingComments { showingComments = false } else { dismiss() }
        })
    }

    private var attachmentStrip: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            ForEach(visibleAttachments) { attachment in
                GroupDocAttachmentCard(attachment: attachment, reader: articles)
            }
        }
    }

    private func commentsSection(titled: Bool) -> some View {
        let versions = fileVersions ?? ReaderGroupDocHost.history(of: fileID, room: room, replay: replay)
        return GroupDocCommentsSection(comments: comments, canComment: canComment, isBusy: isPostingComment, titled: titled) { value in
            guard canComment, !isPostingComment else { return false }
            isPostingComment = true
            defer { isPostingComment = false }
            do {
                try await postComment(GroupDocCommentPost(targetID: fileID, text: value).encoded())
                return true
            } catch { return false }
        }
        .environment(\.docFileVersions, versions)
    }

    private func openEditorIfNeeded() async {
        guard fileID == nil, !accessLost, !isVoided, docState.isComplete, baseProse == nil, file == nil else { return }
        // The words are on screen already; the page gets ready behind them.
        async let page: Void = editor.start()
        guard !accessLost else { return }
        let prose = visibleProseBlocks
        if canEdit, let draft = await drafts?.docDrafts()[room], draft.docID == docState.docID {
            pending = draft
        }
        guard baseProse == nil else {
            await page
            return
        }
        let text = pending?.text ?? DocBlocks.join(prose.map(\.text))
        editor.onSynced = { source, index in Task { await openTapped(source, index: index) } }
        editor.onOpen = { openURL($0) }
        editor.load(text, docs: [], photos: Array(photos.values), readOnly: !canEdit)
        baseProse = pending?.original.flatMap { try? JSONDecoder().decode([SharedBlock].self, from: $0) } ?? prose
        theirChangesWait = pending != nil
        savedRevision = pending == nil ? editor.revision : -1
        if pending != nil { await saveBlocks() }
        await page
    }

    /// Someone else changed the doc while it's open. With nothing unsaved here, the editor takes the new text;
    /// otherwise the next save sends only the paragraphs changed here.
    private func take(_ replay: GroupDocReplay) async {
        guard !accessLost else { return }
        comments = Self.comments(replay, fileID: fileID)
        fileVersions = ReaderGroupDocHost.history(of: fileID, room: room, replay: replay)
        isVoided = replay.isVoided
        roomMarks = RoomMarkList.read(replay.sanitizedHistory).marks
        let built = Self.read(replay, room: room, fileID: fileID)
        guard built != docState else { return }
        // A title typed here and not posted yet stays; otherwise the room's wins.
        if title == postedTitle { title = built.title }
        postedTitle = built.title
        titleRev = max(titleRev, built.titleRev)
        docState = built
        guard fileID == nil, docState.isComplete else { return }
        guard baseProse != nil else { return await openEditorIfNeeded() }
        await editor.flush()
        guard !Task.isCancelled, !isSaving, editor.revision == savedRevision else {
            // Shown once what's being typed here has been sent.
            theirChangesWait = true
            return
        }
        await show(visibleProseBlocks)
    }

    /// Puts the doc as the room has it on the page. Only when nothing here is unsaved.
    private func show(_ prose: [SharedBlock]) async {
        theirChangesWait = false
        guard prose != baseProse else { return }
        let text = DocBlocks.join(prose.map(\.text))
        if text != editor.text {
            guard let taken = await editor.takeTheirs(text) else {
                theirChangesWait = true
                return
            }
            savedRevision = taken
        } else {
            savedRevision = editor.revision
        }
        baseProse = prose
    }

    private func flushAll() async {
        await editor.flush()
        await saveBlocks()
        await saveTitle()
    }

    private func saveTitle() async {
        guard canChange, let docID = docState.docID else { return }
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SharedDocPost.titleLimit))
        guard trimmed != postedTitle else { return }
        let nextRev = max(docState.titleRev, titleRev) + 1
        do {
            errorMessage = nil
            var posted = trimmed
            if let fileID {
                // A folder's files have no titles of their own: the name is the file's.
                guard !trimmed.isEmpty, var block = docState.blocks[fileID], let file = GroupDocAttachmentCrypto.parseBlock(block.text) else {
                    title = postedTitle
                    return
                }
                let renamed = file.renamed(trimmed)
                posted = renamed.filename
                block.text = try GroupDocAttachmentCrypto.blockText(for: renamed)
                block.rev = nextRev
                try await postMutation(try SharedDocPost(kind: .blocks, docID: docID, blocks: [block]).encoded())
            } else {
                try await postMutation(try SharedDocPost(kind: .title, docID: docID, title: trimmed, titleRev: nextRev).encoded())
            }
            titleRev = nextRev
            postedTitle = posted
            title = posted
        } catch SharedRoomError.notAllowed {
            await rescue()
            wipeLocalStateForAccessLoss()
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                await rescue()
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Persist the editor revision before the network debounce. A later acknowledgement
    /// removes only its own revision, even if more text arrived during the send.
    private func checkpointWords() async {
        guard let drafts, let id = docState.docID, let base = baseProse, editor.revision != savedRevision else { return }
        let revision = editor.revision
        let value = editor.text
        let changes = DocBlocks.changes(from: base, to: value, current: docState.blocks)
        do {
            if changes.isEmpty {
                if let pending { try await drafts.finishDraft(pending) }
                if revision == editor.revision { pending = nil }
                return
            }
            let payloads = try SharedDocPost.chunked(changes, first: SharedDocPost(kind: .blocks, docID: id),
                                                      rest: .blocks, preserveBase: true) ?? []
            let draft = GroupDocDraft(group: groupRoom, room: room, docID: id, title: title, text: value,
                                      payloads: payloads, original: try JSONEncoder().encode(base))
            try await drafts.keepDraft(draft)
            if editor.revision == revision { pending = draft }
        } catch { errorMessage = "Couldn’t save your changes on this device." }
    }

    /// Saves until nothing typed is left, so words typed during a save, even just before leaving, go out too.
    private func saveBlocks() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        while canEdit, baseProse != nil, editor.revision != savedRevision {
            guard await saveOnce() else { return }
        }
    }

    /// Whether what was typed when it started is now in the room.
    private func saveOnce() async -> Bool {
        guard let docID = docState.docID, let currentBase = baseProse else { return false }
        let revision = editor.revision
        let text = editor.text
        let proseMap = Dictionary(uniqueKeysWithValues: visibleProseBlocks.map { ($0.id, $0) })
        let previous = pending
        let original = previous?.original.flatMap { try? JSONDecoder().decode([SharedBlock].self, from: $0) }
        let changed = DocBlocks.changes(from: currentBase, to: text, current: proseMap)
        guard !changed.isEmpty else {
            if let previous { try? await drafts?.finishDraft(previous); pending = nil }
            savedRevision = revision
            if theirChangesWait, editor.revision == revision { await show(visibleProseBlocks) }
            return true
        }
        do {
            errorMessage = nil
            let first = SharedDocPost(kind: .blocks, docID: docID)
            let payloads: [String]
            if let previous, previous.text == text, original == nil || original == currentBase {
                payloads = previous.payloads
            } else {
                payloads = try SharedDocPost.chunked(changed, first: first, rest: .blocks, preserveBase: true) ?? []
            }
            let draft = GroupDocDraft(group: groupRoom, room: room, docID: docID, title: title, text: text, payloads: payloads, original: try JSONEncoder().encode(currentBase))
            try await drafts?.keepDraft(draft)
            pending = draft
            guard !payloads.isEmpty else {
                errorMessage = "That paragraph is too long to send."
                await rescue()
                return false
            }
            guard canEdit else { await rescue(); return false }
            let alreadySent = Set(replay.sanitizedHistory.events.compactMap { event -> String? in
                guard case .post(_, let sender, _, let body) = event, sender.lowercased() == username?.lowercased() else { return nil }
                return body
            })
            for payload in payloads where !alreadySent.contains(payload) { try await postMutation(payload) }
            try await drafts?.finishDraft(draft)
            if pending?.id == draft.id { pending = nil }
            // Advance local base so repeated saves produce incremental diffs cleanly.
            let sent = payloads.compactMap(SharedDocPost.decode).flatMap { $0.blocks ?? [] }
            let nextBlocks = DocBlocks.applying(sent, to: currentBase)
            baseProse = nextBlocks
            savedRevision = revision
            if theirChangesWait, editor.revision == revision {
                var merged = docState
                for payload in payloads where !alreadySent.contains(payload) {
                    if let post = SharedDocPost.decode(payload) { _ = merged.apply(post, sender: username ?? "", date: .now) }
                }
                docState = merged
                await show(visibleProseBlocks)
            }
            return true
        } catch SharedRoomError.notAllowed {
            await rescue()
            wipeLocalStateForAccessLoss()
        } catch {
            if case .notAllowed = error as? SharedRoomError {
                await rescue()
                wipeLocalStateForAccessLoss()
            } else {
                errorMessage = error.localizedDescription
            }
        }
        return false
    }

    private func rescue() async {
        guard !rescuing, let pending, let articles else { return }
        rescuing = true
        defer { rescuing = false }
        if await articles.newNote(title: pending.title + " — Your own copy", body: pending.text) != nil {
            try? await drafts?.finishDraft(pending)
            if self.pending?.id == pending.id { self.pending = nil }
            copiedText = pending.text
            savedCopy = true
        }
    }

    private func wipeLocalStateForAccessLoss() {
        accessLost = true
        showingComments = false
        showingCopy = false
        docState = SharedDocState(room: room, isEncrypted: true)
        baseProse = nil
        comments = []
        title = ""
        postedTitle = ""
        titleRev = 0
        errorMessage = nil
        editor.load("", docs: [])
        GroupDocAttachmentCrypto.cleanupDecryptedLaunchDirectory()
    }
}

struct GroupDocAttachmentCard: View {
    let attachment: GroupDocAttachment
    /// Opens it on the Reader's pages. Without it, or for a file the Reader can't show, it's fetched to save.
    var reader: ReaderModel?
    @State private var isReading = false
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
                    SharePill("Save", item: exportedURL, isProminent: true)
                } else if reader != nil, GroupFileView<EmptyView>.shows(attachment.filename) {
                    HeaderPill("Open", isProminent: true) { isReading = true }
                } else if downloadBlob != nil {
                    HeaderPill("Download", isProminent: true) {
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
        .sheet(isPresented: $isReading) {
            if let reader {
                NavigationStack {
                    GroupFileView(attachment: attachment, title: (attachment.filename as NSString).deletingPathExtension, model: reader) { EmptyView() }
                }
            }
        }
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
            let sealed = try await GroupDocAttachmentCrypto.fetch(attachment, piece: downloadBlob)
            defer { try? FileManager.default.removeItem(at: sealed) }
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
