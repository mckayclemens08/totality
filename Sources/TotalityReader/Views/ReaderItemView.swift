import PDFKit
import SwiftUI
import TotalityCore
import TotalityUI
import os

/// Opens one item: an editor for docs, real pages for PDFs, EPUBs and web pages, reading text for the rest.
struct ReaderItemView: View {
    /// Holds only whether it's on, and it stays with the device.
    static let readAlongKey = "reader.readAlong"

    /// Its button is on the Listen bar, so it only applies while that bar is showing. Otherwise a note
    /// left with it on couldn't be edited, and nothing on the page could turn it off.
    static func appliesReadAlong(isOn: Bool, listen: ListenController) -> Bool {
        isOn && listen.current != nil
    }

    /// Only activate Read along for the item that Listen is actually playing, so another item never
    /// shows an inactive or mismatched read-along view over itself.
    static func appliesReadAlong(isOn: Bool, listen: ListenController, for itemID: UUID) -> Bool {
        appliesReadAlong(isOn: isOn, listen: listen) && listen.current?.id == itemID
    }

    let item: ReaderItem
    let model: ReaderModel
    /// More actions from whoever opened this, such as a Drive file's Edit and Import, so the header keeps
    /// one More menu.
    var extraActions: AnyView?
    /// A line that stays under the header, such as where a Drive file is kept.
    var banner: AnyView?
    /// Somewhere else's file, such as a group's, which a reminder, a task or the queue couldn't find again.
    var isBorrowed = false

    @AppStorage(Self.readAlongKey) private var readAlong = false
    @AppStorage(BookPage.plainTextKey) private var plainText = false
    @AppStorage(BookPage.scrollKey) private var scrolls = false
    @Environment(\.askTotality) private var askTotality
    @Environment(\.dismiss) private var dismiss
    @State private var contents = false
    @State private var finding = false
    @State private var turnRequest = 0
    @State private var exportBook = false
    @State private var showingTypography = false
    @State private var readingSection: String?
    @State private var groupFile: ReaderAttachment?
    @Environment(\.groupFilePresenter) private var groupFilePresenter
    @Environment(\.groupDocPresenter) private var groupDocPresenter
    @State private var groupText: GroupDocText?
    @State private var chatShare: ShareRequest?
    @State private var preparingShare = false
    @State private var sharingWithPeople = false
    @State private var showingShare = false
    /// What a row in Share does once that sheet is gone.
    @State private var afterShare: (() -> Void)?
    @State private var moving = false
    @State private var remindDraft: RemindMeDraft?
    @State private var markedCopy: MarkedCopy?
    @State private var readingFocusID = UUID()
    @Environment(\.chatSharePresenter) private var chatSharePresenter

    private var openListen: () -> Void {
        { Task { await model.openListenPlayer(for: item.id) } }
    }

    private var isBook: Bool { item.kind == .file && BookPage.opens(item.mime) }

    var body: some View {
        let along = Self.appliesReadAlong(isOn: readAlong, listen: model.listen, for: item.id)
        Group {
            if item.kind == .note {
                NoteEditor(item: item, model: model, readAlong: along, onListen: openListen, readingHeader: { header() }, readerActions: { readerActions }, titleActions: { titleActions },
                           onShare: canShare ? { showingShare = true } : nil, ask: ask)
            } else if item.mime == "application/pdf" {
                PDFReader(item: item, model: model, readAlong: along, onListen: openListen, ask: ask) { header($0, hidesMore: $1) }
            } else if isBook, !plainText {
                BookPagesReader(item: item, model: model, readAlong: along, onListen: openListen, ask: ask,
                                header: { header($0) }, showingContents: $contents, finding: $finding, turnRequest: $turnRequest)
            } else {
                FileReader(item: item, model: model, readAlong: along, onListen: openListen, ask: ask) { header($0) }
            }
        }
        .onChange(of: item.id) { _, id in model.beginReading(id, token: readingFocusID) }
        .onAppear { model.beginReading(item.id, token: readingFocusID) }
        .onDisappear { model.endReading(token: readingFocusID) }
        .task(id: item.id) {
            // Listen pressed on the home tile for something that had to open first.
            guard model.listenWhenOpened else { return }
            model.listenWhenOpened = false
            await model.startListening(to: item.id)
        }
        .sheet(isPresented: $exportBook) { BookExport(item: item, model: model) }
        .sheet(isPresented: $showingTypography) { ReadingTypographySheet(isBook: isBook) }
        .chatShareSheet(item: $chatShare)
        .sheet(isPresented: $showingShare, onDismiss: {
            let action = afterShare
            afterShare = nil
            action?()
        }) {
            DocShareSheet(
                published: item.article?.publicationID != nil,
                onPerson: model.shared?.isAvailable == true ? { closeShare { sharingWithPeople = true } } : nil,
                onChat: chatSharePresenter != nil && model.attachment(for: item.id) != nil
                    ? { closeShare { preparingShare = true } } : nil,
                onGroup: groupDocPresenter != nil && item.kind == .note
                    ? { closeShare { Task { groupText = await model.groupText(of: item) } } } : nil
            )
        }
        .sheet(isPresented: $moving) {
            ReaderMoveSheet(entries: [item], library: model.library) { destination in
                Task { await model.move(item, to: destination) }
            }
        }
        .sheet(item: $groupFile) { file in groupFilePresenter?(file) }
        .sheet(item: $groupText) { copy in groupDocPresenter?(copy) }
        .sheet(isPresented: $sharingWithPeople) {
            if let shared = model.shared {
                ShareDocSheet(model: model, shared: shared, target: .item(item)) { room in
                    sharingWithPeople = false
                    if let room { shared.requestedLinkedRoom = room }
                }
            }
        }
        .task(id: preparingShare) {
            guard preparingShare else { return }
            do {
                let request = try await model.chatShare(of: item.id)
                guard !Task.isCancelled else { return }
                chatShare = request
            } catch ReaderAttachmentError.tooLarge {
                if !Task.isCancelled { model.notice = "Chats take files up to 64 MB. Add it to a group instead." }
            } catch {
                if !Task.isCancelled { model.notice = "This item couldn’t be read for sharing. Try again." }
            }
            if !Task.isCancelled { preparingShare = false }
        }
        .savesMarkedCopy($markedCopy)
        .addToTasksSheet(Bindable(model).taskDraft, maker: model.taskMaker) { made in model.notice = made.line }
        .onPreferenceChange(ReaderSectionTitle.self) { readingSection = $0 }
        .sheet(item: $remindDraft) { draft in
            RemindMeSheet(draft: draft) { remindDraft = nil }
        }
    }

    /// Asks about the words the person picked and nothing else, through the usual approval.
    private var ask: ((String) -> Void)? {
        guard let askTotality else { return nil }
        return { words in
            askTotality(AIAskContext(id: model.keepPassage(words, of: item), module: .reader, allowsOneTimeRead: true))
        }
    }

    /// Back, what's open and where in it you are, and its buttons. `more` is what only one kind of page has.
    private func header(_ more: AnyView? = nil, hidesMore: Bool = false) -> AnyView {
        var place = readingSection ?? (item.mime == "application/pdf" ? "" : item.typeName)
        if model.listen.current?.id == item.id, !isBook, item.mime != "application/pdf" {
            place += " · " + model.listen.progress.formatted(.percent.precision(.fractionLength(0)))
        }
        return AnyView(VStack(alignment: .leading, spacing: Space.s2) {
            PageBar(onBack: { dismiss() }) {
                PageBarTitle(item.displayTitle, detail: place.isEmpty ? nil : place)
            } trailing: {
                more
                if item.kind != .note, item.mime != "application/pdf", !isBook || plainText {
                    HeaderButton("Text settings", systemImage: "textformat") { showingTypography = true }
                }
                if !hidesMore {
                    HeaderMenu("More reading actions", systemImage: "ellipsis") { readerActions }
                }
            }
            banner
        })
    }

    /// The journal and other people's files are never shared or moved from here.
    private var canShare: Bool {
        DocShareSheet.offered(item, isBorrowed: isBorrowed, isMine: model.items.contains { $0.id == item.id })
    }

    private func closeShare(then action: @escaping () -> Void) {
        afterShare = action
        showingShare = false
    }

    /// A doc's own actions, under its title.
    @ViewBuilder private var titleActions: some View {
        if item.journal == nil, !isBorrowed {
            Button("Remind me", systemImage: "bell") {
                remindDraft = RemindMeDraft(
                    target: NotificationTarget(module: .reader, kind: "item", item: item.id.uuidString),
                    title: item.title.isEmpty ? "Untitled" : item.title, source: "Reader"
                )
            }
        }
        if model.taskMaker != nil, !isBorrowed {
            Button("Add to Tasks", systemImage: "checkmark.circle") { model.addToTasks(item, quote: nil) }
        }
        if let askTotality {
            Button("Ask Totality", systemImage: "sparkles") {
                askTotality(AIAskContext(id: item.id.uuidString, module: .reader, allowsOneTimeRead: true))
            }
        }
        if !isBorrowed {
            Button("Add to Up next", systemImage: "text.badge.plus") {
                Task { await model.addToQueue(item.id) }
            }
        }
        if canShare, extraActions == nil {
            Button("Move", systemImage: "folder") { moving = true }
        }
        if let extraActions {
            Divider()
            extraActions
        }
    }

    @ViewBuilder private var readerActions: some View {
        if isBook, !plainText {
            Button("Contents", systemImage: "list.bullet") { contents = true }
            Button("Text", systemImage: "textformat") { showingTypography = true }
            Button("Find", systemImage: "magnifyingglass") { finding = true }
            Button("Send or save", systemImage: "square.and.arrow.up") { exportBook = true }
            if let askTotality {
                Button("Ask about this", systemImage: "sparkles") {
                    askTotality(AIAskContext(id: item.id.uuidString, module: .reader, allowsOneTimeRead: true))
                }
            }
        }
        if let extraActions {
            extraActions
            Divider()
        }
        if item.journal == nil, !isBorrowed {
            Button("Remind me", systemImage: isBook ? "clock" : "bell") {
                remindDraft = RemindMeDraft(
                    target: NotificationTarget(module: .reader, kind: "item", item: item.id.uuidString),
                    title: item.title.isEmpty ? "Untitled" : item.title, source: "Reader"
                )
            }
        }
        if item.kind == .file {
            let tooLarge = MarkedCopy.tooLarge(item) || model.oversizedCopies.contains(item.id)
            Button(MarkedCopy.title(tooLarge: tooLarge), systemImage: "square.and.arrow.down.on.square") {
                Task { markedCopy = await model.markedCopy(of: item) }
            }
            .disabled(tooLarge)
        }
        if item.kind == .note, item.journal == nil, let shared = model.shared, shared.isAvailable,
           model.items.contains(where: { $0.id == item.id }) {
            Button("Share…", systemImage: "person.badge.plus") { sharingWithPeople = true }
        }
        if chatSharePresenter != nil, model.attachment(for: item.id) != nil {
            Button(preparingShare ? "Preparing…" : ShareWords.chat, systemImage: "bubble.left") {
                preparingShare = true
            }
            .disabled(preparingShare)
        }
        if groupFilePresenter != nil, let file = model.attachment(for: item.id) {
            Button("Add to a group", systemImage: "person.3") { groupFile = file }
        }
        if let askTotality, !isBook || plainText {
            Button("Ask Totality", systemImage: "sparkles") {
                askTotality(AIAskContext(
                    id: item.id.uuidString, module: .reader, allowsOneTimeRead: item.kind == .note || item.kind == .file
                ))
            }
        }
        if !isBorrowed {
            Button("Add to Listen queue", systemImage: "text.badge.plus") {
                Task { await model.addToQueue(item.id) }
            }
        }
        if model.taskMaker != nil, !isBorrowed {
            Button("Add to Tasks", systemImage: "checkmark.circle") { model.addToTasks(item, quote: nil) }
        }
        if isBook {
            Section("Reading options") {
                if !plainText {
                    Button("Previous page", systemImage: "chevron.left") { turnRequest -= 1 }
                    Button("Next page", systemImage: "chevron.right") { turnRequest += 1 }
                }
                Toggle("Plain text", isOn: $plainText)
                Toggle("Scroll instead of pages", isOn: $scrolls).disabled(plainText)
            }
        }
    }
}

/// The section currently on screen, supplied by the active document view.
struct ReaderSectionTitle: PreferenceKey {
    static let defaultValue: String? = nil
    static func pdf(page: Int, count: Int) -> String? {
        guard (0..<count).contains(page) else { return nil }
        return "Page \(page + 1) of \(count)"
    }

    static func reduce(value: inout String?, nextValue: () -> String?) {
        if let title = nextValue() { value = title }
    }
}

/// Reading text for EPUB, Word, and plain files, with chapters when there are any.
private struct FileReader: View {
    private static let coordinateSpaceName = "fileReaderScroll"

    let item: ReaderItem
    let model: ReaderModel
    let readAlong: Bool
    var onListen: (() -> Void)? = nil
    var ask: ((String) -> Void)?
    /// The page's header, with this page's own buttons put in.
    let header: (AnyView?) -> AnyView

    @State private var session: MarkingSession?
    @State private var showingMarks = false
    @State private var opened: ReaderMarks.Version?
    @State private var spans: [TextSpan] = []
    @State private var whole = ""

    @Environment(\.dismiss) private var dismiss
    @State private var document: ReadableDocument?
    /// What Listen reads, which isn't always what the document's paragraphs add up to.
    @State private var text: String?
    @State private var problem: String?
    @State private var target: Int?
    @State private var chapter: String?
    @State private var blocks: [FileBlock] = []
    @State private var totalUTF16Length = 0
    @State private var bookOffer: ReadingPlace?
    @State private var restoreBlockID: FileBlockID?
    @State private var pendingRestoreBlockID: FileBlockID?
    @State private var currentAnchorBlockID: FileBlockID?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(ReadingTypography.widthKey) private var columnWidth = ReadingTypography.defaults.columnWidth

    private var chapters: [(index: Int, title: String)] {
        (document?.sections ?? []).enumerated().compactMap { index, section in
            section.title.map { (index, $0) }
        }
    }

    var body: some View {
        let theme = Theme.current
        Group {
            if readAlong, let text, let document {
                ReadAlongView(item: item, model: model, text: text, headings: headings(of: document), chapter: $chapter, onListen: onListen)
            } else if document != nil, blocks.isEmpty {
                ReaderMessage(systemImage: "doc.text", title: "Nothing to read here", detail: "This file has no text to display.")
            } else if let document {
                GeometryReader { geometry in
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: Space.s4) {
                                ForEach(blocks) { block in
                                    BlockText(
                                        block: block,
                                        spans: TextSpan.within(spans, offset: block.utf16Offset, length: block.text.utf16.count),
                                        actions: actions
                                    )
                                        .id(block.id)
                                        .padding(.top, block.isSectionBreak ? (Space.s5 - Space.s4) : 0)
                                        .background(
                                            GeometryReader { blockGeo in
                                                Color.clear.preference(
                                                    key: VisibleFileBlockFramesKey.self,
                                                    value: [block.id: blockGeo.frame(in: .named(Self.coordinateSpaceName))]
                                                )
                                            }
                                        )
                                }
                            }
                            .frame(maxWidth: columnWidth, alignment: .leading)
                            .padding(Space.s4)
                            .padding(.horizontal, Space.s2)
                            .frame(maxWidth: .infinity)
                        }
                        .coordinateSpace(name: Self.coordinateSpaceName)
                        .onPreferenceChange(VisibleFileBlockFramesKey.self) { frames in
                            handleVisibleBlocks(frames, document: document)
                        }
                        .onAppear {
                            if let restore = restoreBlockID ?? currentAnchorBlockID {
                                pendingRestoreBlockID = restore
                                reader.scrollTo(restore, anchor: .top)
                                restoreBlockID = nil
                            }
                        }
                        .onChange(of: restoreBlockID) {
                            guard let restore = restoreBlockID else { return }
                            pendingRestoreBlockID = restore
                            reader.scrollTo(restore, anchor: .top)
                            restoreBlockID = nil
                        }
                        .onChange(of: opened?.revision) {
                            guard let range = opened?.mark.anchor?.locate(in: whole),
                                  let block = FileBlock.block(at: range.location, in: blocks)
                            else { return }
                            pendingRestoreBlockID = nil
                            reader.scrollTo(block.id, anchor: .top)
                        }
                        .onChange(of: target) {
                            guard let target,
                                  let firstBlock = blocks.first(where: { $0.id.section == target })
                            else { return }
                            pendingRestoreBlockID = nil
                            currentAnchorBlockID = firstBlock.id
                            reader.scrollTo(firstBlock.id, anchor: .top)
                            persist(block: firstBlock, document: document)
                            self.target = nil
                        }
                        .onChange(of: geometry.size) {
                            reanchor(with: reader)
                        }
                        .onChange(of: dynamicTypeSize) {
                            reanchor(with: reader)
                        }
                    }
                }
            } else if let problem {
                ReaderMessage(systemImage: "doc.questionmark", title: "This can't be shown", detail: problem)
            } else {
                ProgressView("Opening document")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !(readAlong && text != nil && document != nil), let onListen {
                if BookPage.opens(item.mime) {
                    VStack(spacing: Space.s3) {
                        if let bookOffer, let document, let offset = bookOffer.listen,
                           let block = FileBlock.block(at: offset, in: blocks),
                           block.utf16Offset > (blocks.first { $0.id == currentAnchorBlockID }?.utf16Offset ?? 0) {
                            let map = BookPagination(document.sections.map { $0.blocks.map(\.text).joined(separator: "\n").utf16.count })
                            let page = map.number(block.id.section, bookOffer.anchor?.fraction ?? 0)
                            PlaceOffer(page: page) {
                                self.bookOffer = nil
                                restoreBlockID = block.id
                                Task { try? await model.places?.accept(bookOffer, for: item.id) }
                            }
                        }
                        BookActions(count: session?.marks.listed.count ?? 0, listen: onListen) {
                            opened = nil
                            showingMarks = true
                        }
                    }
                    .padding(Space.s4)
                } else {
                    BookActions(count: session?.marks.listed.count ?? 0, listen: onListen) {
                        opened = nil
                        showingMarks = true
                    }
                    .padding(Space.s4)
                }
            }
        }
        .navigationTitle(item.displayTitle)
        .preference(
            key: ReaderSectionTitle.self,
            value: readAlong ? nil : chapters.first { $0.index == currentAnchorBlockID?.section }?.title
        )
        .pageHeader(onBack: { dismiss() }) {
            header(AnyView(HStack(spacing: 0) {
                if chapters.count > 1 {
                    HeaderMenu("Chapters", systemImage: "list.bullet") {
                        ForEach(chapters, id: \.index) { chapter in
                            Button(chapter.title) {
                                target = chapter.index
                                self.chapter = chapter.title
                            }
                        }
                    }
                }
            }))
        }
        .sheet(isPresented: $showingMarks, onDismiss: {
            if let opened, opened.mark.kind == .comment { session?.draft = .reply(to: opened) }
        }) {
            MarksSheet(marks: session?.marks ?? [], text: whole, onOpen: { opened = $0 }, copy: { await model.markedCopy(of: item) })
        }
        .sheet(item: Binding(get: { session?.draft }, set: { session?.draft = $0 })) { draft in
            if let session {
                NoteSheet(
                    draft: draft, replies: draft.thread.map { session.marks.replies(to: $0.mark.id) } ?? [],
                    onSave: { mark in Task { await session.add(mark) } },
                    onDelete: { version in Task { await session.erase([version.revision]) } })
            }
        }
        .onChange(of: session?.marks.map(\.revision)) { spans = TextSpan.placed(session?.marks ?? [], in: whole) }
        .task(id: item.id) {
            await load()
        }
    }

    private func load() async {
        do {
            let loadedDocument = try await model.document(of: item.id)
            let loadedText = try await model.text(of: item.id)
            if BookPage.opens(item.mime) { bookOffer = await model.places?.offered(item.id) }
            let builtBlocks = FileBlock.build(from: loadedDocument)
            let total = loadedDocument.plainText.utf16.count
            document = loadedDocument
            text = loadedText
            blocks = builtBlocks
            totalUTF16Length = total
            // Block offsets count in this, one newline between blocks.
            whole = builtBlocks.map(\.text).joined(separator: "\n")
            let id = item.id, model = model
            let marking = MarkingSession { await model.changeMarks(of: id, $0) }
            marking.marks = await model.marks(of: id)
            spans = TextSpan.placed(marking.marks, in: whole)
            session = marking
            if let resolved = await model.fileOpening(for: item, document: loadedDocument, listenText: loadedText),
               let initial = FileBlock.block(at: resolved.offset, in: builtBlocks) {
                currentAnchorBlockID = initial.id
                restoreBlockID = initial.id
            }
            // Listen is likely next, and a long book takes seconds to split. The page shows first.
            Task { await model.prepareListening(to: item.id) }
        } catch let error as ReaderError {
            problem = error.message
        } catch {
            problem = "It may have been damaged, or it may belong to another key."
        }
    }

    private var actions: PassageActions {
        return PassageActions(
            highlight: { range in
                if let made = ReaderMark.held(.highlight, over: range, in: whole) { Task { await session?.add(made) } }
            },
            note: { range in
                if let base = ReaderMark.held(.comment, over: range, in: whole) { session?.draft = .note(on: base) }
            },
            addToTasks: model.taskMaker == nil ? nil : { model.addToTasks(item, quote: $0) },
            ask: ask)
    }

    private func reanchor(with reader: ScrollViewProxy) {
        guard let anchor = currentAnchorBlockID else { return }
        pendingRestoreBlockID = anchor
        reader.scrollTo(anchor, anchor: .top)
    }

    private func handleVisibleBlocks(_ frames: [FileBlockID: CGRect], document: ReadableDocument) {
        guard let topID = FileBlock.topVisibleID(in: frames, topInset: Space.s4) else { return }
        if let pending = pendingRestoreBlockID {
            guard topID == pending else { return }
            pendingRestoreBlockID = nil
        }
        guard topID != currentAnchorBlockID,
              let block = blocks.first(where: { $0.id == topID })
        else { return }
        currentAnchorBlockID = topID
        persist(block: block, document: document)
    }

    private func persist(block: FileBlock, document: ReadableDocument) {
        let fraction = totalUTF16Length > 0 ? Double(block.utf16Offset) / Double(totalUTF16Length) : 0
        if BookPage.opens(item.mime), document.sections.indices.contains(block.id.section) {
            let path = document.sections[block.id.section].source ?? BookSource.page
            let range = ReaderModel.sectionUTF16Range(of: path, in: document) ?? 0..<totalUTF16Length
            let progress = Double(block.utf16Offset - range.lowerBound) / Double(max(1, range.count))
            model.rememberBookPlace(itemID: item.id, chapter: path, progress: progress, listenOffset: block.utf16Offset,
                                    spineIndex: block.id.section, bookText: document.plainText)
            return
        }
        model.rememberFilePlace(
            itemID: item.id,
            document: document,
            listenText: text,
            offset: block.utf16Offset,
            fraction: fraction
        )
    }

    private func headings(of document: ReadableDocument) -> Set<String> {
        Set(document.sections.flatMap(\.blocks).filter(\.isHeading).map(\.text))
    }
}

private struct FileBlockID: Hashable, Sendable {
    let section: Int
    let block: Int
}

private struct FileBlock: Identifiable, Sendable {
    let id: FileBlockID
    let text: String
    let isHeading: Bool
    let utf16Offset: Int
    let isSectionBreak: Bool

    static func build(from document: ReadableDocument) -> [FileBlock] {
        var result: [FileBlock] = []
        var offset = 0
        var hasPreviousBlock = false
        for (sectionIndex, section) in document.sections.enumerated() {
            for (blockIndex, block) in section.blocks.enumerated() {
                result.append(FileBlock(
                    id: FileBlockID(section: sectionIndex, block: blockIndex),
                    text: block.text,
                    isHeading: block.isHeading,
                    utf16Offset: offset,
                    isSectionBreak: blockIndex == 0 && hasPreviousBlock
                ))
                offset += block.text.utf16.count + 1
                hasPreviousBlock = true
            }
        }
        return result
    }

    static func block(at utf16Offset: Int, in blocks: [FileBlock]) -> FileBlock? {
        blocks.last { $0.utf16Offset <= utf16Offset } ?? blocks.first
    }

    static func topVisibleID(in frames: [FileBlockID: CGRect], topInset: CGFloat) -> FileBlockID? {
        let visible = frames.filter { $0.value.maxY > topInset }
        let atTop = visible.filter { $0.value.minY <= topInset }.max { $0.value.minY < $1.value.minY }
        return atTop?.key ?? visible.min { $0.value.minY < $1.value.minY }?.key
    }
}

private struct VisibleFileBlockFramesKey: PreferenceKey {
    static let defaultValue: [FileBlockID: CGRect] = [:]

    static func reduce(value: inout [FileBlockID: CGRect], nextValue: () -> [FileBlockID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

private struct BlockText: View {
    let block: FileBlock
    var spans: [TextSpan] = []
    let actions: PassageActions
    @AppStorage(ReadingTypography.fontKey) private var fontScale = ReadingTypography.defaults.fontScale
    @AppStorage(ReadingTypography.lineKey) private var lineHeight = ReadingTypography.defaults.lineHeight

    var body: some View {
        // Serif reading text, as on the canvas, sized and spaced by the reader's own text settings.
        let size = Typeface.readingSize * fontScale
        #if os(iOS)
        MarkedText(
            text: block.text, isHeading: block.isHeading, scale: fontScale,
            lineSpacing: max(0, size * (lineHeight - 1.2)), spans: spans, actions: actions)
        #else
        Text(block.text)
            .font(block.isHeading ? Typeface.title : Typeface.reading(scale: fontScale))
            .foregroundStyle(Theme.current.textPrimary.color)
            .lineSpacing(max(0, size * (lineHeight - 1.2)))
            .textSelection(.enabled)
            .accessibilityAddTraits(block.isHeading ? .isHeader : [])
        #endif
    }
}

/// A PDF's real pages, in PDFKit when the file fits in memory. A bigger one (issue 124) is drawn a page
/// at a time by `LargePDFPages`, so only the pages near the screen are unsealed. Nothing is ever written
/// anywhere.
private struct PDFReader: View {
    let item: ReaderItem
    let model: ReaderModel
    let readAlong: Bool
    var onListen: (() -> Void)? = nil
    var ask: ((String) -> Void)?
    let header: (AnyView?, Bool) -> AnyView

    @Environment(\.dismiss) private var dismiss
    @State private var locked: LockedPDF?
    @State private var session: MarkingSession?
    @State private var showingMarks = false
    @State private var opened: ReaderMarks.Version?
    @State private var document: PDFDocument?
    @State private var visiblePage = 0
    @State private var large: LargePDF?
    @State private var file: ReaderFile?
    @State private var problem: String?
    @State private var along: PDFAlong?
    @State private var openingMap: PDFPageMap?
    @State private var isFollowing = true
    /// The page to open at, where the person stopped.
    @State private var startPage: Int?
    @State private var pdfOffer: ReadingPlace?
    @State private var offeredPage: Int?
    @State private var acceptedPage: Int?

    /// What Listen reads, and where it falls on the pages.
    private struct PDFAlong: Sendable {
        let script: ListenScript
        let map: PDFPageMap
    }

    private var highlight: ReadAlongHighlight? {
        guard readAlong, let along, let current = model.listen.current, current.id == item.id,
              current.script.fingerprint == along.script.fingerprint
        else { return nil }
        return along.script.highlight(sentence: model.listen.sentence, spoken: model.listen.spoken)
    }

    private var follow: PDFFollow? {
        guard readAlong, let along, !along.script.sentences.isEmpty else { return nil }
        return PDFFollow(
            map: along.map, highlight: highlight, isFollowing: isFollowing,
            onTap: { offset in
                isFollowing = true
                Task { await model.listen(to: item.id, from: offset, on: along.script) }
            },
            onScroll: { isFollowing = false }
        )
    }

    var body: some View {
        let theme = Theme.current
        Group {
            if document != nil || large != nil {
                VStack(spacing: 0) {
                    pages
                        .id(acceptedPage)
                        .padding(.horizontal, Space.s4)
                        .modifier(NoTopEdgeEffect())
                        .clipped()
                    VStack(spacing: Space.s2) {
                        if let offeredPage {
                            PlaceOffer(page: offeredPage + 1) {
                                isFollowing = false
                                startPage = offeredPage
                                visiblePage = offeredPage
                                acceptedPage = offeredPage
                                if let pdfOffer { Task { try? await model.places?.accept(pdfOffer, for: item.id) } }
                                self.offeredPage = nil
                            }
                            .padding(.horizontal, Space.s4)
                        }
                        if let session, session.isMarking {
                            @Bindable var marking = session
                            MarkBar(
                                tool: $marking.tool, color: $marking.color, width: $marking.width,
                                canUndo: session.canUndo, onUndo: { Task { await session.undo() } },
                                underlines: large == nil ? nil : $marking.underlines)
                        }
                        if readAlong, along?.script.sentences.isEmpty == true {
                            Text("This PDF has no text to follow.")
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textSecondary.color)
                                .padding(.horizontal, Space.s4)
                                .padding(.vertical, Space.s3)
                                .neumorphic(.raised, in: Capsule())
                        } else if highlight != nil, !isFollowing {
                            BackToReading { isFollowing = true }
                        }
                        if let onListen, session?.isMarking != true {
                            BookActions(count: session?.marks.listed.count ?? 0, listen: onListen) {
                                opened = nil
                                showingMarks = true
                            }
                        }
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s2)
                }
                .preference(key: ReaderSectionTitle.self, value: ReaderSectionTitle.pdf(
                    page: visiblePage, count: document?.pageCount ?? large?.pageCount ?? 0))
            } else if let problem {
                ReaderMessage(systemImage: "doc.questionmark", title: "This can't be shown", detail: problem)
            } else if let locked {
                PDFLockView { await unlock(locked, with: $0) }
            } else {
                ProgressView("Opening PDF")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
        .navigationTitle(item.displayTitle)
        .pageHeader(onBack: { dismiss() }) { header(markButtons, session?.isMarking == true || locked != nil) }
        .sheet(isPresented: $showingMarks, onDismiss: {
            if let opened, opened.mark.kind == .comment { session?.draft = .reply(to: opened) }
        }) {
            pdfMarksSheet
        }
        .sheet(item: Binding(get: { session?.draft }, set: { session?.draft = $0 })) { draft in
            if let session {
                NoteSheet(
                    draft: draft, replies: draft.thread.map { session.marks.replies(to: $0.mark.id) } ?? [],
                    onSave: { mark in Task { await session.add(mark) } },
                    onDelete: { version in Task { await session.erase([version.revision]) } })
            }
        }
        .task { await open() }
        // The file may still be loading when this first runs, so it runs again once the data is here.
        .task(id: readAlong && file != nil) {
            guard readAlong, along == nil, let file, let script = await model.readAlongScript(of: item.id) else { return }
            // It takes a while in a long file, so it doesn't hold up the pages. It reads its own copy.
            let map: PDFPageMap
            if let openingMap {
                map = openingMap
            } else {
                map = await Task.detached { ReadableText.pageMap(file) }.value
            }
            guard !Task.isCancelled else { return }
            along = PDFAlong(script: script, map: map)
            openingMap = nil
        }
    }

    private var markButtons: AnyView? {
        guard let session, document != nil || large != nil else { return nil }
        return AnyView(HStack(spacing: 0) {
            if session.isMarking {
                HeaderButton("Done", systemImage: "checkmark") { session.isMarking = false }
            } else {
                HeaderButton("Mark up", systemImage: "pencil.tip") { session.isMarking = true }
            }
        })
    }

    private var pdfMarksSheet: MarksSheet {
        var sheet = MarksSheet(
            marks: session?.marks ?? [], onOpen: { opened = $0 },
            copy: { await model.markedCopy(of: item) },
            tooLarge: MarkedCopy.tooLarge(item) || model.oversizedCopies.contains(item.id))
        #if DEBUG
        if let sample = model.debugPDF, sample.item.id == item.id, !sample.sharedAuthors.isEmpty {
            sheet.who = sample.byline
            sheet.author = sample.author
            sheet.filters = [.everyone, .mine, .person("Dana")]
            sheet.mayRemove = { sample.author($0) == .mine }
            sheet.onRemove = { version in Task { await session?.erase([version.revision]) } }
        }
        #endif
        return sheet
    }

    private func marking() async -> MarkingSession {
        let id = item.id, model = model
        let session = MarkingSession { await model.changeMarks(of: id, $0) }
        session.marks = await model.marks(of: id)
        return session
    }

    @ViewBuilder private var pages: some View {
        let onPage = { (page: Int) in
            visiblePage = page
            if let offeredPage, page >= offeredPage { self.offeredPage = nil }
            let listen = along?.map.pages.first { $0.index == page }?.start
            model.remember(.pdf(page: page), listen: listen, for: item.id)
        }
        let marks = session?.marks ?? []
        if let document {
            PDFPages(
                document: document, follow: follow, startPage: startPage, onPage: onPage,
                marks: marks, onMark: { mark in Task { await session?.add(mark) } },
                onErase: { revision in Task { await session?.erase([revision]) } },
                onNote: { mark in
                    session?.draft = NoteDraft(quote: mark.passage, color: mark.color) { words in
                        var made = mark
                        made.body = words
                        return made
                    }
                },
                onAsk: ask,
                onAddToTasks: model.taskMaker == nil ? nil : { model.addToTasks(item, quote: $0) },
                session: session, goTo: opened, sampleMenu: sampleMenu
            )
        } else if let large {
            LargePDFPages(
                pdf: large, marks: marks, follow: follow, startPage: startPage, onPage: onPage, session: session,
                goTo: opened)
        }
    }

    /// The words the `m-sel` route opens the menu on.
    private var sampleMenu: String? {
        #if DEBUG
        if model.debugPDFRoute == "m-sel", model.debugPDF?.item.id == item.id { return DebugPDF.stove }
        #endif
        return nil
    }

    private static let timing = OSSignposter(subsystem: "app.totality", category: "Reader PDF")

    private func open() async {
        let id = Self.timing.makeSignpostID()
        let trace = Self.timing.beginInterval("Open PDF", id: id)
        defer { Self.timing.endInterval("Open PDF", trace) }
        do {
            async let opening = model.opening(of: item)
            let file = try await model.file(of: item.id)
            Self.timing.emitEvent("PDF File Available", id: id)
            guard let opened = PDFSource.open(file) else {
                problem = ReaderError.notReadable.message
                return
            }
            Self.timing.emitEvent("PDF Document Opened", id: id)
            if opened.isLocked, !(await model.unlock(opened, item: item.id)) {
                locked = LockedPDF(source: opened, file: file)
                return
            }
            session = await marking()
            await show(opened, file: file, opening: await opening)
            #if DEBUG
            showDebugState()
            #endif
        } catch let error as ReaderError {
            problem = error.message
        } catch {
            problem = "It may have been damaged, or it may belong to another key."
        }
    }

    #if DEBUG
    /// The state a marking route asks for, once the sample is open.
    private func showDebugState() {
        guard let sample = model.debugPDF, sample.item.id == item.id, let session else { return }
        switch model.debugPDFRoute {
        case "draw": session.isMarking = true
        case "marks": showingMarks = true
        case "note":
            if let note = session.marks.listed.first(where: { $0.mark.kind == .comment }) {
                var draft = NoteDraft.note(on: note.mark)
                draft.typed = DebugPDF.words
                session.draft = draft
            }
        default: break
        }
    }
    #endif

    private func unlock(_ waiting: LockedPDF, with password: String) async -> Bool {
        guard await model.unlock(waiting.source, item: item.id, typed: password) else { return false }
        session = await marking()
        await show(waiting.source, file: waiting.file, opening: await model.opening(of: item))
        locked = nil
        return true
    }

    private func show(_ opened: PDFSource, file: ReaderFile, opening: ReadingPlaces.Opening?) async {
        let position = await openingPosition(opening, file: file, pages: opened.pageCount)
        guard !Task.isCancelled else { return }
        pdfOffer = await model.places?.offered(item.id)
        if pdfOffer != nil { isFollowing = false }
        if case let .pdf(page)? = pdfOffer?.spot,
           page > (position.page ?? 0), page < opened.pageCount { offeredPage = page }
        visiblePage = position.page ?? 0
        startPage = position.page
        openingMap = position.map
        switch opened {
        case .whole(let whole): document = whole
        case .large(let pdf): large = pdf
        }
        self.file = file
        // Listen is likely next, and a long book takes seconds to split. The pages show first.
        Task { await model.prepareListening(to: item.id) }
    }
}

extension PDFReader {
    /// The page where the person stopped, or the one Listen is on when Read along is on and it got further.
    private func openingPosition(
        _ opening: ReadingPlaces.Opening?, file: ReaderFile, pages: Int
    ) async -> (page: Int?, map: PDFPageMap?) {
        switch opening {
        case .spot(.pdf(let saved)):
            return (saved > 0 && saved < pages ? saved : nil, nil)
        case .listen(let offset):
            let map = await Task.detached { ReadableText.pageMap(file) }.value
            let page = map.pages.last { $0.start <= offset }?.index
            return (page.flatMap { $0 > 0 && $0 < pages ? $0 : nil }, map)
        default:
            return (nil, nil)
        }
    }
}

/// Read along on a PDF's own pages.
struct PDFFollow {
    let map: PDFPageMap
    let highlight: ReadAlongHighlight?
    let isFollowing: Bool
    let onTap: (Int) -> Void
    let onScroll: () -> Void
}

/// PDF pages keep their own colours, including in dark mode.
var pdfHighlightTheme: Theme {
    let theme = Theme.current
    return theme == .dark ? .light : theme
}

/// A PDF's links are the file's own, so they pass the same check as a doc's before anything opens.
@MainActor
private final class PDFLinks: NSObject, @preconcurrency PDFViewDelegate {
    var open: OpenURLAction?
    weak var session: MarkingSession?
    private var follow: PDFFollow?
    private var shown: ReadAlongHighlight?
    private var shownTheme: Theme?
    private var sentence: [PDFSelection] = []
    private let scrollWatch = ScrollWatch()
    var onPage: ((Int) -> Void)?
    // Only set on the main actor; read once more as the coordinator goes.
    nonisolated(unsafe) private var watched: NSObjectProtocol?
    private var started = false
    private var isRestoringPage = false

    /// Opens at `start` once, then says whenever the page changes.
    func place(_ view: PDFView, start: Int?) {
        if !started {
            started = true
            if let start, let page = view.document?.page(at: start) {
                isRestoringPage = true
                let restore = { [weak self, weak view] in
                    defer { self?.isRestoringPage = false }
                    guard let view, let document = view.document, page.document === document else { return }
                    view.go(to: page)
                }
                #if canImport(UIKit)
                if let readerView = view as? ReaderPDFView {
                    readerView.restoreAfterLayout = restore
                    readerView.setNeedsLayout()
                } else {
                    DispatchQueue.main.async(execute: restore)
                }
                #else
                DispatchQueue.main.async(execute: restore)
                #endif
            }
        }
        guard watched == nil else { return }
        watched = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isRestoringPage, let view, let page = view.currentPage,
                      let document = view.document else { return }
                let index = document.index(for: page)
                guard (0..<document.pageCount).contains(index) else { return }
                self.onPage?(index)
            }
        }
    }

    deinit {
        if let watched { NotificationCenter.default.removeObserver(watched) }
    }

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        if DocText.isOpenable(url) { open?(url) }
    }

    func update(_ view: PDFView, follow: PDFFollow?) {
        let wasFollowing = self.follow?.isFollowing ?? false
        self.follow = follow
        scrollWatch.onScroll = { [weak self] in self?.follow?.onScroll() }
        scrollWatch.watch(view)
        let palette = pdfHighlightTheme
        let changedTheme = shownTheme != palette
        guard follow?.highlight != shown || follow?.isFollowing != wasFollowing || changedTheme else { return }
        shownTheme = palette
        let moved = follow?.highlight?.sentence != shown?.sentence
        shown = follow?.highlight
        guard let follow, let highlight = follow.highlight else {
            sentence = []
            view.highlightedSelections = nil
            return
        }
        if moved || changedTheme { sentence = selections(follow.map, highlight.range, in: view, color: palette.highlight) }
        let word = highlight.word.map { selections(follow.map, $0, in: view, color: palette.highlightStrong) } ?? []
        view.highlightedSelections = sentence + word
        if follow.isFollowing,
           let target = followTarget(word: word.first, in: view),
           (moved || !wasFollowing || !word.isEmpty),
           !isOnScreen(target, in: view) {
            view.go(to: target)
        }
    }

    private func selections(_ map: PDFPageMap, _ range: Range<Int>, in view: PDFView, color: ColorToken) -> [PDFSelection] {
        map.pieces(of: range).compactMap { piece in
            let selection = view.document?.page(at: piece.page)?.selection(for: piece.range)
            selection?.color = color.platformColor
            return selection
        }
    }

    private func followTarget(word: PDFSelection?, in view: PDFView) -> PDFSelection? {
        guard let word else { return sentence.first }
        // Prefer the sentence on the spoken word’s page when it can fit at the current zoom.
        guard let page = word.pages.first,
              let passage = sentence.first(where: { $0.pages.first === page }) else { return word }
        let viewport = view.bounds.insetBy(dx: 0, dy: Space.s2)
        let bounds = view.convert(passage.bounds(for: page), from: page)
        return bounds.width <= viewport.width && bounds.height <= viewport.height ? passage : word
    }

    private func isOnScreen(_ selection: PDFSelection, in view: PDFView) -> Bool {
        guard let page = selection.pages.first else { return true }
        let bounds = view.convert(selection.bounds(for: page), from: page)
        return view.bounds.insetBy(dx: 0, dy: Space.s2).contains(bounds)
    }

    /// A tap on a sentence. A tap on a link is the link's, and a tap on blank page does nothing.
    fileprivate func tapped(at point: CGPoint, in view: PDFView) {
        guard let page = view.page(for: point, nearest: false) else { return }
        let onPage = view.convert(point, to: page)
        guard page.annotation(at: onPage)?.url == nil else { return }
        if let index = view.document?.index(for: page), session?.tapped(onPage, page: index) == true { return }
        guard let follow else { return }
        let character = page.characterIndex(at: onPage)
        guard character != NSNotFound, let document = view.document,
              let offset = follow.map.offset(page: document.index(for: page), character: character)
        else { return }
        follow.onTap(offset)
    }
}

#if canImport(UIKit)
/// A PDF view whose selection menu also offers Add to Tasks (step 4).
final class ReaderPDFView: PDFView {
    var onAddToTasks: ((String) -> Void)?
    var onMark: ((ReaderMark) -> Void)?
    var onErase: ((UUID) -> Void)?
    var restoreAfterLayout: (() -> Void)?
    var shownMarks: [ReaderMarks.Version] = []
    var onNote: ((ReaderMark) -> Void)?
    var onAsk: ((String) -> Void)?
    weak var session: MarkingSession?
    var goneTo: UUID?
    #if DEBUG
    /// Kept while the `m-sel` route's menu is up.
    private var sample: NSObject?
    #endif
    private var drag: (page: PDFPage, points: [CGPoint])?
    private let line = CAShapeLayer()
    private lazy var pen: UIPanGestureRecognizer = {
        let pen = UIPanGestureRecognizer(target: self, action: #selector(penMoved))
        pen.maximumNumberOfTouches = 1
        addGestureRecognizer(pen)
        line.fillColor = nil
        line.lineCap = .round
        line.lineJoin = .round
        layer.addSublayer(line)
        return pen
    }()

    /// While drawing or erasing, one finger marks and two scroll.
    func setDrawing(_ drawing: Bool) {
        pen.isEnabled = drawing
        func scrolls(in view: UIView) {
            for sub in view.subviews {
                (sub as? UIScrollView)?.panGestureRecognizer.minimumNumberOfTouches = drawing ? 2 : 1
                scrolls(in: sub)
            }
        }
        scrolls(in: self)
    }

    @objc private func penMoved(_ pen: UIPanGestureRecognizer) {
        let place = pen.location(in: self)
        switch pen.state {
        case .began:
            guard let page = page(for: place, nearest: true), let session else { return }
            drag = (page, [convert(place, to: page)])
            let path = UIBezierPath()
            path.move(to: place)
            line.path = path.cgPath
            line.lineWidth = session.width * scaleFactor
            line.strokeColor = session.tool == .draw ? PDFMarks.ink(session.color).platformColor.cgColor : nil
        case .changed:
            guard let page = drag?.page, let current = line.path?.mutableCopy() else { return }
            drag?.points.append(convert(place, to: page))
            current.addLine(to: place)
            line.path = current
        case .ended:
            line.path = nil
            guard let drag, let index = document?.index(for: drag.page), let session else { return }
            self.drag = nil
            Task { await session.dragged(drag.points, page: index) }
        default:
            line.path = nil
            drag = nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 0, bounds.height > 0, let restoreAfterLayout else { return }
        self.restoreAfterLayout = nil
        // PDFKit can otherwise replace a page jump issued while the view is still being laid out.
        DispatchQueue.main.async(execute: restoreAfterLayout)
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, let selection = currentSelection, let words = selection.string, !words.isEmpty else { return }
        let (marking, more) = choices(for: selection, words: words)
        if !marking.isEmpty { builder.insertChild(UIMenu(options: .displayInline, children: marking), atStartOfMenu: .root) }
        if !more.isEmpty { builder.insertChild(UIMenu(options: .displayInline, children: more), atEndOfMenu: .root) }
    }

    /// What the menu on selected words offers: the marks, then what else can be done with them.
    private func choices(for selection: PDFSelection, words: String) -> (marking: [UIMenuElement], more: [UIMenuElement]) {
        var marking: [UIMenuElement] = []
        if let onMark, let document {
            let colors = ReaderMark.Color.allCases.map { color in
                UIAction(title: color.rawValue.capitalized) { _ in
                    if let mark = PDFMarks.mark(.highlight, color, of: selection, in: document) { onMark(mark) }
                }
            }
            let underline = UIAction(title: "Underline", image: UIImage(systemName: "underline")) { _ in
                if let mark = PDFMarks.mark(.underline, .blue, of: selection, in: document) { onMark(mark) }
            }
            let highlight = UIMenu(title: "Highlight", image: UIImage(systemName: "highlighter"), children: colors)
            var children: [UIMenuElement] = [highlight, underline]
            if let onNote {
                children.append(UIAction(title: "Note", image: UIImage(systemName: "note.text")) { _ in
                    if var mark = PDFMarks.mark(.highlight, .yellow, of: selection, in: document) {
                        mark.kind = .comment
                        onNote(mark)
                    }
                })
            }
            let here = onErase == nil ? [] : PDFMarks.under(selection, marks: shownMarks, in: document)
            if let onErase, !here.isEmpty {
                children.append(UIAction(title: "Remove mark", image: UIImage(systemName: "eraser"), attributes: .destructive) { _ in
                    here.forEach(onErase)
                })
            }
            marking = children
        }
        var more: [UIMenuElement] = []
        if let onAddToTasks {
            more.append(UIAction(title: "Add to Tasks", image: UIImage(systemName: "checkmark.circle")) { _ in onAddToTasks(words) })
        }
        if let onAsk {
            more.append(UIAction(title: "Ask Totality", image: UIImage(systemName: "sparkles")) { _ in onAsk(words) })
        }
        return (marking, more)
    }

    #if DEBUG
    /// The `m-sel` route: selects the sample's words and opens their menu, as a long press would.
    func showSampleMenu(on phrase: String) {
        guard currentSelection == nil, let page = document?.page(at: 0), let text = page.string else { return }
        guard let range = DebugPDF.range(of: phrase, in: text), let selection = page.selection(for: range) else { return }
        setCurrentSelection(selection, animate: false)
        let words = selection.string ?? ""
        let (marking, more) = choices(for: selection, words: words)
        let copy = UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { _ in Clipboard.copy(words) }
        let shown = SampleEditMenu(UIMenu(children: marking + more + [copy]))
        sample = shown
        let menu = UIEditMenuInteraction(delegate: shown)
        addInteraction(menu)
        let rect = convert(selection.bounds(for: page), from: page)
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: rect.midX, y: rect.maxY)))
    }
    #endif
}

#if DEBUG
/// Its own delegate, so PDFKit's menus are left as they are.
private final class SampleEditMenu: NSObject, UIEditMenuInteractionDelegate {
    private let menu: UIMenu

    init(_ menu: UIMenu) { self.menu = menu }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]
    ) -> UIMenu? { menu }
}
#endif

private struct PDFPages: UIViewRepresentable {
    let document: PDFDocument
    let follow: PDFFollow?
    let startPage: Int?
    let onPage: (Int) -> Void
    var marks: [ReaderMarks.Version] = []
    var onMark: ((ReaderMark) -> Void)?
    var onErase: ((UUID) -> Void)?
    var onNote: ((ReaderMark) -> Void)?
    var onAsk: ((String) -> Void)?
    var onAddToTasks: ((String) -> Void)?
    var session: MarkingSession?
    var goTo: ReaderMarks.Version?
    var sampleMenu: String?

    func makeCoordinator() -> PDFLinks { PDFLinks() }

    func makeUIView(context: Context) -> PDFView {
        let view = ReaderPDFView()
        view.delegate = context.coordinator
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        // The page sits on the backdrop with no bar band above it, as on the canvas (2026-12-03).
        view.backgroundColor = .clear
        view.document = document
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(PDFLinks.tap))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        return view
    }

    /// PDFKit builds its scroll views late and deep, so they're found each update.
    private static func clearScrolls(in view: UIView) {
        for sub in view.subviews {
            if let scroll = sub as? UIScrollView {
                scroll.backgroundColor = .clear
                if #available(iOS 26, *) {
                    scroll.topEdgeEffect.isHidden = true
                    scroll.bottomEdgeEffect.isHidden = true
                }
            }
            clearScrolls(in: sub)
        }
    }

    func updateUIView(_ view: PDFView, context: Context) {
        (view as? ReaderPDFView)?.onAddToTasks = onAddToTasks
        (view as? ReaderPDFView)?.onMark = onMark
        (view as? ReaderPDFView)?.onErase = onErase
        (view as? ReaderPDFView)?.shownMarks = marks
        if let reader = view as? ReaderPDFView {
            reader.onNote = onNote
            reader.onAsk = onAsk
            reader.session = session
            if goTo == nil { reader.goneTo = nil }
            reader.setDrawing(session?.isMarking == true && (session?.tool == .draw || session?.tool == .erase))
            if let goTo, reader.goneTo != goTo.revision, let index = goTo.mark.spots.first?.page,
               let page = document.page(at: index) {
                reader.goneTo = goTo.revision
                reader.go(to: page)
            }
        }
        context.coordinator.session = session
        PDFMarks.show(marks, on: document)
        #if DEBUG
        if let sampleMenu, view.currentSelection == nil, let reader = view as? ReaderPDFView {
            // After the view is on screen and has its page.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { reader.showSampleMenu(on: sampleMenu) }
        }
        #endif
        Self.clearScrolls(in: view)
        // PDFKit adds its scroll view once the document lays out, after this first runs.
        DispatchQueue.main.async { Self.clearScrolls(in: view) }
        context.coordinator.open = context.environment.openURL
        if view.document !== document { view.document = document }
        context.coordinator.onPage = onPage
        context.coordinator.place(view, start: startPage)
        context.coordinator.update(view, follow: follow)
    }
}

extension PDFLinks: UIGestureRecognizerDelegate {
    @objc fileprivate func tap(_ recognizer: UITapGestureRecognizer) {
        guard let view = recognizer.view as? PDFView else { return }
        tapped(at: recognizer.location(in: view), in: view)
    }

    /// The PDF view has its own taps, and they should all still work.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
#else
private struct PDFPages: NSViewRepresentable {
    let document: PDFDocument
    let follow: PDFFollow?
    let startPage: Int?
    let onPage: (Int) -> Void
    var marks: [ReaderMarks.Version] = []
    var onMark: ((ReaderMark) -> Void)?
    var onErase: ((UUID) -> Void)?
    var onNote: ((ReaderMark) -> Void)?
    var onAsk: ((String) -> Void)?
    var onAddToTasks: ((String) -> Void)?
    var session: MarkingSession?
    var goTo: ReaderMarks.Version?
    var sampleMenu: String?

    func makeCoordinator() -> PDFLinks { PDFLinks() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.delegate = context.coordinator
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = Theme.current.bg.platformColor
        view.document = document
        let click = NSClickGestureRecognizer(target: context.coordinator, action: #selector(PDFLinks.click))
        click.delaysPrimaryMouseButtonEvents = false
        view.addGestureRecognizer(click)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        context.coordinator.session = session
        PDFMarks.show(marks, on: document)
        context.coordinator.open = context.environment.openURL
        if view.document !== document { view.document = document }
        context.coordinator.onPage = onPage
        context.coordinator.place(view, start: startPage)
        context.coordinator.update(view, follow: follow)
    }

    static func dismantleNSView(_ view: PDFView, coordinator: PDFLinks) {
        coordinator.stop()
    }
}

extension PDFLinks {
    @objc fileprivate func click(_ recognizer: NSClickGestureRecognizer) {
        guard let view = recognizer.view as? PDFView else { return }
        tapped(at: recognizer.location(in: view), in: view)
    }

    fileprivate func stop() {
        scrollWatch.stop()
    }
}
#endif

/// No dimmed band where the pages pass under the header (iOS 26).
private struct NoTopEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
