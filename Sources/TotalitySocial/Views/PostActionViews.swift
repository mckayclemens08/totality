import SwiftUI
import TotalityCore
import TotalityUI

/// The ... menu on a post, with the sheets its items open. One menu for the card and the detail.
struct PostMoreMenu: View {
    let model: SocialModel
    let post: SocialPost
    /// Drawn over a photo: a white icon on a dark round chip.
    var onPhoto = false
    /// The plain dots on a feed card.
    var bare = false
    var expanded = false
    var onGone: () -> Void = {}
    /// The card itself, for holding it: the same actions as More.
    var held: AnyView?
    var specificPhoto: PostMedia?
    var checkedPhoto = true
    @Environment(\.photoCopySaver) private var saver
    @State private var remindDraft: RemindMeDraft?
    @State private var confirmingBlock = false
    @State private var confirmingDelete = false
    @State private var reportingPost = false
    @State private var editing = false
    @State private var taskDraft: TaskDraft?
    @State private var savedReaderNote: ContentRef?
    @State private var confirmingReaderSave = false

    var body: some View {
        Group {
            if expanded {
                VStack(spacing: 0) { items }
                    .labelStyle(PostMenuLabel())
                    .buttonStyle(PostMenuButton())
                    .frame(width: Metric.headerButton * 6)
                    .background(Theme.current.surface.color, in: RoundedRectangle(cornerRadius: Radius.tile))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.tile))
            } else if let held {
                held.contextMenu { items }
            } else if onPhoto {
                Menu { items } label: { OnPhotoChip(systemImage: "ellipsis") }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("More")
            } else if bare {
                Menu { items } label: {
                    Image(systemName: "ellipsis")
                        .font(Typeface.body.weight(.semibold))
                        .foregroundStyle(Theme.current.textPrimary.color)
                        .fixedIcon()
                        .frame(width: Metric.headerButton, height: Metric.headerButton)
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .accessibilityLabel("More")
            } else {
                HeaderMenu("More", systemImage: "ellipsis") { items }
            }
        }
        .task(id: post.id) { if held == nil && !model.usesHomeSample { await model.checkEditing(post) } }
        .sheet(item: $remindDraft) { draft in RemindMeSheet(draft: draft) { remindDraft = nil } }
        .confirmationDialog("Block \(Handle.display(post.author))?", isPresented: $confirmingBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) {
                Task { if await model.blockAuthor(post.author) { onGone() } }
            }
        } message: {
            Text("Neither of you sees the other's posts or messages. They aren't told.")
        }
        .sheet(isPresented: $editing) { EditPostView(model: model, post: post) { editing = false } }
        .alert("Saved to Reader", isPresented: $confirmingReaderSave, presenting: savedReaderNote) { ref in
            Button("Open in Reader") { Task { await model.openInReader(ref) } }
            Button("Done", role: .cancel) {}
        }
        .sheet(isPresented: $reportingPost) {
            ReportSheet(model: model, username: post.author, post: post, comment: nil) { reportingPost = false }
        }
        .confirmationDialog(post.isArticle ? "Unpublish this article?" : "Delete this post?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button(post.isArticle ? "Unpublish" : "Delete for everyone", role: .destructive) {
                model.offerUndo(post, deleting: true)
                onGone()
            }
        } message: {
            Text(post.audience == .everyone
                 ? "It's removed from Totality's server. Anyone who already saw it may remember it."
                 : "It's removed from your encrypted room. People who already opened it keep what they saw.")
        }
        .addToTasksSheet($taskDraft, maker: model.taskMaker) { _ in model.notice = "Added to Tasks." }
    }

    enum Action: Hashable { case save, photos, reader, tasks, remind }

    static func actions(photos: Bool, reader: Bool, tasks: Bool) -> [Action] {
        var result: [Action] = [.save]
        if photos { result.append(.photos) }
        if reader { result.append(.reader) }
        if tasks { result.append(.tasks) }
        return result + [.remind]
    }

    @ViewBuilder private var items: some View {

        if post.isArticle, post.bluesky == nil {
            if let listen = model.onListenToArticle {
                Button("Listen", systemImage: "play.fill") { listen(post) }
            }
            if post.author == model.me {
                if let update = model.onUpdateArticle {
                    Button("Update", systemImage: "arrow.triangle.2.circlepath") { update(post) }
                }
                Button("Unpublish", systemImage: "xmark", role: .destructive) { confirmingDelete = true }
            } else if post.groupName != nil {
                Text("By \(Handle.display(post.author))")
            }
            Divider()
        }
        if post.bluesky != nil {
            BlueskyPostMenuItems(model: model, post: post)
        } else {
            ForEach(Self.actions(photos: expanded || (saver != nil && !copyable.isEmpty),
                                 reader: expanded || model.receiver != nil, tasks: expanded || model.taskMaker != nil), id: \.self) { action in
                switch action {
                case .save:
                    Button(post.saved ? "Unsave" : "Save", systemImage: post.saved ? "bookmark.fill" : "bookmark") {
                        Task { await model.toggleSaved(post) }
                    }
                case .photos:
                    let files = copyable
                    let done = !files.isEmpty && files.allSatisfy { model.photoCopyStates[post.id]?[$0.path] == .saved }
                    Button(done ? "Saved to Photos" : files.count <= 1 ? "Save photo to Photos" : "Save photos to Photos",
                           systemImage: "square.and.arrow.down") {
                        guard let saver else { return }
                        Task { for item in files { await model.savePhotoCopy(item, from: post, using: saver, report: true) } }
                    }
                    .disabled(done || files.contains { model.photoCopyStates[post.id]?[$0.path] == .saving })
                case .reader:
                    Button(model.isSavedToReader(post) ? "Open or Resave in Reader" : "Save to Reader", systemImage: "book") {
                        Task {
                            if let ref = await model.saveToReader(post), model.onOpenInReader != nil {
                                savedReaderNote = ref
                                confirmingReaderSave = true
                            }
                        }
                    }
                    .disabled(model.isSavingToReader(post))
                case .tasks:
                    Button("Add to Tasks", systemImage: "checklist") { taskDraft = model.taskDraft(post) }
                case .remind:
                    Button("Remind me", systemImage: "clock") { remindDraft = remindMe }
                }
            }
            if model.canEdit(post) {
                Button("Edit", systemImage: "square.and.pencil") { editing = true }
            }
            // Your own article says Unpublish, above.
            if post.author == model.me, !post.isArticle {
                Button("Delete post", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            } else {
                if post.audience == .everyone {
                    Button("Not interested", systemImage: "xmark") {
                        Task { await model.notInterested(post); onGone() }
                    }
                }
                if model.canBlock(post.author) {
                    Button("Mute \(post.displayName.split(separator: " ").first.map(String.init) ?? post.author)", systemImage: "bell.slash") {
                        Task { if await model.muteAuthor(post.author) { onGone() } }
                    }
                }
                Button("Report", systemImage: "flag", role: .destructive) { reportingPost = true }
                if model.canBlock(post.author) {
                    Button("Block", systemImage: "hand.raised", role: .destructive) { confirmingBlock = true }
                }
            }
        }
        if !expanded {
            AskTotalityMenuButton(context: AIAskContext(id: post.id.uuidString, module: .social))
        }
    }

    private var copyable: [PostMedia] {
        guard checkedPhoto, model.photoCopySourceIsCurrent(post) else { return [] }
        return (specificPhoto.map { [$0] } ?? post.photos).filter {
            post.allowsPhotoCopy($0, publicAccount: true) && model.photoCopyStates[post.id]?[$0.path] != .unavailable
        }
    }

    private var remindMe: RemindMeDraft {
        let words = MentionText.plain(post.title ?? post.body).trimmingCharacters(in: .whitespacesAndNewlines)
        return RemindMeDraft(
            target: NotificationTarget(module: .social, kind: "post", item: post.id.uuidString),
            title: words.isEmpty ? "Post" : String(words.prefix(80)),
            source: "Social · " + (post.groupName ?? post.authorName ?? "@" + post.author)
        )
    }
}

struct PostMenuLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack { configuration.title; Spacer(); configuration.icon }
    }
}

struct PostMenuButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Typeface.body)
            .foregroundStyle(configuration.role == .destructive ? Theme.current.danger.color : Theme.current.textPrimary.color)
            .padding(.horizontal, Space.s4)
            .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { Divider() }
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The bar that takes "Not interested" back.
struct SocialUndo: ViewModifier {
    let model: SocialModel

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let pending = model.postUndo {
                UndoBar(pending.deleting ? "Post deleted" : model.isWaitingPost(pending.post.id) ? "Waiting to post" : "Posted", until: pending.until, onUndo: {
                    Task { await model.finishPostUndo(pending.token, undo: true) }
                }, onDismiss: {
                    Task { await model.finishPostUndo(pending.token, undo: false) }
                })
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s2)
            }
            if model.setAside != nil {
                UndoBar("Post removed", onUndo: { model.undoNotInterested() })
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s2)
            }
        }
    }
}

/// A round button laid over a photo: a white icon on a soft dark chip, readable on any picture.
struct OnPhotoButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { OnPhotoChip(systemImage: systemImage) }
            .buttonStyle(SoftPress())
            .accessibilityLabel(title)
    }
}

struct OnPhotoChip: View {
    let systemImage: String

    var body: some View {
        PhotoChip {
            Image(systemName: systemImage)
                .font(Typeface.callout)
                .fixedIcon()
                .frame(width: Metric.headerButton - Space.s2 * 2, height: Metric.headerButton - Space.s1 * 2)
        }
    }
}
