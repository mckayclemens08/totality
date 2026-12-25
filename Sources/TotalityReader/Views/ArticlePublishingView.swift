import SwiftUI
import TotalityCore
import TotalityUI

struct ArticlePublishingView: View {
    let title: String
    let markdown: String
    let model: ReaderModel
    let save: (ArticleDraft?) async throws -> Void

    @Environment(\.dismiss) private var dismiss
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
    @State private var choosingPublisher = false
    @State private var username: String?
    @State private var addingTag = false
    @State private var newTag = ""

    init(
        title: String, markdown: String, draft: ArticleDraft, model: ReaderModel,
        save: @escaping (ArticleDraft?) async throws -> Void
    ) {
        self.title = title
        self.markdown = markdown
        self.model = model
        self.save = save
        _draft = State(initialValue: draft)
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
        ArticleSubmission(title: title, markdown: markdown, draft: draft, audience: audience)
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s5) {
                    if let trouble { banner(trouble) }
                    cover
                    Text(title.isEmpty ? "Untitled" : title)
                        .font(Typeface.screenTitle)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    TextField(text: $draft.subtitle, prompt: placeholder("Subtitle")) { Text("Subtitle") }
                        .font(Typeface.body)
                        .raisedField()
                    tagChips
                    publisher
                    audiencePicker
                    if let problem = submission.problem { message(problem) }
                    if let notice { message(notice) }
                    actions
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s4)
                .padding(.bottom, Space.s6)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Backdrop())
            .sheetHeader("Article", isCloseDisabled: busy || pendingUnpublish != nil, onClose: { dismiss() }) {
                HeaderButton("Preview", systemImage: "eye") { preview = true }
            }
            .foregroundStyle(theme.textPrimary.color)
            .tint(theme.accent.color)
            .disabled(busy)
            .navigationDestination(isPresented: $choosingPublisher) {
                ArticlePublisherPicker(chosen: draft.group, username: username, model: model) { group in
                    draft.group = group
                    trouble = nil
                    if group != nil { audience = .everyone }
                    choosingPublisher = false
                }
            }
            .alert("Add a tag", isPresented: $addingTag) {
                TextField("Tag", text: $newTag)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                Button("Add") { addTag() }
                Button("Cancel", role: .cancel) { newTag = "" }
            } message: {
                Text("Letters, numbers and underscores, up to 30.")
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
                            ArticleHeading(title: title.isEmpty ? "Untitled" : title, subtitle: draft.subtitle)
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
        .task {
            username = await model.articleUsername?()
            await checkStanding()
        }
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
                try await save(draft)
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

    // MARK: Publish as

    @ViewBuilder private var publisher: some View {
        let isLive = draft.publicationID != nil
        if model.articleGroups != nil || draft.group != nil {
            VStack(alignment: .leading, spacing: Space.s2) {
                SectionLabel(isLive ? "Published as" : "Publish as")
                if isLive {
                    ArticlePublisherRow(group: draft.group, username: username) { EmptyView() }
                        .itemCard()
                        .accessibilityElement(children: .combine)
                } else {
                    Button { choosingPublisher = true } label: {
                        ArticlePublisherRow(group: draft.group, username: username) { Chevron() }.itemCard()
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Chooses who it’s from")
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
        if draft.cover != nil {
            Button(role: .destructive) { draft.cover = nil } label: {
                Text("Remove cover")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .touchTarget()
            }
                .buttonStyle(SoftPress())
        }
    }

    private var tags: [String] {
        draft.tags.split { $0.isWhitespace || $0 == "," }.map { $0.hasPrefix("#") ? String($0.dropFirst()) : String($0) }
    }

    private var tagChips: some View {
        let theme = Theme.current
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                ForEach(tags, id: \.self) { tag in
                    Button { removeTag(tag) } label: {
                        HStack(spacing: Space.s1) {
                            Text("#\(tag)")
                            Image(systemName: "xmark").imageScale(.small)
                        }
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .padding(.horizontal, Space.s3)
                        .padding(.vertical, Space.s2)
                        .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
                        .touchTarget(gap: Space.s2)
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("Remove tag \(tag)")
                }
                Button { addingTag = true } label: {
                    Label("Tag", systemImage: "plus")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.horizontal, Space.s3)
                        .padding(.vertical, Space.s2)
                        .overlay(Capsule().strokeBorder(theme.textTertiary.color, style: StrokeStyle(lineWidth: Space.hairline, dash: [3, 3])))
                        .touchTarget(gap: Space.s2)
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel("Add a tag")
            }
        }
    }

    private func addTag() {
        let tag = newTag.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "#", with: "")
        newTag = ""
        guard !tag.isEmpty, !tags.contains(tag) else { return }
        draft.tags = (tags + [tag]).joined(separator: " ")
    }

    private func removeTag(_ tag: String) {
        draft.tags = tags.filter { $0 != tag }.joined(separator: " ")
    }

    /// The same choices as posts and stories, each saying whether it's encrypted.
    private var audiencePicker: some View {
        let theme = Theme.current
        let locked = draft.publicationID != nil
        // Friends and close friends belong to a person.
        let options = draft.group == nil ? ArticleAudience.allCases : [.everyone]
        return VStack(alignment: .leading, spacing: Space.s2) {
            SectionLabel("Who can read it")
            GlassGroup {
                ForEach(options) { option in
                    Button { audience = option } label: {
                        HStack(alignment: .top, spacing: Space.s3) {
                            TickMark(isDone: audience == option)
                            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                Text(option.name)
                                    .font(Typeface.tileRow.weight(.medium))
                                    .foregroundStyle(theme.textPrimary.color)
                                Text(option.disclosure)
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, Space.s3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(audience == option ? .isSelected : [])
                }
            }
            .disabled(locked)
            if locked, draft.group == nil {
                Text("Unpublish to change who can read it.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                HeaderPill("Save draft", expands: true) { run { try await save(draft); dismiss() } }
                HeaderPill(isPublishing ? "Publishing…" : draft.publicationID == nil ? "Publish" : "Publish changes", isProminent: true, expands: true) { confirmation = true }
                    .disabled(submission.problem != nil || model.publishArticle == nil || pendingUnpublish != nil)
            }
            if draft.publicationID != nil {
                if pendingUnpublish != nil {
                    HeaderPill("Undo unpublish", expands: true) {
                        pendingUnpublish?.cancel()
                        pendingUnpublish = nil
                        notice = nil
                    }
                } else {
                    Button(role: .destructive) { removing = true } label: {
                        Text("Unpublish…").font(Typeface.callout).foregroundStyle(Theme.current.danger.color).touchTarget()
                    }
                        .buttonStyle(SoftPress())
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
