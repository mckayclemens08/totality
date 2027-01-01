import SwiftUI
import TotalityCore
import TotalityUI

/// A shared doc open (issue 228). Editors write in the same writing page as a private doc; a save posts
/// only the paragraphs they changed. Viewers read it. Others' changes come in while it's open.
struct SharedDocScreen: View {
    let room: String
    let model: ReaderModel
    let shared: SharedDocsModel
    @Environment(\.dismiss) private var dismiss

    private static let savePause = Duration.milliseconds(900)
    private static let settlePause = Duration.milliseconds(400)
    private static let pollPause = Duration.seconds(30)

    @State private var editor = WritingEditorController()
    /// The blocks the editor's text was last matched to. A save posts what changed since.
    @State private var base: [SharedBlock]?
    /// The editor revision that matches `base`, so typing since then is known to be unsaved.
    @State private var savedRevision = 0
    @State private var isSaving = false
    @State private var title = ""
    /// The title as the room last had it, so a title being typed isn't overwritten.
    @State private var postedTitle = ""
    @State private var showsPeople = false
    @State private var showsInvite = false
    @State private var showsComments = false
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @State private var chatShare: ShareRequest?
    @State private var showsMarks = false
    @Environment(\.openURL) private var openURL

    private var markShelf: RoomMarkShelf {
        let state = doc, model = model, shared = shared, room = room
        let id: UUID? = state?.docID
        var level = 0
        if let own = shared.own, let role = state?.role(of: own) {
            // Viewers may still remove their own earlier room marks. New marks are private.
            level = role.rawValue
        }
        var post: (@MainActor (String) async throws -> Void)? = nil
        if state?.isClosed == false {
            post = { payload in
                guard await shared.comment(payload, in: room) else {
                    throw SharedRoomError.failed("That mark couldn’t be saved. Try again.")
                }
            }
        }
        let found: [RoomMark] = state?.marks.marks ?? []
        return RoomMarkShelf(
            docID: id ?? UUID(), room: found, own: shared.own, level: level, post: post,
            privateMarks: { () async -> [ReaderMarks.Version] in
                guard let id else { return [] }
                return await model.marks(of: id)
            },
            changePrivate: { (change: @escaping MarkingSession.Change) async -> [ReaderMarks.Version]? in
                guard let id else { return nil }
                return await model.changeMarks(of: id, change)
            },
            failed: { shared.notice = $0 })
    }

    private var markSource: MarkSource {
        let shelf = markShelf
        return MarkSource(
            key: room + (doc?.docID?.uuidString ?? ""), arrived: shelf.room.map(\.mark.id),
            load: {
                let shelf = markShelf
                return shelf.versions(await shelf.privateMarks())
            },
            change: { change in
                var shelf = markShelf
                return await shelf.apply(change)
            },
            cannot: { shared.notice = "These words can’t be marked." },
            who: { shelf.who($0) }, author: { shelf.author($0) }, mayRemove: { shelf.mayRemove($0) })
    }

    private var doc: SharedDocState? { shared.doc(room) }
    private var canEdit: Bool { shared.canEdit(room) }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Backdrop())
            .pageHeader(onBack: { dismiss() }) {
                PageBar(onBack: { dismiss() }) { EmptyView() } trailing: {
                    if doc?.isComplete == true {
                        HeaderButton("Comments", systemImage: "bubble.left") { showsComments = true }
                    }
                    HeaderMenu("People", systemImage: "person.2") {
                        Button("People", systemImage: "person.2") { showsPeople = true }
                        Button("Marks", systemImage: "highlighter") { showsMarks = true }
                        if chatSharePresenter != nil, let doc, doc.isComplete, doc.isEncrypted, !doc.isClosed,
                           let me = shared.own, doc.member(me)?.isInvited == false,
                           let item = doc.docID, let link = SharedRoomLink(kind: .doc, room: room, item: item) {
                            Button("Send in a chat", systemImage: "bubble.left") {
                                chatShare = ShareRequest(roomLink: link, title: doc.displayTitle)
                            }
                        }
                        if let doc, doc.isComplete {
                            Button("Save to my Reader", systemImage: "doc.badge.plus") {
                                Task {
                                    await flushAndSave()
                                    // What's on the page, not the doc as it was when the menu opened.
                                    let latest = shared.doc(room) ?? doc
                                    let mine = canEdit && base != nil
                                    if await model.keepPrivateCopy(of: room, title: mine ? title : latest.title, text: mine ? editor.text : latest.text) != nil,
                                       shared.notice == nil {
                                        shared.notice = "Saved to the top of your Reader."
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .sheet(isPresented: $showsComments) {
                SharedDocCommentsSheet(shared: shared, room: room)
            }
            .sheet(isPresented: $showsPeople) {
                SharedPeopleSheet(
                    model: model, shared: shared, room: room,
                    onInvite: {
                        showsPeople = false
                        showsInvite = true
                    },
                    onGone: { dismiss() },
                    onDone: { showsPeople = false }
                )
            }
            .sheet(isPresented: $showsInvite) {
                ShareDocSheet(model: model, shared: shared, target: .room(room)) { _ in showsInvite = false }
            }
            .chatShareSheet(item: $chatShare)
            .alert("Shared doc", isPresented: Binding(get: { shared.notice != nil }, set: { if !$0 { shared.notice = nil } })) {
                Button("OK", role: .cancel) { shared.notice = nil }
            } message: {
                Text(shared.notice ?? "")
            }
            .task {
                WritingTiming.tap()
                title = doc?.title ?? ""
                postedTitle = title
                async let page: Void = editor.start()
                await shared.reload(room)
                await page
                await open()
                #if DEBUG
                if DebugSampleAssets.page == "doc-share" { showsPeople = true }
                if DebugSampleAssets.page == "shared-comments" { showsComments = true }
                #endif
            }
            .modifier(WritingMarking(source: markSource, editor: editor, showsMarks: $showsMarks))
            .onChange(of: canEdit) {
                // Made an editor, or no longer one: the page is loaded again to match.
                Task { if base != nil { await open() } }
            }
            .task(id: editor.revision) {
                guard canEdit, base != nil, editor.revision != savedRevision else { return }
                try? await Task.sleep(for: Self.savePause)
                guard !Task.isCancelled else { return }
                // On its own, so typing on doesn't stop a save that's under way.
                await Task { await save() }.value
            }
            .task {
                // Others' changes arrive as they're posted. This is for one the phone wasn't told about.
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.pollPause)
                    guard !Task.isCancelled else { return }
                    await catchUp()
                }
            }
            .task(id: shared.arrivals[room]) {
                guard shared.arrivals[room] != nil else { return }
                // A long save comes as several posts, so they're read together.
                try? await Task.sleep(for: Self.settlePause)
                guard !Task.isCancelled else { return }
                await catchUp()
            }
            .task(id: PhotosShown(isReady: base != nil, photos: doc?.shownPhotos.map(\.id) ?? [])) {
                guard base != nil, let doc, !doc.shownPhotos.isEmpty else { return }
                _ = await shared.photos(in: room, shownBy: doc.text)
                guard !Task.isCancelled else { return }
                editor.usePhotos(shared.openedPhotos(in: room))
            }
            .onDisappear {
                Task { await leave() }
            }
    }

    @ViewBuilder private var content: some View {
        let theme = Theme.current
        if doc == nil {
            ReaderMessage(
                systemImage: "person.2.slash",
                title: "This doc isn't shared with you now",
                detail: "Its owner may have stopped sharing it, or removed you."
            )
        } else if let doc, !doc.isComplete {
            let isOwner = shared.isOwner(room)
            let hasOthers = shared.hasOtherMembers(doc)
            VStack(spacing: Space.s3) {
                ReaderMessage(
                    systemImage: "hourglass",
                    title: isOwner && !hasOthers ? "Couldn't open this doc" : "Waiting for a copy",
                    detail: isOwner
                        ? (hasOthers
                            ? "This device can't open the doc it shared yet, so it asked the people in it for a copy. It opens when one of them next has Totality open."
                            : "No one else is in this shared room to resend its encryption key.")
                        : "You joined after this doc was shared, so this device asked the people in it for a copy. It opens when an editor next has Totality open."
                )
                if let copy = model.privateCopy(of: doc) {
                    // The private copy it was shared from is still in Recently Deleted: bring it back.
                    Button("Restore your copy") {
                        Task {
                            await model.restore(copy.item)
                            shared.notice = "\(copy.item.displayTitle) is back in your Reader."
                        }
                    }
                    .buttonStyle(TextPress())
                    .font(Typeface.callout)
                    .foregroundStyle(theme.accent.color)
                }
                if isOwner {
                    Button("Remove from Shared", role: .destructive) {
                        Task {
                            if await shared.stopSharing(room) != nil {
                                dismiss()
                            }
                        }
                    }
                    .buttonStyle(TextPress())
                    .font(Typeface.callout)
                    .padding(.bottom, Space.s6)
                }
            }
        } else if canEdit {
            VStack(alignment: .leading, spacing: Space.s2) {
                TextField("Title", text: $title, prompt: .prompt("Title"))
                    .font(Typeface.title)
                    .textFieldStyle(.plain)
                    .foregroundStyle(theme.textPrimary.color)
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s4)
                    .onSubmit { Task { await shared.rename(room, to: title) } }
                statusLine
                    .padding(.horizontal, Space.s4)
                WritingSurface(editor: editor, words: waitingWords)
            }
            .safeAreaInset(edge: .bottom) {
                WritingBar(controller: editor)
            }
        } else if let doc {
            // The same page, which can't be typed in, so words can still be chosen and marked.
            VStack(alignment: .leading, spacing: Space.s3) {
                Text(doc.displayTitle)
                    .font(Typeface.title)
                    .foregroundStyle(theme.textPrimary.color)
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s4)
                statusLine
                    .padding(.horizontal, Space.s4)
                WritingSurface(editor: editor, words: waitingWords)
            }
        }
    }

    /// What's already here of the doc, shown while the page gets ready.
    private var waitingWords: DocWords? {
        guard let text = base == nil ? doc.flatMap({ $0.isComplete ? $0.text : nil }) : editor.text else { return nil }
        return DocWords(text: text, photos: shared.openedPhotos(in: room), docs: model.docTitles)
    }

    private var statusLine: some View {
        let others = (doc?.members.count ?? 1) - 1
        let people = others == 0 ? "Only you" : "Shared with \(others)"
        let role = canEdit ? (isSaving ? "saving" : (editor.revision == savedRevision ? "saved" : "editing")) : "you can view"
        return EncryptedLabel(detail: "\(people) · \(role)")
    }

    /// Puts the doc in the editor once the room has it.
    private func open() async {
        guard let doc, doc.isComplete else { return }
        title = doc.title
        postedTitle = doc.title
        editor.onOpen = { openURL($0) }
        editor.onRefresh = { await catchUp() }
        editor.load(doc.text, docs: model.docTitles, photos: shared.openedPhotos(in: room), readOnly: !canEdit)
        base = doc.visibleBlocks
        savedRevision = editor.revision
        await editor.start()
    }

    /// The page is going away. Words that couldn't be sent are kept, encrypted, as a doc in the Reader.
    private func leave() async {
        guard base != nil, canEdit || editor.revision != savedRevision else { return }
        let last = doc
        let titled = await flushAndSave()
        guard editor.revision != savedRevision else {
            if !titled { model.notice = "The new title “\(title)” wasn’t sent, so the doc keeps its old one." }
            return
        }
        let name = "\(last?.displayTitle ?? "Shared doc") (not sent)"
        if await model.keepPrivateCopy(of: room, title: name, text: editor.text) != nil {
            savedRevision = editor.revision
            model.notice = "Your latest changes weren't sent. They're kept as “\(name)” at the top of your Reader."
        }
    }

    /// False when a new title didn't reach the room.
    @discardableResult
    private func flushAndSave() async -> Bool {
        guard canEdit, base != nil else { return true }
        await editor.flush()
        // A save already under way takes in what was just flushed. Judging before it's done would call
        // words that are about to be sent "not sent".
        while isSaving {
            // A cancelled sleep returns at once, so it has to give the save a turn or this would never end.
            do { try await Task.sleep(for: .milliseconds(50)) } catch { await Task.yield() }
        }
        await save()
        guard let doc, title != doc.title else { return true }
        return await shared.rename(room, to: title)
    }

    /// One at a time; anything typed while a save runs lands on the next loop.
    private func save() async {
        guard !isSaving, var current = base else { return }
        isSaving = true
        defer { isSaving = false }
        while editor.revision != savedRevision {
            let revision = editor.revision
            guard let after = await shared.save(room, base: current, text: editor.text) else { return }
            current = after
            base = after
            savedRevision = revision
        }
    }

    /// Reads the room again. With nothing unsaved here, the editor takes others' changes.
    private func catchUp() async {
        let wasComplete = doc?.isComplete == true
        await shared.reload(room)
        guard let doc, doc.isComplete else { return }
        if !wasComplete || base == nil {
            await open()
            return
        }
        // A title typed here and not posted yet stays; otherwise the room's wins.
        if title == postedTitle, doc.title != title {
            title = doc.title
        }
        postedTitle = doc.title
        guard !isSaving, let base else { return }
        await editor.flush()
        guard editor.revision == savedRevision, doc.visibleBlocks != base else { return }
        if doc.text != editor.text {
            guard let taken = await editor.takeTheirs(doc.text) else { return }
            savedRevision = taken
        } else {
            savedRevision = editor.revision
        }
        self.base = doc.visibleBlocks
    }
}

/// Which photos an open doc needs, so they're fetched again only when that changes.
private struct PhotosShown: Equatable {
    let isReady: Bool
    let photos: [UUID]
}

/// One block of a doc for reading: a heading, or a paragraph with its inline Markdown.
struct SharedBlockText: View {
    let text: String

    var body: some View {
        let theme = Theme.current
        let level = text.prefix { $0 == "#" }.count
        if (1...6).contains(level), text.dropFirst(level).first == " " {
            Text(String(text.dropFirst(level + 1)))
                .font(level <= 2 ? Typeface.title : Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
        } else {
            Text(Self.attributed(text))
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Someone else wrote this, so only web links stay tappable.
    static func attributed(_ text: String) -> AttributedString {
        guard var styled = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return AttributedString(text)
        }
        for run in styled.runs {
            if let link = run.link, !["https", "http"].contains(link.scheme?.lowercased() ?? "") {
                styled[run.range].link = nil
            }
        }
        return styled.underliningLinks()
    }
}

/// The groups' comments, on a doc shared with people. Sealed in the doc's own room, so only the share reads them.
struct SharedDocCommentsSheet: View {
    let shared: SharedDocsModel
    let room: String
    @Environment(\.dismiss) private var dismiss
    @State private var sending = false

    var body: some View {
        let doc = shared.doc(room)
        let me = shared.own.flatMap { doc?.member($0) }
        NavigationStack {
            Group {
                if let doc {
                    GroupDocCommentsSection(comments: doc.comments, canComment: me?.isInvited == false, isBusy: sending, titled: false) { text in
                        guard !sending, let payload = try? GroupDocCommentPost(text: text).encoded() else { return false }
                        sending = true
                        defer { sending = false }
                        return await shared.comment(payload, in: room)
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                } else {
                    ProblemCard("This doc isn't shared with you now", systemImage: "person.2.slash", detail: "Its owner may have stopped sharing it, or removed you.")
                        .padding(Space.s4)
                }
            }
            .sheetHeader("Comments", close: "Close", onClose: { dismiss() })
        }
        .halfSheet()
        .environment(\.docUsername, shared.own)
        .environment(\.docCommentLevel, me.map { SharedDocState.commentLevel($0.role) } ?? 0)
        .environment(\.changeDocComment, { payload in
            // Thrown so the composer keeps what was typed.
            guard await shared.comment(payload, in: room) else { throw SharedRoomError.notAllowed }
        })
        // Others' comments arrive with the doc's other posts.
        .task(id: shared.arrivals[room]) { await shared.reload(room) }
    }
}
