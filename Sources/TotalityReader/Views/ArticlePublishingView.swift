import SwiftUI
import TotalityCore
import TotalityUI

struct ArticlePublishingView: View {
    let title: String
    let markdown: String
    let model: ReaderModel
    let save: (ArticleDraft?) async throws -> Void
    /// The same doc as a web page, where it can be one.
    var webPage: PublishPageSheet<SharedBlockText>?
    /// Where the title is changed, when the doc takes it back.
    var onTitle: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var headline: String
    @State private var onWeb = false
    @State private var saved: ArticleDraft
    @State private var groups: [ArticleGroupChoice]?
    @State private var groupsFailed = false
    @State private var copied = false
    @State private var editingTags = false
    @State private var typedTags = ""
    @State private var draft: ArticleDraft
    @State private var audience: ArticleAudience
    @State private var preview = false
    @State private var confirmation = false
    @State private var removing = false
    @State private var choosingCover = false
    @State private var busy = false
    @State private var pendingUnpublish: Task<Void, Never>?
    @State private var notice: String?
    @State private var trouble: Trouble?
    @State private var isPublishing = false
    @State private var username: String?

    init(
        title: String, markdown: String, draft: ArticleDraft, model: ReaderModel,
        save: @escaping (ArticleDraft?) async throws -> Void, webPage: PublishPageSheet<SharedBlockText>? = nil,
        startsOnWeb: Bool = false, onTitle: ((String) -> Void)? = nil
    ) {
        self.title = title
        self.markdown = markdown
        self.model = model
        self.save = save
        self.webPage = webPage
        self.onTitle = onTitle
        _headline = State(initialValue: title)
        _onWeb = State(initialValue: startsOnWeb)
        _draft = State(initialValue: draft)
        _saved = State(initialValue: draft)
        _audience = State(initialValue: draft.group == nil ? draft.audience ?? .everyone : .everyone)
    }

    /// Why it isn't published, when there's something to do about it.
    private enum Trouble: Equatable {
        case failed(String)
        case notAllowed(ArticleGroup)
    }

    /// Has to stay literally true: see docs/group-articles-design.md.
    static func consequence(as group: String) -> String {
        "Anyone can read it, and it isn’t encrypted. It shows \(group)’s name and your username. Your followers see it in Social."
    }

    private var submission: ArticleSubmission {
        ArticleSubmission(title: headline, markdown: markdown, draft: draft, audience: audience)
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if let trouble { banner(trouble) }
                    if !onWeb { cover }
                    if webPage != nil { kinds }
                    if onWeb, let webPage {
                        embedded(webPage)
                    } else {
                        rows
                        if let problem = submission.problem { message(problem) }
                        if let notice { message(notice) }
                        actions
                    }
                }
                .padding(Space.s4)
                .fitsSheet()
            }
            .background(Backdrop())
            .sheetHeader("Publish", isCloseDisabled: busy || pendingUnpublish != nil, onClose: { dismiss() }) {
                if !onWeb {
                    HeaderMenu("More", systemImage: "ellipsis") {
                        Button("Save draft", systemImage: "tray.and.arrow.down") { run { try await keep(); dismiss() } }
                        if draft.cover != nil {
                            Button("Remove cover", systemImage: "trash", role: .destructive) { draft.cover = nil }
                        }
                    }
                }
            }
            .foregroundStyle(theme.textPrimary.color)
            .tint(theme.accent.color)
            .disabled(busy)
            .alert("Tags", isPresented: $editingTags) {
                TextField("Tags", text: $typedTags)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                Button("Save") { draft.tags = typedTags }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Letters, numbers and underscores, up to 30 each.")
            }
            .photoChooser(isPresented: $choosingCover, limit: 1) { media in
                guard case .photo(let bytes, _)? = media.first else { return }
                let jpeg = await Task.detached {
                    ProfileBackgroundPhoto.decode(bytes).flatMap {
                        ProfileBackgroundPhoto.prepare($0, position: CGPoint(x: 0.5, y: 0.5), zoom: 1)
                    }
                }.value
                if let jpeg { draft.cover = jpeg } else { notice = "This cover photo couldn’t be prepared." }
            }
            .sheet(isPresented: $preview) {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.s5) {
                            if draft.publicationID == nil || pendingUnpublish == nil {
                                TextField("Title", text: $headline, axis: .vertical)
                                    .font(Typeface.display)
                                    .onChange(of: headline) { onTitle?(headline) }
                                TextField(text: $draft.subtitle, prompt: placeholder("Subtitle")) { Text("Subtitle") }
                                    .font(Typeface.title)
                            }
                            if let cover = draft.cover, let image = ProfileBackgroundPhoto.decode(cover) {
                                Color.clear
                                    .frame(height: Metric.cover)
                                    .overlay { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                                    .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                            }
                            ArticleMarkdown(markdown)
                        }
                        .frame(maxWidth: 660, alignment: .leading)
                        .padding(Space.s4)
                        .frame(maxWidth: .infinity)
                    }
                    .background(Backdrop())
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .sheetHeader("Preview", close: "Done", onClose: { preview = false })
                }
            }
            .confirmationDialog(
                draft.group.map { "Publish as \($0.name)?" } ?? "Publish to \(audience.name)?",
                isPresented: $confirmation, titleVisibility: .visible
            ) {
                Button("Publish") { send() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(draft.group.map { Self.consequence(as: $0.name) } ?? audience.disclosure)
            }
            .confirmationDialog("Unpublish article?", isPresented: $removing, titleVisibility: .visible) {
                Button("Unpublish", role: .destructive) {
                    guard let unpublish = model.unpublishArticle, let id = draft.publicationID else { return }
                    let publishedAudience = draft.audience ?? audience
                    notice = "Unpublishing in 5 seconds."
                    pendingUnpublish = Task {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        pendingUnpublish = nil
                        run {
                            try await unpublish(id, publishedAudience)
                            draft.publicationID = nil
                            draft.audience = nil
                            try await save(draft)
                        }
                    }
                }
            } message: {
                Text("Your draft stays in Reader.")
            }
        }
        .interactiveDismissDisabled(busy || pendingUnpublish != nil)
        .underGrabber()
        .presentationDragIndicator(.visible)
        .task {
            username = await model.articleUsername?()
            await checkStanding()
        }
        .task { await loadGroups() }
        // A draft saves itself.
        .task(id: draft) {
            guard draft != saved, !busy else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, !busy else { return }
            do { try await keep() } catch { notice = error.localizedDescription }
        }
        .onDisappear {
            guard draft != saved else { return }
            let (last, save) = (draft, save)
            Task { try? await save(last) }
        }
    }

    private func keep() async throws {
        let now = draft
        try await save(now)
        saved = now
    }

    // MARK: Publishing

    private func send() {
        guard let publish = model.publishArticle else { return }
        let outgoing = submission
        (busy, isPublishing, notice, trouble) = (true, true, nil, nil)
        Task {
            defer { (busy, isPublishing) = (false, false) }
            do { try await save(outgoing.draft) } catch {
                notice = error.localizedDescription
                return
            }
            do {
                draft.publicationID = try await publish(outgoing)
            } catch {
                await refused(error)
                return
            }
            draft.audience = outgoing.audience
            do {
                try await keep()
                dismiss()
            } catch { notice = error.localizedDescription }
        }
    }

    private func refused(_ error: any Error) async {
        switch error as? ArticleRefusal {
        case .notAPublisher?:
            if let group = draft.group { trouble = .notAllowed(group) } else { trouble = .failed(error.localizedDescription) }
        case .takenDown?:
            await becomeDraft()
            notice = error.localizedDescription
        case .offline?:
            trouble = .failed("No connection. Your draft is saved.")
        default:
            trouble = .failed(error.localizedDescription)
        }
    }

    /// An article that's no longer up is a draft again, and can go out as a new one.
    private func becomeDraft() async {
        draft.publicationID = nil
        draft.audience = nil
        try? await save(draft)
    }

    /// A group's owner may have taken it down since, and an older version of the app doesn't keep the group's name in the
    /// draft. Offline, it stays as this phone last knew it.
    private func checkStanding() async {
        guard let id = draft.publicationID, draft.audience == .everyone, let standing = model.articleStanding,
              let now = try? await standing(id), !busy, draft.publicationID == id else { return }
        guard now.isUp else {
            notice = ArticleRefusal.takenDown.localizedDescription
            return await becomeDraft()
        }
        guard now.group != draft.group else { return }
        draft.group = now.group
        try? await save(draft)
    }

    @ViewBuilder
    private func banner(_ trouble: Trouble) -> some View {
        switch trouble {
        case .failed(let detail):
            StateBanner("Couldn’t publish", systemImage: "exclamationmark.triangle", detail: detail, isProblem: true) {
                HeaderPill("Try again", isProminent: true, expands: true) { send() }
                    .disabled(submission.problem != nil)
            }
        case .notAllowed(let group):
            StateBanner("You can’t publish as \(group.name) now", systemImage: "exclamationmark.triangle",
                        detail: "The owner changed who can.", isProblem: true) {
                // One that's up keeps the name it went out under.
                if draft.publicationID == nil {
                    HeaderPill("Publish as you", isProminent: true, expands: true) {
                        draft.group = nil
                        self.trouble = nil
                    }
                }
            }
        }
    }

    /// The cover leads, as a wide glass tile; tapping it chooses or changes the photo.
    @ViewBuilder private var cover: some View {
        let theme = Theme.current
        Button { choosingCover = true } label: {
            Group {
                if let data = draft.cover, let image = ProfileBackgroundPhoto.decode(data) {
                    Color.clear
                        .overlay { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                        .clipped()
                } else {
                    Label("Add a cover", systemImage: "photo")
                        .font(Typeface.callout.weight(.medium))
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: Metric.cover)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(draft.cover == nil ? "Add a cover" : "Change cover")
        .contextMenu {
            if draft.cover != nil {
                Button("Remove cover", systemImage: "trash", role: .destructive) { draft.cover = nil }
            }
        }
    }

    private var tags: [String] {
        draft.tags.split { $0.isWhitespace || $0 == "," }.map { $0.hasPrefix("#") ? String($0.dropFirst()) : String($0) }
    }

    private var kinds: some View {
        HStack(spacing: Space.s2) {
            HeaderPill("Article", isProminent: !onWeb) { onWeb = false }
                .accessibilityAddTraits(onWeb ? [] : .isSelected)
            HeaderPill("Web page", isProminent: onWeb) { onWeb = true }
                .accessibilityAddTraits(onWeb ? .isSelected : [])
        }
    }

    private func embedded(_ page: PublishPageSheet<SharedBlockText>) -> PublishPageSheet<SharedBlockText> {
        var page = page
        page.isEmbedded = true
        return page
    }

    /// One card: who it's from, its tags and who can read it. Each opens its own choice.
    @ViewBuilder private var rows: some View {
        let live = draft.publicationID != nil
        GlassGroup {
                Menu {
                    Button("You", systemImage: "person") { choose(nil) }
                    ForEach(groups ?? []) { choice in
                        if let group = choice.group {
                            Button(group.name, systemImage: "person.2") { choose(group) }
                        } else {
                            Button {} label: {
                                Text(choice.name)
                                Text(choice.detail)
                            }
                            .disabled(true)
                        }
                    }
                    if groupsFailed {
                        Button("Couldn’t load groups. Try again", systemImage: "arrow.clockwise") { Task { await loadGroups() } }
                    }
                } label: {
                    valueRow("As", draft.group?.name ?? "You")
                }
                .disabled(live)
                .accessibilityHint("Chooses who it’s from")
                RowLine()
            Button {
                typedTags = tags.joined(separator: ", ")
                editingTags = true
            } label: {
                valueRow("Tags", tags.isEmpty ? "None" : tags.joined(separator: ", "))
            }
            .buttonStyle(.plain)
            RowLine()
            Menu {
                // Friends and close friends belong to a person.
                ForEach(draft.group == nil ? ArticleAudience.allCases : [.everyone]) { option in
                    Button { audience = option } label: {
                        Text(option == .everyone ? "Everyone" : option.name)
                        Text(option.disclosure)
                    }
                }
            } label: {
                valueRow("Who can read it", audience == .everyone ? "Everyone" : audience.name)
            }
            .disabled(live)
        }
        // Said in words where the choice is made: what is encrypted and what isn't.
        message(draft.group.map { Self.consequence(as: $0.name) } ?? audience.disclosure)
        if live, draft.group == nil { message("Unpublish to change who can read it.") }
    }

    private func valueRow(_ name: String, _ value: String) -> some View {
        HStack(spacing: Space.s3) {
            Text(name).font(Typeface.headline).foregroundStyle(Theme.current.textPrimary.color)
            Spacer(minLength: Space.s2)
            Text(value).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: Metric.headerButton)
        .padding(.vertical, Space.s1)
        .contentShape(Rectangle())
    }

    private func choose(_ group: ArticleGroup?) {
        draft.group = group
        trouble = nil
        if group != nil { audience = .everyone }
    }

    private func loadGroups() async {
        groupsFailed = false
        do { groups = try await model.articleGroups?() ?? [] }
        catch is CancellationError {}
        catch { groupsFailed = true }
    }

    /// The public article's address, once it's out for everyone.
    private var link: URL? {
        guard let id = draft.publicationID, draft.audience == .everyone, let username else { return nil }
        return ArticleLink.url(handle: username, title: headline, id: id)
    }

    private var actions: some View {
        let live = draft.publicationID != nil
        return VStack(spacing: Space.s3) {
            if let link {
                HStack(spacing: Space.s3) {
                    HeaderPill("Open", systemImage: "safari", expands: true) { openURL(link) }
                    HeaderPill(copied ? "Copied" : "Copy link", systemImage: "doc.on.doc", expands: true) { copied = Clipboard.copy(link) }
                }
            }
            HeaderPill("Preview", expands: true) { preview = true }
            HeaderPill(isPublishing ? "Publishing…" : live ? "Update" : "Publish", isProminent: true, expands: true) { confirmation = true }
                .disabled(submission.problem != nil || model.publishArticle == nil || pendingUnpublish != nil)
            if live {
                if pendingUnpublish != nil {
                    HeaderPill("Undo unpublish", expands: true) {
                        pendingUnpublish?.cancel()
                        pendingUnpublish = nil
                        notice = nil
                    }
                } else {
                    HeaderPill("Unpublish", expands: true, isDestructive: true) { removing = true }
                }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
    }

    private func run(_ task: @escaping () async throws -> Void) {
        busy = true
        notice = nil
        trouble = nil
        Task {
            defer { busy = false }
            do { try await task() }
            catch { notice = error.localizedDescription }
        }
    }
}
