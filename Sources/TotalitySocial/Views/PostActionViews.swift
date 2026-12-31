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
    var onGone: () -> Void = {}
    @State private var confirmingDelete = false
    @State private var reportingPost = false
    @State private var editing = false
    @State private var taskDraft: TaskDraft?
    @State private var savedReaderNote: ContentRef?
    @State private var confirmingReaderSave = false

    var body: some View {
        Group {
            if onPhoto {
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
        .task(id: post.id) { await model.checkEditing(post) }
        .sheet(isPresented: $editing) { EditPostView(model: model, post: post) { editing = false } }
        .alert("Saved to Reader", isPresented: $confirmingReaderSave, presenting: savedReaderNote) { ref in
            Button("Open in Reader") { Task { await model.openInReader(ref) } }
            Button("Done", role: .cancel) {}
        }
        .sheet(isPresented: $reportingPost) {
            ReportSheet(model: model, username: post.author, post: post, comment: nil) { reportingPost = false }
        }
        .confirmationDialog("Delete this post?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete for everyone", role: .destructive) {
                Task { await model.delete(post); onGone() }
            }
        } message: {
            Text(post.audience == .everyone
                 ? "It's removed from Totality's server. Anyone who already saw it may remember it."
                 : "It's removed from your encrypted room. People who already opened it keep what they saw.")
        }
        .addToTasksSheet($taskDraft, maker: model.taskMaker) { _ in model.notice = "Added to Tasks." }
    }

    @ViewBuilder private var items: some View {
        AskTotalityMenuButton(context: AIAskContext(
            id: post.id.uuidString, module: .social
        ))
        if post.bluesky != nil {
            BlueskyPostMenuItems(model: model, post: post)
        } else {
            if model.taskMaker != nil {
                Button("Add to Tasks", systemImage: "checklist") { taskDraft = model.taskDraft(post) }
            }
            if model.receiver != nil {
                Button(model.isSavedToReader(post) ? "Open or Resave in Reader" : "Save to Reader", systemImage: "books.vertical") {
                    Task {
                        if let ref = await model.saveToReader(post), model.onOpenInReader != nil {
                            savedReaderNote = ref
                            confirmingReaderSave = true
                        }
                    }
                }
                .disabled(model.isSavingToReader(post))
            }
            if model.canEdit(post) {
                Button("Edit", systemImage: "square.and.pencil") { editing = true }
            }
            if post.author == model.me {
                Button("Delete post", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            } else {
                if post.audience == .everyone {
                    Button("Not interested", systemImage: "hand.thumbsdown") {
                        Task { await model.notInterested(post); onGone() }
                    }
                }
                Button("Report post", systemImage: "flag") { reportingPost = true }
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
