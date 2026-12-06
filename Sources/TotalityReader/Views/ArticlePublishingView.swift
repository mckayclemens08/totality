import SwiftUI
import TotalityCore
import TotalityUI

struct ArticlePublishingView: View {
    let title: String
    let markdown: String
    let save: (ArticleDraft?) async throws -> Void
    let publish: ((ArticleSubmission) async throws -> UUID)?
    let unpublish: ((UUID, ArticleAudience) async throws -> Void)?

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
    @State private var addingTag = false
    @State private var newTag = ""

    init(
        title: String, markdown: String, draft: ArticleDraft,
        save: @escaping (ArticleDraft?) async throws -> Void,
        publish: ((ArticleSubmission) async throws -> UUID)?,
        unpublish: ((UUID, ArticleAudience) async throws -> Void)?
    ) {
        self.title = title
        self.markdown = markdown
        self.save = save
        self.publish = publish
        self.unpublish = unpublish
        _draft = State(initialValue: draft)
        _audience = State(initialValue: draft.audience ?? .everyone)
    }

    private var submission: ArticleSubmission {
        ArticleSubmission(title: title, markdown: markdown, draft: draft, audience: audience)
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s5) {
                        cover
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(title.isEmpty ? "Untitled" : title)
                                .font(Typeface.screenTitle)
                                .foregroundStyle(theme.textPrimary.color)
                                .accessibilityAddTraits(.isHeader)
                            Text("Title comes from your note")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        TextField(text: $draft.subtitle, prompt: placeholder("Subtitle")) { Text("Subtitle") }
                            .font(Typeface.body)
                            .raisedField()
                        tagChips
                        audiencePicker
                        if let problem = submission.problem { message(problem) }
                        if let notice { message(notice) }
                        actions
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s2)
                    .padding(.bottom, Space.s6)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(Backdrop())
            .foregroundStyle(theme.textPrimary.color)
            .tint(theme.accent.color)
            .disabled(busy)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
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
                                    .frame(height: 190)
                                    .overlay { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                                    .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                            }
                            ArticleMarkdown(markdown)
                        }
                        .frame(maxWidth: 660, alignment: .leading)
                        .padding(Space.s5)
                        .frame(maxWidth: .infinity)
                    }
                    .background(Backdrop())
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .navigationTitle("Preview")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { preview = false } } }
                }
            }
            .confirmationDialog("Publish to \(audience.name)?", isPresented: $confirmation, titleVisibility: .visible) {
                Button("Publish") {
                    let outgoing = submission
                    run {
                        guard let publish else { return }
                        try await save(outgoing.draft)
                        draft.publicationID = try await publish(outgoing)
                        draft.audience = outgoing.audience
                        try await save(draft)
                        dismiss()
                    }
                }
            } message: {
                Text(audience.disclosure)
            }
            .confirmationDialog("Unpublish article?", isPresented: $removing, titleVisibility: .visible) {
                Button("Unpublish", role: .destructive) {
                    guard let unpublish, let id = draft.publicationID else { return }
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
    }

    private var header: some View {
        HStack {
            HeaderButton("Close", systemImage: "xmark") { dismiss() }
                .disabled(busy || pendingUnpublish != nil)
            Spacer(minLength: Space.s2)
            Text("Article")
                .font(Typeface.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.s2)
            HeaderButton("Preview", systemImage: "eye") { preview = true }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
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
            .frame(height: 170)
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
            Button("Remove cover", role: .destructive) { draft.cover = nil }
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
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
                        .background(theme.textPrimary.color.opacity(0.07), in: Capsule())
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
                        .overlay(Capsule().strokeBorder(theme.textTertiary.color, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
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
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("Who can read it")
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .textCase(.uppercase)
                .foregroundStyle(theme.textSecondary.color)
                .padding(.horizontal, Space.s2)
            GlassGroup {
                ForEach(ArticleAudience.allCases) { option in
                    Button { audience = option } label: {
                        HStack(alignment: .top, spacing: Space.s3) {
                            Image(systemName: audience == option ? "largecircle.fill.circle" : "circle")
                                .font(Typeface.body)
                                .foregroundStyle(audience == option ? theme.accent.color : theme.textTertiary.color)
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
            if locked {
                Text("Unpublish to change who can read it.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.horizontal, Space.s2)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                HeaderPill("Save draft", expands: true) { run { try await save(draft); dismiss() } }
                HeaderPill(draft.publicationID == nil ? "Publish" : "Publish changes", isProminent: true, expands: true) { confirmation = true }
                    .disabled(submission.problem != nil || publish == nil || pendingUnpublish != nil)
            }
            if draft.publicationID != nil {
                if pendingUnpublish != nil {
                    HeaderPill("Undo unpublish", expands: true) {
                        pendingUnpublish?.cancel()
                        pendingUnpublish = nil
                        notice = nil
                    }
                } else {
                    Button("Unpublish…", role: .destructive) { removing = true }
                        .font(Typeface.callout)
                        .buttonStyle(SoftPress())
                }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .padding(.horizontal, Space.s2)
    }

    private func run(_ task: @escaping () async throws -> Void) {
        busy = true
        notice = nil
        Task {
            defer { busy = false }
            do { try await task() }
            catch { notice = error.localizedDescription }
        }
    }
}
