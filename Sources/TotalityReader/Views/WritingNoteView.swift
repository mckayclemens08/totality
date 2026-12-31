import SwiftUI
import TotalityCore
import TotalityUI
#if canImport(UIKit)
import UIKit
#endif

/// A doc open for writing: its title, the writing page, and the format bar. Opens and saves through the
/// same path the Reader always has, and converts an older doc to Markdown the first time it opens.
struct NoteEditor<ReaderActions: View, TitleActions: View>: View {
    let item: ReaderItem
    let model: ReaderModel
    let readAlong: Bool
    var onListen: (() -> Void)? = nil
    /// The header every reading page has, for Read along.
    let readingHeader: () -> AnyView
    @ViewBuilder let readerActions: () -> ReaderActions
    /// The doc's own actions under its title, after Rename and Tags.
    @ViewBuilder let titleActions: () -> TitleActions
    /// Everything about other people. Nil where the doc isn't the person's to share.
    var onShare: (() -> Void)? = nil

    private struct Draft: Equatable {
        var title: String
        var revision: Int
    }

    private static var savePause: Duration { .milliseconds(600) }
    /// A longer stop in writing keeps a version, as closing the doc does.
    private static var versionPause: Duration { .seconds(30) }

    @State private var editor = WritingEditorController()
    @State private var title = ""
    /// Nil until the doc has loaded, so an empty editor can never overwrite the stored doc.
    @State private var saved: Draft?
    /// The version the editor loaded, so a save can tell if the doc moved on underneath it.
    @State private var version: Date?
    /// Last saved Markdown text on this device, used as the common ancestor for 3-way merge.
    @State private var savedText: String?
    @State private var isSaving = false
    @State private var failed = false
    /// The last save didn't land. The words stay on the page.
    @State private var saveFailed = false
    @State private var couldNotSaveFirst = false
    @State private var foldedHeadings: Set<Int> = []
    /// What a button in Writing settings does once the sheet is gone.
    @State private var afterSettings: (() -> Void)?
    @AppStorage("reader.writing.showsCounts") private var showsCounts = false
    /// The read-only copy an older doc was converted from, until the person says the new one is right.
    @State private var keptOriginal: UUID?
    @State private var linkAddress = ""
    @State private var chapter: String?
    @State private var docTarget: Int?
    @State private var showsFind = false
    @State private var showsOutline = false
    @State private var showsSettings = false
    @State private var goals = WritingGoals(dailyTarget: 0, day: "", written: 0)
    @State private var references: [References.Summary] = []
    @State private var showsCite = false
    @State private var showsCrossRef = false
    @State private var showsDocLink = false
    @State private var showsBacklinks = false
    /// Nil until counted, and the card stays off the page until there's something in it.
    @State private var linkedFrom: String?
    /// The tag that was tapped on the page, which its list opens on.
    @State private var startTag: String?
    @FocusState private var renaming: Bool
    @State private var showsTags = false
    @State private var showsCommands = false
    @State private var showsPhotoChooser = false
    @State private var opensPhotosAfterInsert = false
    @State private var photos: [NotePhoto] = []
    @State private var isInsertingPhotos = false
    @State private var photoNotice: String?
    @State private var showsVersions = false
    @State private var showsExport = false
    @State private var showsArticle = false
    @State private var articleDraft: ArticleDraft?
    /// The title a followed link named when no doc has it, while the person decides whether to make it.
    @State private var missingLink: String?
    @AppStorage("reader.writing.focus") private var focus = false
    @AppStorage("reader.writing.typewriter") private var typewriter = false
    @AppStorage("reader.writing.smartPunctuation") private var smartPunctuation = true
    @AppStorage("reader.writing.serif") private var serif = false
    @AppStorage("reader.writing.sourceMode") private var sourceMode = false
    @Environment(\.openURL) private var openURL
    @Environment(\.openMention) private var openMention
    @Environment(\.dismiss) private var dismiss

    private var settings: Binding<WritingSettings> {
        Binding(
            get: { WritingSettings(focus: focus, typewriter: typewriter, smartPunctuation: smartPunctuation, serif: serif, sourceMode: sourceMode) },
            set: {
                focus = $0.focus
                typewriter = $0.typewriter
                smartPunctuation = $0.smartPunctuation
                serif = $0.serif
                sourceMode = $0.sourceMode
                editor.apply($0)
            }
        )
    }

    private var draft: Draft {
        Draft(title: title, revision: editor.revision)
    }

    private var editingLink: Binding<Bool> {
        Binding(get: { editor.linkRequest != nil }, set: { if !$0 { editor.linkRequest = nil } })
    }

    private var saveStatus: String {
        if failed { return "Couldn't open doc" }
        if case .failed = editor.phase { return "Editor unavailable" }
        if saved == nil || editor.phase == .starting { return "Opening doc…" }
        if draft == saved { return "Saved" }
        return isSaving ? "Saving…" : "Unsaved changes"
    }

    var body: some View {
        lifecycle(sheets(chrome(content)))
    }

    /// The doc, or why it can't be shown.
    private var content: some View {
        let theme = Theme.current
        return Group {
            if failed {
                ReaderMessage(
                    systemImage: "lock.slash",
                    title: "This doc didn't open",
                    detail: "It may have been damaged, or it may belong to another key."
                )
            } else if case .failed(let reason) = editor.phase {
                VStack(spacing: Space.s4) {
                    ReaderMessage(systemImage: "exclamationmark.triangle", title: "The writing page didn't start", detail: reason)
                    Button("Try again") { Task { await editor.retry() } }
                        .buttonStyle(TextPress())
                        .font(Typeface.callout)
                        .foregroundStyle(theme.accent.color)
                        .padding(.bottom, Space.s6)
                }
            } else if saved != nil, readAlong {
                let words = editor.text
                ReadAlongView(
                    item: item, model: model, text: MarkdownText.plainText(words),
                    headings: Set(MarkdownText.headings(words).map(\.text)),
                    chapter: $chapter,
                    onListen: onListen
                )
                .navigationTitle(item.displayTitle)
            } else {
                writing
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Backdrop())
    }

    /// The link alert, the toolbar and the outline.
    private func chrome(_ view: some View) -> some View {
        view
        .alert(DocMentionLink.mention(at: editor.format.link).map(DocMentionLink.heading) ?? "Link", isPresented: editingLink) {
            if let mention = DocMentionLink.mention(at: editor.format.link) {
                // A mention can only be opened here. Its address isn't edited, and it's taken out like any other
                // words, so no stray "@name" (a citation key in a doc) is ever left behind.
                if let openMention { Button("Open") { openMention(mention) } }
            } else {
                TextField("Web address", text: $linkAddress, prompt: .prompt("Web address"))
                    .autocorrectionDisabled()
                Button("Save") { editor.run("link", linkAddress) }
                if let link = URL(string: editor.format.link), DocText.isOpenable(link) {
                    Button("Open") { openURL(link) }
                    Button("Remove", role: .destructive) { editor.run("link", "") }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: editor.linkRequest) {
            if let address = editor.linkRequest { linkAddress = address }
        }
        .pageHeader(onBack: { dismiss() }) {
            if readAlong {
                readingHeader()
            } else {
                PageBar(onBack: { dismiss() }) {
                    titleMenu
                } trailing: {
                    if let onShare {
                        HeaderButton("Share", systemImage: "person.2", action: onShare)
                    }
                    HeaderMenu("More doc actions", systemImage: "ellipsis") {
                        if saved != nil {
                            Button("Outline", systemImage: "list.bullet") { showsOutline.toggle() }
                            Button("Find and replace", systemImage: "magnifyingglass") { showsFind = true }
                            Button("Versions", systemImage: "clock") {
                                Task {
                                    if await savedNow() { showsVersions = true } else { couldNotSaveFirst = true }
                                }
                            }
                            Button("Listen", systemImage: "play.fill") { listen() }
                            Toggle("Focus", systemImage: "eye", isOn: settings.focus)
                            Button("Writing settings", systemImage: "gearshape") { showsSettings = true }
                            Button("Export", systemImage: "square.and.arrow.down") { showsExport = true }
                            if model.publishArticle != nil, item.journal == nil {
                                Button("Publish", systemImage: "globe") { openArticle() }
                            }
                        } else {
                            readerActions()
                        }
                    }
                }
            }
        }
        .inspector(isPresented: $showsOutline) {
            WritingOutline(
                headings: editor.outline,
                onJump: { heading in
                    editor.run("jump", heading.from)
                    #if os(iOS)
                    if UIDevice.current.userInterfaceIdiom == .phone { showsOutline = false }
                    #endif
                },
                onFold: { heading in editor.run("fold", heading.from) },
                onClose: { showsOutline = false },
                folded: $foldedHeadings
            )
            .halfSheet()
            .inspectorColumnWidth(min: 220, ideal: 280, max: 360)
        }
    }

    /// The doc's name, which opens the doc's own menu, as Apple's apps do.
    private var titleMenu: some View {
        Menu {
            Button("Rename", systemImage: "pencil") { renaming = true }
            Button("Tags", systemImage: "number") { startTag = nil; showsTags = true }
            titleActions()
        } label: {
            HStack(spacing: Space.s1) {
                PageBarTitle(title.isEmpty ? item.displayTitle : title, detail: saveStatus == "Saved" ? nil : saveStatus)
                Image(systemName: "chevron.down")
                    .font(Typeface.micro)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: Metric.headerButton)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(saved == nil)
    }

    private func sheets(_ view: some View) -> some View {
        view
        .sheet(isPresented: $showsArticle) {
            ArticlePublishingView(
                title: title, markdown: editor.text, draft: articleDraft ?? ArticleDraft(), model: model,
                save: { draft in
                    try await model.saveArticleDraft(item.id, draft: draft)
                    articleDraft = draft
                },
                onTitle: { title = $0 }
            )
        }
        .sheet(isPresented: $showsSettings, onDismiss: {
            let action = afterSettings
            afterSettings = nil
            action?()
        }) {
            WritingSettingsSheet(
                settings: settings,
                dailyTarget: Binding(get: { goals.dailyTarget }, set: { goals.dailyTarget = $0; goals.save(to: model.goalDefaults) }),
                style: editor.style,
                words: editor.stats.words,
                showsCounts: $showsCounts,
                docTarget: docTarget,
                onDocTarget: { target in
                    Task { if await model.setWordTarget(target, of: item.id) { docTarget = target } }
                },
                onCitations: { closeSettings { showsCite = true } }
            )
        }
        .sheet(isPresented: $showsCite) {
            CitationPicker(
                references: references,
                style: Binding(get: { editor.style }, set: { editor.run("style", $0.rawValue) })
            , onNewSource: { urls in Task { await model.importFiles(urls) } }) { reference in editor.run("cite", reference.id) }
        }
        .sheet(isPresented: $showsCrossRef) {
            CrossReferencePicker(
                labels: editor.labels, headings: editor.outline,
                onPick: { id in editor.run("crossref", id) },
                onLabel: { heading in
                    Task {
                        if let id = await editor.call("label", heading.from) as? String, !id.isEmpty {
                            editor.run("crossref", id)
                        }
                    }
                }
            )
        }
        .sheet(isPresented: $showsDocLink) {
            DocLinkPicker(docs: model.items.filter { $0.id != item.id }, folders: model.library.folders) { title in
                editor.run("wikilink", title)
            }
        }
        .sheet(isPresented: $showsCommands, onDismiss: {
            guard opensPhotosAfterInsert else { return }
            opensPhotosAfterInsert = false
            executeCommand(.photo, fromSlash: false)
        }) {
            WritingCommandSheet { command in
                if command == .photo { opensPhotosAfterInsert = true }
                else { executeCommand(command, fromSlash: false) }
            }
        }
        .photoChooser(isPresented: $showsPhotoChooser, kinds: .photos, limit: 10) { picked in
            await insertPickedPhotos(picked)
        }
        .alert("Photos", isPresented: Binding(get: { photoNotice != nil }, set: { if !$0 { photoNotice = nil } })) {
            Button("OK", role: .cancel) { photoNotice = nil }
        } message: {
            Text(photoNotice ?? "")
        }
        .sheet(isPresented: $showsTags) {
            TagBrowserSheet(model: model, currentItem: item, startTag: startTag)
        }
        .sheet(isPresented: $showsExport) {
            ExportSheet(
                item: item, model: model,
                read: { text in
                    await editor.exportDocument(text, title: title)
                },
                currentText: {
                    await editor.flush()
                    await save()
                    return editor.text
                }
            )
        }
        .sheet(isPresented: $showsBacklinks) {
            BacklinksSheet(item: item, model: model)
        }
        .sheet(isPresented: $showsVersions) {
            VersionHistorySheet(item: item, model: model) { await reload() }
        }
        .alert("Writing hasn’t saved", isPresented: $couldNotSaveFirst) {
            Button("Try again") { Task { if await savedNow() { showsVersions = true } else { couldNotSaveFirst = true } } }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            "No doc called “\(missingLink ?? "")”",
            isPresented: Binding(get: { missingLink != nil }, set: { if !$0 { missingLink = nil } })
        ) {
            Button("Make it") {
                if let title = missingLink { Task { await model.createLinkedDoc(title, from: item) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A new doc with that title goes beside this one, and the link leads to it.")
        }
    }

    /// Opening, saving, versions, and keeping up with the Reader.
    private func lifecycle(_ view: some View) -> some View {
        view
        .onChange(of: editor.findRequests) { showsFind = true }
        .onChange(of: model.docTitles) { editor.useDocs(model.docTitles) }
        // A link that named a heading jumps there once the page has read the doc's headings.
        .onChange(of: editor.outline) { jumpToLinkedHeading() }
        // A reference library imported or changed while the doc is open is picked up straight away.
        .onChange(of: model.items.filter { $0.mime == References.mime }.map(\.updatedAt)) {
            Task { await loadReferences(sendToPage: true) }
        }
        .task {
            goals = WritingGoals.load(from: model.goalDefaults)
            editor.onOpen = { url in openURL(url) }
            editor.onWikiLink = { target, heading in
                if !model.followWikiLink(target, heading: heading, from: item) { missingLink = target }
            }
            editor.onWordsWritten = { words in
                goals.add(words)
                goals.save(to: model.goalDefaults)
            }
            editor.onPlace = { cursor, scroll in
                model.remember(.doc(scroll: scroll, cursor: cursor), for: item.id)
            }
            await editor.start()
            // Coming back from a linked doc keeps the page as it was, with its undo history and place.
            if saved == nil {
                if case .spot(.doc(let scroll, let cursor)) = await model.opening(of: item) {
                    editor.startPlace = (cursor, scroll)
                }
                await reload()
            }
            await model.prepareListening(to: item.id)
        }
        // Listen reads what's saved, so anything just typed has to get there first.
        .onChange(of: readAlong) {
            Task {
                await editor.flush()
                await save()
            }
        }
        .onChange(of: model.items) {
            // A sync brought a newer version. With nothing unsaved here, the editor just catches up.
            guard draft == saved, let latest = model.items.first(where: { $0.id == item.id }),
                  latest.updatedAt != version
            else { return }
            Task { await reload() }
        }
        .task(id: item.id) {
            let links = (try? await model.indexedBacklinks(to: item.id))?.count ?? 0
            linkedFrom = LinkedFromCard.label(links: links, sameTitled: model.duplicateTitleSiblings(of: item).count)
        }
        .onChange(of: saved != nil) {
            #if DEBUG
            if saved != nil, ReaderModel.writingRoutes.contains(model.debugPDFRoute ?? "") || model.debugPDFRoute == "publish" {
                switch model.debugPDFRoute {
                case "outline": showsOutline = true
                case "writing": showsSettings = true
                case "cite": showsCite = true
                case "versions": showsVersions = true
                case "export": showsExport = true
                case "publish":
                    var sample = ArticleDraft()
                    sample.tags = "winter uintas"
                    sample.cover = DebugSampleAssets.picture("dawn4")
                    articleDraft = sample
                    showsArticle = true
                default: break
                }
                model.debugPDFRoute = nil
            }
            #endif
            if saved != nil && model.requestedArticleEditor == item.id {
                model.requestedArticleEditor = nil
                showsArticle = true
            }
        }
        .task(id: draft) {
            try? await Task.sleep(for: Self.savePause)
            guard !Task.isCancelled else { return }
            await save()
        }
        .task(id: draft) {
            try? await Task.sleep(for: Self.versionPause)
            guard !Task.isCancelled, saved != nil else { return }
            await save()
            await model.snapshot(item.id)
        }
        .onDisappear {
            Task {
                await saveUntilKept()
                if saved != nil { await model.snapshot(item.id) }
            }
        }
    }

    /// The page is going away, so a save that fails is tried again until it lands.
    private func saveUntilKept() async {
        await editor.flush()
        for pause in LeavingSave.pauses {
            if await save() { return }
            try? await Task.sleep(for: pause)
        }
        await save()
    }

    private var writing: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            if saved != nil {
                TextField("Title", text: $title, prompt: .prompt("Title"))
                    .font(Typeface.display)
                    .focused($renaming)
                    .textFieldStyle(.plain)
                    .foregroundStyle(theme.textPrimary.color)
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s3)
                if !focus, editor.phase == .ready,
                   WritingReveal.counts(enabled: showsCounts, docTarget: docTarget, dailyTarget: goals.dailyTarget) {
                    WritingCountsLine(stats: editor.stats, docTarget: docTarget, goals: goals, editedAt: version)
                } else if let version {
                    Text("Edited \(version.ago())")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.horizontal, Space.s4)
                }
            }
            if saved != nil, !focus {
                let tags = WikiLinks.tags(in: editor.text)
                if !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Space.s2) {
                            ForEach(tags, id: \.self) { tag in
                                Button {
                                    startTag = WikiLinks.tagKey(tag)
                                    showsTags = true
                                } label: {
                                    Text("#" + tag.drop { $0 == "#" })
                                        .font(Typeface.caption.weight(.medium))
                                        .foregroundStyle(theme.textPrimary.color)
                                        .padding(.horizontal, Space.s3)
                                        .padding(.vertical, Space.s1)
                                        .background(theme.chip.color, in: Capsule())
                                        .touchTarget()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, Space.s4)
                    }
                }
            }
            if saved != nil, articleDraft != nil, model.publishArticle != nil {
                HStack(spacing: Space.s2) {
                    FilterPill("Writing", isSelected: !showsArticle) { editor.focus() }
                    FilterPill("Article", isSelected: showsArticle) { openArticle() }
                    Spacer()
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                // Over the page, which would cut the pills' shadow in a straight line.
                .zIndex(1)
            }
            if articleDraft != nil {
                Label {
                    Text(articleDraft?.publicationID == nil ? "Article draft" : "Published article")
                        .font(Typeface.tileLabel)
                        .tracking(Typeface.tileLabelTracking)
                        .textCase(.uppercase)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "newspaper")
                        .font(Typeface.tileLabel)
                }
                .foregroundStyle(theme.textSecondary.color)
                .padding(.horizontal, Space.s4)
            }
            if saveFailed {
                ProblemCard("Writing hasn’t saved", systemImage: "exclamationmark.circle", detail: "Your draft is still here.") {
                    HeaderPill("Try again") { Task { await editor.flush(); await save() } }
                }
                .padding(.horizontal, Space.s4)
            }
            if showsFind {
                WritingFindBar(controller: editor) { showsFind = false }
            }
            if let keptOriginal {
                ConversionNotice(
                    onConfirm: {
                        Task {
                            if await model.confirmConversion(item.id) { self.keptOriginal = nil }
                        }
                    },
                    onShowOriginal: { model.requestedItem = keptOriginal }
                )
            }
            WritingEditorView(controller: editor, webView: editor.webView)
                .overlay {
                    if saved == nil || editor.phase == .starting {
                        ProgressView()
                            .accessibilityLabel("Opening doc")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Backdrop())
                    }
                }
            if let linkedFrom, !focus {
                LinkedFromCard(value: linkedFrom) { showsBacklinks = true }
                    .padding(.horizontal, Space.s4)
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: Space.s2) {
                // The page reports any "@word"; the same rules as everywhere else decide (a space only in a date).
                if editor.mention.active, !editor.slash.active, MentionText.typing("@" + editor.mention.query) != nil {
                    MentionPicker(query: editor.mention.query) { picked in editor.insertMention(picked) }
                        .padding(.horizontal, Space.s4)
                }
                if editor.slash.active {
                    WritingSlashBar(
                        query: editor.slash.query,
                        onSelect: { command in executeCommand(command, fromSlash: true) },
                        onDismiss: { editor.dismissSlash() }
                    )
                }
                if saved != nil, focus {
                    HStack(spacing: Space.s2) {
                        Spacer(minLength: 0)
                        Button {
                            settings.focus.wrappedValue = false
                        } label: {
                            Label("Exit focus", systemImage: "arrow.down.right.and.arrow.up.left")
                                .font(Typeface.caption.weight(.medium))
                                .foregroundStyle(theme.textSecondary.color)
                                .padding(.horizontal, Space.s3)
                                .padding(.vertical, Space.s2)
                                .neumorphic(.raised, in: Capsule())
                        }
                        .buttonStyle(TextPress())
                        .padding(.trailing, Space.s4)
                        .padding(.bottom, Space.s2)
                    }
                } else if saved != nil, editor.phase == .ready {
                    WritingToolRow(controller: editor, onInsert: { showsCommands = true }) {
                        ForEach(1...3, id: \.self) { level in
                            Button("Heading \(level)") { editor.run("heading", level) }
                        }
                        Button("Numbered list") { editor.run("numbered") }
                        Button("Callout") { editor.run("callout") }
                        Button("Code block") { editor.run("codeBlock") }
                        Button("Divider") { editor.run("divider") }
                        Button("Footnote") { editor.run("footnote") }
                        Button("Cite") { showsCite = true }
                        Button("Cross-reference") { showsCrossRef = true }
                        Button("Link to a doc") { showsDocLink = true }
                        Toggle("Markdown source", isOn: settings.sourceMode)
                        Button("Undo") { editor.run("undo") }
                        Button("Redo") { editor.run("redo") }
                        #if os(iOS)
                        Button("Hide keyboard") { editor.run("blur") }
                        #endif
                    }
                    .padding(.bottom, Space.s2)
                }
            }
        }
    }

    private func listen() {
        Task {
            await editor.flush()
            await save()
            guard draft == saved else { return }
            await model.openListenPlayer(for: item.id)
        }
    }

    private func openArticle() {
        Task {
            await editor.flush()
            await save()
            showsArticle = true
        }
    }

    private func closeSettings(then action: @escaping () -> Void) {
        afterSettings = action
        showsSettings = false
    }

    /// Waits out a save already running. False when the words on the page aren't kept.
    private func savedNow() async -> Bool {
        await editor.flush()
        while isSaving {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return await save() && draft == saved
    }

    private func reload() async {
        do {
            // The navigation value can be out of date, so only its ID is trusted.
            let opened = try await model.loadWritingNote(item.id)
            // Words that never saved come back, and save against the version they were written on.
            let unsaved = model.unsavedNotes[item.id]
            photos = unsaved?.photos ?? opened.photos
            let text = unsaved?.text ?? opened.text
            editor.load(text, settings: settings.wrappedValue, docs: model.docTitles, photos: photos)
            foldedHeadings = []
            title = unsaved?.title ?? opened.item.title
            articleDraft = opened.item.article
            docTarget = opened.item.wordTarget
            keptOriginal = opened.item.keptOriginalID
            saved = Draft(title: title, revision: editor.revision - (unsaved == nil ? 0 : 1))
            savedText = unsaved == nil ? opened.text : unsaved?.base
            version = unsaved?.version ?? opened.item.updatedAt
            saveFailed = unsaved != nil
            await loadReferences(sendToPage: true)
        } catch {
            failed = true
        }
    }

    private func jumpToLinkedHeading() {
        guard let linked = model.linkedHeading, linked.id == item.id, !editor.outline.isEmpty else { return }
        model.linkedHeading = nil
        editor.run("goToHeading", linked.heading)
    }

    /// Reads every reference library. The page gets them too when it's already showing the doc.
    @discardableResult
    private func loadReferences(sendToPage: Bool) async -> Data {
        let library = await model.referenceLibrary()
        references = References.summaries(library)
        if sendToPage { editor.useLibrary(library) }
        return library
    }

    /// One at a time, because a second save sent from the same version would look like a conflict.
    /// It loops so that anything typed while a save was running still lands.
    /// True once everything typed is kept.
    @discardableResult
    private func save() async -> Bool {
        guard !isSaving, !isInsertingPhotos else { return false }
        isSaving = true
        defer { isSaving = false }
        while let saved, let version, draft != saved {
            let current = draft
            let outgoingText = editor.text
            // Held before the write, so leaving while it's failing still keeps them.
            model.unsavedNotes[item.id] = UnsavedNote(title: current.title, text: outgoingText, base: savedText, version: version, photos: photos)
            switch await model.saveNote(item.id, title: current.title, body: outgoingText, mime: MarkdownText.mime,
                                        basedOn: version, baseBody: savedText, photos: photos) {
            case .saved(let item):
                self.saved = current
                self.savedText = outgoingText
                self.version = item.updatedAt
                await model.recordIndexedNote(item, markdown: outgoingText)
            case .merged(let item, let mergedText):
                if let stored = try? await model.loadWritingNote(item.id).photos {
                    let existing = Set(photos.map(\.id))
                    photos.append(contentsOf: stored.filter { !existing.contains($0.id) })
                }
                // Read before the check, so nothing waits between it and the new text going in.
                let library = await loadReferences(sendToPage: false)
                await editor.flush()
                guard draft == current else {
                    // Typed more while it merged. Keeping the old version makes the next turn merge those
                    // words in as well, instead of the page being replaced under them.
                    self.saved = current
                    self.savedText = outgoingText
                    continue
                }
                self.version = item.updatedAt
                self.savedText = mergedText
                if item.title != title { title = item.title }
                if mergedText != editor.text {
                    editor.load(mergedText, settings: settings.wrappedValue, library: library, docs: model.docTitles, photos: photos)
                    self.saved = Draft(title: item.title, revision: editor.revision)
                } else {
                    editor.usePhotos(photos)
                    self.saved = Draft(title: item.title, revision: current.revision)
                }
                await model.recordIndexedNote(item, markdown: mergedText)
            case .keptAsCopy:
                // The model opens the copy. Matching here stops this editor making another one.
                self.saved = current
                saveFailed = false
                model.unsavedNotes[item.id] = nil
                return true
            case nil:
                saveFailed = true
                return false
            }
            saveFailed = false
            model.unsavedNotes[item.id] = nil
        }
        return true
    }
    private func executeCommand(_ command: WritingSlashCommand, fromSlash: Bool) {
        if command == .wikilink {
            if fromSlash { editor.runSlash(.wikilink) }
            showsDocLink = true
            return
        }
        if command == .photo {
            Task {
                if await editor.call("preparePhotos", fromSlash) as? Bool == true {
                    if fromSlash { editor.dismissSlash() }
                    showsPhotoChooser = true
                } else {
                    photoNotice = "The editor couldn’t prepare an insertion point."
                }
            }
            return
        }
        if fromSlash {
            editor.runSlash(command)
            return
        }
        editor.insert(command)
    }

    private func insertPickedPhotos(_ picked: [ChosenMedia]) async {
        guard !picked.isEmpty, !isInsertingPhotos else { return }
        isInsertingPhotos = true
        await editor.flush()
        let textBytes = (try? JSONEncoder().encode(editor.text).count) ?? editor.text.utf8.count
        let used = photos.reduce(textBytes) { $0 + NotePhoto.encodedBytes(for: $1.data) }
        // Leave room for the attachment records and their Markdown references.
        let budget = ReaderFile.wholeLimit - used - 64 * 1024
        let result = ReaderModel.prepareNotePhotos(picked, byteBudget: budget)
        let inserted = if result.photos.isEmpty { false } else { await editor.insertPhotos(result.photos) }
        if inserted { photos.append(contentsOf: result.photos) }
        isInsertingPhotos = false
        if inserted {
            await save()
        }
        if !inserted || result.failed > 0 {
            photoNotice = !inserted
                ? "The selected photos couldn’t be added to this doc."
                : "\(result.failed) \(result.failed == 1 ? "photo" : "photos") couldn’t be added to this doc."
        }
    }
}

/// Says an older doc was converted, and that its original is kept until the person is happy.
struct ConversionNotice: View {
    let onConfirm: () -> Void
    let onShowOriginal: () -> Void

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            Text("This doc now opens in the new editor")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("It was converted to Markdown. The original is kept as a read-only copy beside it until you say this looks right.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s4) {
                Button("Looks right", action: onConfirm)
                    .foregroundStyle(theme.accent.color)
                Button("See the original", action: onShowOriginal)
                    .foregroundStyle(theme.textPrimary.color)
            }
            .font(Typeface.callout)
            .buttonStyle(.plain)
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .padding(.horizontal, Space.s4)
    }
}

/// The writing bar for pages without a note's extra tools: journal entries, shared docs, group docs and wiki
/// pages. It brings what its buttons open, so none of them can be left doing nothing.
struct WritingBar: View {
    let controller: WritingEditorController
    var journal = false
    var compact = false
    var beginGroupEdit: (() -> Void)? = nil

    @State private var showsCommands = false
    @State private var linkAddress = ""
    @Environment(\.openMention) private var openMention
    @Environment(\.openURL) private var openURL

    private var mention: Mention? { DocMentionLink.mention(at: controller.format.link) }

    /// Photos and links to your own docs belong to private notes.
    static let commands = WritingSlashCommand.allCases.filter { $0 != .photo && $0 != .wikilink }

    var body: some View {
        VStack(spacing: Space.s2) {
            if controller.mention.active, !controller.slash.active, MentionText.typing("@" + controller.mention.query) != nil {
                MentionPicker(query: controller.mention.query) { controller.insertMention($0) }
                    .padding(.horizontal, Space.s4)
            }
            if controller.slash.active {
                WritingSlashBar(query: controller.slash.query, commands: Self.commands) { controller.runSlash($0) } onDismiss: {
                    controller.dismissSlash()
                }
            }
            if journal {
                groupTools({})
            } else if let beginGroupEdit {
                groupTools(beginGroupEdit)
            } else {
                WritingFormatBar(controller: controller, compact: compact) { showsCommands = true }
            }
        }
        .padding(.bottom, Space.s2)
        .sheet(isPresented: $showsCommands) {
            WritingCommandSheet(commands: Self.commands) { controller.insert($0) }
        }
        .alert(mention.map(DocMentionLink.heading) ?? "Link", isPresented: Binding(get: { controller.linkRequest != nil }, set: { if !$0 { controller.linkRequest = nil } })) {
            if let mention {
                if let openMention { Button("Open") { openMention(mention) } }
            } else {
                TextField("Web address", text: $linkAddress, prompt: .prompt("Web address"))
                    .autocorrectionDisabled()
                Button("Save") { controller.run("link", linkAddress) }
                if let link = URL(string: controller.format.link), DocText.isOpenable(link) {
                    Button("Open") { openURL(link) }
                    Button("Remove", role: .destructive) { controller.run("link", "") }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: controller.linkRequest) {
            if let address = controller.linkRequest { linkAddress = address }
        }
    }

    private func groupTools(_ begin: @escaping () -> Void) -> some View {
        WritingToolRow(controller: controller, begin: begin, onInsert: { showsCommands = true }) {
            ForEach(1...3, id: \.self) { level in
                Button("Heading \(level)") { begin(); controller.run("heading", level) }
            }
            Button("Numbered list") { begin(); controller.run("numbered") }
            Button("Footnote") { begin(); controller.run("footnote") }
            if journal {
                Button("Callout") { controller.run("callout") }
                Button("Code block") { controller.run("codeBlock") }
                Button("Divider") { controller.run("divider") }
            }
            Button("Undo") { begin(); controller.run("undo") }
            Button("Redo") { begin(); controller.run("redo") }
            #if os(iOS)
            Button("Hide keyboard") { controller.run("blur") }
            #endif
        }
    }
}

/// The plain row of writing buttons: Insert, formatting, and the common marks.
struct WritingToolRow<Formatting: View>: View {
    let controller: WritingEditorController
    var begin: () -> Void = {}
    let onInsert: () -> Void
    @ViewBuilder let formatting: () -> Formatting

    var body: some View {
        let format = controller.format
        return HStack(spacing: 0) {
            tool("Insert block", "plus") { begin(); onInsert() }
            Menu {
                formatting()
            } label: {
                Image(systemName: "textformat").frame(maxWidth: .infinity, minHeight: Metric.headerButton)
            }.accessibilityLabel("Formatting")
            tool("Bold", "bold", format.bold) { begin(); controller.run("bold") }
            tool("Italic", "italic", format.italic) { begin(); controller.run("italic") }
            tool("Bulleted list", "list.bullet", format.list == "bullet") { begin(); controller.run("bullet") }
            tool("Checklist", "checklist", format.list == "task") { begin(); controller.run("task") }
            tool("Link", "link", !format.link.isEmpty) { begin(); controller.linkRequest = format.link }
            tool("Quote", "text.quote", format.quote) { begin(); controller.run("quote") }
        }
        .font(Typeface.callout)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(Theme.current.textPrimary.color)
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.s1)
        .neumorphic(.raised, in: Capsule())
        .padding(.horizontal, Space.s4)
        .allowsHitTesting(controller.phase == .ready)
    }

    private func tool(_ name: String, _ symbol: String, _ selected: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                .background { if selected { Circle().fill(Theme.current.chip.color) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension WritingEditorController {
    /// Puts a block at the cursor, for the kinds the page can make by itself.
    func insert(_ command: WritingSlashCommand) {
        switch command {
        case .h1: run("heading", 1)
        case .h2: run("heading", 2)
        case .h3: run("heading", 3)
        case .bullet: run("bullet")
        case .numbered: run("numbered")
        case .task: run("task")
        case .quote: run("quote")
        case .callout: run("callout")
        case .codeBlock: run("codeBlock")
        case .divider: run("divider")
        case .wikilink, .photo: break
        }
    }
}

/// Headings, emphasis, lists, quotes, links and undo, always within reach: on iPhone it rides above the
/// keyboard. With a keyboard the same commands have shortcuts: Command-B, I and K, Command-Option-0 to 3,
/// Command-Shift-7, 8 and X, Command-Z and Command-Shift-Z, and Command-F and G for find.
struct WritingFormatBar: View {
    let controller: WritingEditorController
    /// The tools only a private note has. A page without one leaves its button out.
    var sourceMode: Binding<Bool>?
    var compact = false
    let onCommands: () -> Void
    var onCite: (() -> Void)?
    var onCrossRef: (() -> Void)?
    var onDocLink: (() -> Void)?

    var body: some View {
        let format = controller.format
        let theme = Theme.current
        // One floating glass capsule, as on the canvas (2026-12-03): the common marks first, the rest a
        // swipe away, and Insert as the one solid pill.
        HStack(spacing: Space.s1) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    iconButton("bold", label: "Bold", isOn: format.bold) { controller.run("bold") }
                    iconButton("italic", label: "Italic", isOn: format.italic) { controller.run("italic") }
                    textButton(compact ? "H" : "H1", label: "Heading", isOn: format.heading == 1) { controller.run("heading", 1) }
                    if compact { checklist(isOn: format.list == "task") }
                    textButton("H2", label: "Subheading", isOn: format.heading == 2) { controller.run("heading", 2) }
                    textButton("H3", label: "Minor heading", isOn: format.heading == 3) { controller.run("heading", 3) }
                    if !compact { checklist(isOn: format.list == "task") }
                    iconButton("list.bullet", label: "Bulleted list", isOn: format.list == "bullet") { controller.run("bullet") }
                    iconButton("list.number", label: "Numbered list", isOn: format.list == "numbered") { controller.run("numbered") }
                    iconButton("text.quote", label: "Quote", isOn: format.quote) { controller.run("quote") }
                    iconButton("info.circle", label: "Callout", isOn: false) { controller.run("callout") }
                    iconButton("chevron.left.forwardslash.chevron.right", label: "Code block", isOn: false) { controller.run("codeBlock") }
                    iconButton("minus", label: "Divider", isOn: false) { controller.run("divider") }
                    iconButton("link", label: "Link", isOn: !format.link.isEmpty) { controller.linkRequest = format.link }
                    iconButton("textformat.superscript", label: "Footnote", isOn: false) { controller.run("footnote") }
                    if let onCite { iconButton("quote.opening", label: "Cite", isOn: false, action: onCite) }
                    if let onCrossRef {
                        iconButton("arrow.turn.down.right", label: "Cross-reference", isOn: false, action: onCrossRef)
                    }
                    if let onDocLink { iconButton("link.badge.plus", label: "Link to a doc", isOn: false, action: onDocLink) }
                    if let sourceMode {
                        iconButton("doc.plaintext", label: "Markdown source", isOn: sourceMode.wrappedValue) {
                            sourceMode.wrappedValue.toggle()
                        }
                    }
                    iconButton("arrow.uturn.backward", label: "Undo", isOn: false) { controller.run("undo") }
                    iconButton("arrow.uturn.forward", label: "Redo", isOn: false) { controller.run("redo") }
                    #if os(iOS)
                    iconButton("keyboard.chevron.compact.down", label: "Hide keyboard", isOn: false) { controller.run("blur") }
                    #endif
                }
            }
            .frame(maxWidth: .infinity)
            // Buttons fade out as they pass under Insert, rather than running into it.
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: Space.s5)
                }
            }
            Button(action: onCommands) {
                Text("/ Insert")
                    .font(Typeface.callout.weight(.medium))
                    .foregroundStyle(theme.accentOn.color)
                    .padding(.horizontal, Space.s3 + Space.s1 / 2)
                    .frame(height: Space.s6 + Space.s1 + Space.s1 / 2)
                    .background(theme.accent.color, in: Capsule())
                    .touchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Insert block")
        }
        .padding(.horizontal, Space.s2)
        .frame(height: Space.s7 + Space.s1 / 2)
        .neumorphic(.raised, in: Capsule())
        // One line over the page, so its letters stop growing before they're cut off.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // The compact bar sits beside Listen, in a row with its own margins.
        .padding(.horizontal, compact ? 0 : Space.s4)
        .disabled(controller.phase != .ready)
    }

    private func textButton(_ text: String, label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        button(label: label, isOn: isOn, action: action) {
            Text(text).font(Typeface.callout)
        }
    }

    private func iconButton(_ name: String, label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        button(label: label, isOn: isOn, action: action) {
            Image(systemName: name).font(Typeface.callout)
        }
    }

    private func button(label: String, isOn: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            content()
                .foregroundStyle(isOn ? theme.accent.color : theme.textPrimary.color)
                .frame(width: compact ? Metric.headerButton : Space.s6 + Space.s2, height: Space.s6 + Space.s1 + Space.s1 / 2)
                // On is a soft chip, never pressed in.
                .background(isOn ? theme.textPrimary.color.opacity(Glass.chip) : .clear, in: Capsule())
                .touchTarget(gap: 0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func checklist(isOn: Bool) -> some View {
        iconButton("checklist", label: "Checklist", isOn: isOn) { controller.run("task") }
    }
}

/// The mention a `totality:` link in a doc stands for, or nil.
enum DocMentionLink {
    /// Where it really goes, whatever its words say, since a shared doc's words could say anything.
    static func heading(_ mention: Mention) -> String {
        switch mention {
        case .person(let handle): "Open @\(handle)'s profile"
        case .date: "Open \(mention.shown)"
        case .item(let module, _, _, _): module == .reader ? "Open a doc in Reader" : "Open in \(module.rawValue.capitalized)"
        }
    }

    static func mention(at link: String) -> Mention? {
        // Read as a tapped mention is: by where it points, with no words of its own.
        guard link.hasPrefix("totality:"), !link.contains(where: { $0.isWhitespace || $0 == ")" }),
              let url = URL(string: "totality-mention:" + link.dropFirst("totality:".count)) else { return nil }
        return Mention(url: url)
    }
}

/// How long to wait between tries when a page that's going away couldn't save.
enum LeavingSave {
    static let pauses: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60), .seconds(120)]
}
