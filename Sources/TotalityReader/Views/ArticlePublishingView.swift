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
        NavigationStack {
            Form {
                Section {
                    Text(title.isEmpty ? "Untitled" : title).font(Typeface.headline)
                    TextField("Subtitle", text: $draft.subtitle)
                    TextField("Tags", text: $draft.tags)
                        .autocorrectionDisabled()
                    if let cover = draft.cover, let image = ProfileBackgroundPhoto.decode(cover) {
                        Image(decorative: image, scale: 1)
                            .resizable().scaledToFit()
                            .frame(maxHeight: 160)
                    }
                    Button(draft.cover == nil ? "Choose cover" : "Change cover", systemImage: "photo") { choosingCover = true }
                    if draft.cover != nil {
                        Button("Remove cover", role: .destructive) { draft.cover = nil }
                    }
                }
                Section {
                    Picker("Audience", selection: $audience) {
                        ForEach(ArticleAudience.allCases) { Text($0.name).tag($0) }
                    }
                    .disabled(draft.publicationID != nil)
                    Text(audience.disclosure).font(.footnote)
                }
                Section {
                    Button("Preview", systemImage: "eye") { preview = true }
                    Button("Save draft") { run { try await save(draft); dismiss() } }
                    Button(draft.publicationID == nil ? "Publish…" : "Publish changes…") { confirmation = true }
                        .disabled(submission.problem != nil || publish == nil || pendingUnpublish != nil)
                    if draft.publicationID != nil {
                        Button("Unpublish…", role: .destructive) { removing = true }
                            .disabled(pendingUnpublish != nil)
                    }
                    if pendingUnpublish != nil {
                        Button("Undo unpublish") {
                            pendingUnpublish?.cancel()
                            pendingUnpublish = nil
                            notice = nil
                        }
                    }
                    if let problem = submission.problem { Text(problem).font(.footnote) }
                    if let notice { Text(notice).font(.footnote) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.current.bg.color)
            .foregroundStyle(Theme.current.textPrimary.color)
            .tint(Theme.current.accent.color)
            .disabled(busy)
            .navigationTitle("Article")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy || pendingUnpublish != nil) }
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
                                    .overlay {
                                        RoundedRectangle(cornerRadius: Radius.md)
                                            .strokeBorder(Theme.current.textPrimary.color.opacity(0.16), lineWidth: 1)
                                            .allowsHitTesting(false)
                                    }
                            }
                            ArticleMarkdown(markdown)
                        }
                        .frame(maxWidth: 660, alignment: .leading)
                        .padding(Space.s5)
                        .frame(maxWidth: .infinity)
                    }
                    .background(Theme.current.bg.color)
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
