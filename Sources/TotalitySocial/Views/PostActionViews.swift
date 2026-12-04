import SwiftUI
import TotalityCore
import TotalityUI

/// The small plain icons top right of a post, as on the approved share-to-chat canvas (2026-11-26): repost
/// with its count, save, and the ... menu. The same on the card and in the post's detail.
struct PostTopIcons: View {
    let model: SocialModel
    let post: SocialPost
    /// Runs after the post is gone, such as closing its detail after Delete.
    var onGone: () -> Void = {}

    var body: some View {
        HStack(spacing: Space.s1) {
            RepostControl(model: model, post: post)
                .font(Typeface.caption)
                .buttonStyle(SoftPress())
            PostSaveButton(model: model, post: post)
            PostMoreMenu(model: model, post: post, onGone: onGone)
        }
    }
}

private struct PostSaveButton: View {
    let model: SocialModel
    let post: SocialPost

    var body: some View {
        let theme = Theme.current
        Button { Task { await model.toggleSaved(post) } } label: {
            Image(systemName: post.saved ? "bookmark.fill" : "bookmark")
                .font(Typeface.callout)
                .foregroundStyle(post.saved ? theme.accent.color : theme.textSecondary.color)
                .frame(minWidth: Space.s6, minHeight: Space.s6)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(post.saved ? "Unsave" : "Save")
    }
}

/// Like, comments and share. On the feed card, save and repost sit with the other actions.
struct PostPlainActions: View {
    let model: SocialModel
    let post: SocialPost
    /// Pressing the comment icon: the card opens the post, and the post's own screen has nothing to open.
    var onComments: (() -> Void)?
    var inFeed = false
    @AppStorage(LikeCountsPreference.key) private var hideEverywhere = false

    var body: some View {
        Group {
            if inFeed {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s2) {
                        reactions
                        Spacer(minLength: Space.s2)
                        feedExtras
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        reactions
                        feedExtras
                    }
                }
            } else {
                HStack(spacing: Space.s5) {
                    reactions
                    Spacer(minLength: 0)
                }
            }
        }
        .font(inFeed ? Typeface.caption : Typeface.callout)
        .lineLimit(1)
        .buttonStyle(SoftPress())
    }

    private var reactions: some View {
        let theme = Theme.current
        let likeTitle = LikeText.count(post, hideEverywhere: hideEverywhere)
        let likeIcon = post.liked ? "heart.fill" : "heart"
        return HStack(spacing: inFeed ? Space.s3 : Space.s5) {
            Button { Task { await model.toggleLike(post) } } label: {
                Group {
                    if inFeed && !post.media.isEmpty {
                        Image(systemName: likeIcon).font(Typeface.callout)
                    } else {
                        Label(likeTitle, systemImage: likeIcon)
                    }
                }
                .foregroundStyle(post.liked ? theme.accent.color : theme.textSecondary.color)
                .frame(minHeight: Space.s6)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(post.liked ? "Unlike" : "Like")
            Button { onComments?() } label: {
                Label("\(post.comments)", systemImage: "bubble.right")
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(minHeight: Space.s6)
                    .contentShape(Rectangle())
            }
            .disabled(onComments == nil)
            .accessibilityLabel(post.comments == 1 ? "1 comment" : "\(post.comments) comments")
            if model.canShare(post) {
                Button { model.share(post) } label: {
                    Image(systemName: "paperplane")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(minWidth: Space.s6, minHeight: Space.s6)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Share to a chat")
            }
        }
    }

    private var feedExtras: some View {
        HStack(spacing: Space.s2) {
            RepostControl(model: model, post: post)
            PostSaveButton(model: model, post: post)
            if !post.media.isEmpty, !hideEverywhere, !post.likesHidden {
                Text(post.likes == 1 ? "1 like" : "\(post.likes) likes")
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .fixedSize()
            }
        }
    }
}

/// The ... menu on a post, with the sheets its items open. One menu for the card and the detail.
struct PostMoreMenu: View {
    let model: SocialModel
    let post: SocialPost
    var onGone: () -> Void = {}
    @State private var confirmingDelete = false
    @State private var reportingPost = false
    @State private var taskDraft: TaskDraft?
    @State private var savedReaderNote: ContentRef?
    @State private var confirmingReaderSave = false

    var body: some View {
        Menu {
            AskTotalityMenuButton(context: AIAskContext(
                id: post.id.uuidString,
                module: .social,
                title: post.headline,
                detail: "@\(post.author)",
                body: post.body,
                date: post.date
            ))
            if model.taskMaker != nil {
                Button("Add to Tasks", systemImage: "checklist") { taskDraft = model.taskDraft(post) }
            }
            if model.receiver != nil {
                Button(model.isSavedToReader(post) ? "Saved to Reader" : "Save to Reader", systemImage: "books.vertical") {
                    Task {
                        if let ref = await model.saveToReader(post), model.onOpenInReader != nil {
                            savedReaderNote = ref
                            confirmingReaderSave = true
                        }
                    }
                }
                .disabled(model.isSavingToReader(post) || model.isSavedToReader(post))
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
        } label: {
            Image(systemName: "ellipsis")
                .font(Typeface.callout)
                .foregroundStyle(Theme.current.textSecondary.color)
                .frame(minWidth: Space.s6, minHeight: Space.s6)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel("More")
        .alert("Saved to Reader", isPresented: $confirmingReaderSave, presenting: savedReaderNote) { ref in
            Button("Open in Reader") { model.onOpenInReader?(ref) }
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
}
