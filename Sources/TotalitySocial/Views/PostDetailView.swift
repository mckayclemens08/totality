import SwiftUI
import TotalityCore
import TotalityUI

/// One post, opened: the whole text, its tags, why For You showed it, likes, and the comments with replies.
struct PostDetailView: View {
    let model: SocialModel
    let id: UUID
    let open: (SocialHomeView.Route) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var comments: [SocialComment] = []
    @State private var commentsProblem: String?
    @State private var draft = ""
    @State private var replyingTo: SocialComment?
    @State private var sending = false
    @State private var reporting: SocialComment?
    /// The author's settings that matter here: whether you may comment.
    @State private var authorProfile: SocialProfile?

    var body: some View {
        let theme = Theme.current
        Group {
            if let post = model.post(id) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        if post.isArticle {
                            article(post)
                        } else {
                            author(post)
                            if !post.media.isEmpty { PostMediaView(model: model, post: post) }
                            VStack(alignment: .leading, spacing: Space.s3) {
                                if let title = post.title { Text(title).font(Typeface.title).foregroundStyle(theme.textPrimary.color) }
                                if !post.body.isEmpty {
                                    Text(PostTags.linked(post.body)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                        .tint(theme.accent.color).textSelection(.enabled)
                                }
                                postNotes(post)
                            }
                            .itemCard()
                            .likesOnDoubleTap { Task { await model.like(post) } }
                        }
                        actions(post)
                        commentList
                    }
                    .frame(maxWidth: post.isArticle ? 660 : .infinity)
                    .padding(post.isArticle ? Space.s5 : Space.s4)
                    .frame(maxWidth: .infinity)
                }
                .safeAreaInset(edge: .bottom) {
                    if post.audience == .everyone, let authorProfile, !authorProfile.canComment, post.author != model.me {
                        Text("\(post.displayName) has turned comments off for you.")
                            .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                            .frame(maxWidth: .infinity).padding(Space.s3)
                    } else {
                        commentBox(post)
                    }
                }
                .task(id: post.comments) { await loadComments(post) }
                .task { if post.audience == .everyone { authorProfile = try? await model.profile(post.author) } }
                .sheet(item: $reporting) { comment in
                    ReportSheet(model: model, username: comment.author, post: post, comment: comment) { reporting = nil }
                }
            } else {
                EmptyFeed(systemImage: "questionmark.circle", title: "This post isn't here any more", detail: "Its author may have deleted it.")
                    .task { await model.fetchPost(id) }
            }
        }
        .background(theme.bg.color.ignoresSafeArea())
        // The post screen shows its own notice, so "Saved to the Reader." appears where it was asked for.
        .noticeBanner(Binding(get: { model.notice }, set: { model.notice = $0 }))
    }

    private func article(_ post: SocialPost) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s5) {
            HStack(spacing: Space.s3) {
                HeaderButton("Back", systemImage: "chevron.left") { dismiss() }
                Spacer(minLength: 0)
                postControls(post)
            }
            ArticleHeading(title: post.headline, subtitle: post.articleSubtitle)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s3) {
                    authorLink(post, forArticle: true)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    articleListen(post)
                }
                VStack(alignment: .leading, spacing: Space.s3) {
                    authorLink(post, forArticle: true)
                    articleListen(post)
                }
            }
            if !post.media.isEmpty {
                PostMediaView(model: model, post: post, photoHeight: 190)
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.md)
                            .strokeBorder(theme.textPrimary.color.opacity(0.16), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
            }
            VStack(alignment: .leading, spacing: Space.s4) {
                ArticleMarkdown(post.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .tint(theme.accent.color)
                postNotes(post)
            }
            .likesOnDoubleTap { Task { await model.like(post) } }
        }
    }

    @ViewBuilder
    private func articleListen(_ post: SocialPost) -> some View {
        if let listen = model.onListenToArticle {
            Button { listen(post) } label: {
                Label("Listen", systemImage: "headphones")
                    .font(Typeface.callout.weight(.semibold))
                    .padding(.horizontal, Space.s3)
                    .frame(minHeight: 44)
                    .foregroundStyle(Theme.current.accent.color)
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.sm)
                            .strokeBorder(Theme.current.accent.color.opacity(0.7), lineWidth: 1)
                    }
            }
            .buttonStyle(SoftPress())
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func postNotes(_ post: SocialPost) -> some View {
        let theme = Theme.current
        let extra = PostTags.notInText(post.tags, text: (post.title ?? "") + " " + post.body)
        if !extra.isEmpty {
            Text(PostTags.linked(extra.map { "#" + $0 }.joined(separator: " "))).font(Typeface.callout)
                .tint(theme.accent.color)
        }
        if post.edited { Text("Edited").font(Typeface.micro).foregroundStyle(theme.textSecondary.color) }
        if let reason = post.reason {
            Text("Why am I seeing this? \(reason)").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
        }
    }

    private func author(_ post: SocialPost) -> some View {
        HStack(spacing: Space.s3) {
            HeaderButton("Back", systemImage: "chevron.left") { dismiss() }
            authorLink(post, forArticle: false)
            Spacer(minLength: 0)
            postControls(post)
        }
    }

    private func authorLink(_ post: SocialPost, forArticle: Bool) -> some View {
        let theme = Theme.current
        return Button { open(.profile(post.author)) } label: {
            HStack(spacing: Space.s3) {
                PersonFace(photo: model.photos[post.author], name: post.displayName, diameter: forArticle ? 44 : Space.s6 + Space.s1)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(post.displayName).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                    if forArticle {
                        Text("\(post.date, format: .dateTime.month(.abbreviated).day()) · \(post.readingMinutes) min read")
                            .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    } else {
                        Text("\(Handle.display(post.author)) · \(post.date.formatted(.relative(presentation: .numeric)))")
                            .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                }
                .multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(SoftPress())
    }

    @ViewBuilder
    private func postControls(_ post: SocialPost) -> some View {
        AskTotalityButton(context: AIAskContext(
            id: post.id.uuidString, module: .social,
            title: String(post.headline.prefix(120)),
            detail: post.displayName,
            body: String(post.body.prefix(1_400)),
            date: post.date
        ))
        PostTopIcons(model: model, post: post) { dismiss() }
    }

    private func actions(_ post: SocialPost) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            PostPlainActions(model: model, post: post)
            if post.isArticle, post.audience == .everyone, post.author != model.me {
                ArticleSubscribeButton(model: model, handle: post.author)
            }
            if let url = post.publicArticleURL {
                ShareLink(item: url) { Label("Share public article", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered)
            }
            Label(post.audience.label, systemImage: post.audience.systemImage)
                .font(Typeface.caption)
                .foregroundStyle(post.audience.isEncrypted ? theme.success.color : theme.textSecondary.color)
        }
    }

    @ViewBuilder
    private var commentList: some View {
        let theme = Theme.current
        if let commentsProblem {
            Text(commentsProblem).font(Typeface.caption).foregroundStyle(theme.danger.color)
        }
        ForEach(comments) { comment in
            HStack(alignment: .top, spacing: Space.s3) {
                PersonFace(photo: model.photos[comment.author], name: comment.authorName ?? comment.author, diameter: Space.s5 + Space.s1)
                VStack(alignment: .leading, spacing: Space.s1) {
                    (Text(comment.author).bold() + Text("  " + comment.body))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    HStack(spacing: Space.s3) {
                        Text(comment.date.formatted(.relative(presentation: .numeric)))
                        if comment.parent == nil {
                            Button("Reply") { replyingTo = comment }.foregroundStyle(theme.accent.color)
                        }
                        if comment.author != model.me {
                            Button("Report") { reporting = comment }
                        }
                    }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(.leading, comment.parent == nil ? 0 : Space.s6)
        }
    }

    private func commentBox(_ post: SocialPost) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            if let replyingTo {
                HStack {
                    Text("Replying to \(Handle.display(replyingTo.author))").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    Button("Cancel") { self.replyingTo = nil }.font(Typeface.caption)
                }
            }
            HStack(spacing: Space.s2) {
                TextField("Add a comment", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .raisedField()
                Button {
                    Task {
                        sending = true
                        if await model.comment(draft, on: post, replyingTo: replyingTo?.id) {
                            draft = ""
                            replyingTo = nil
                        }
                        sending = false
                    }
                } label: {
                    Text("Post").font(Typeface.callout).foregroundStyle(theme.accentOn.color)
                        .padding(.horizontal, Space.s4).frame(minHeight: Metric.headerButton)
                        .background(Capsule().fill(theme.accent.color))
                }
                .buttonStyle(SoftPress())
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
            }
        }
        .padding(Space.s3)
        .background(theme.bg.color)
    }

    private func loadComments(_ post: SocialPost) async {
        do {
            comments = try await model.comments(on: post)
            commentsProblem = nil
        } catch {
            commentsProblem = "Comments didn't load. Pull down on the feed and try again."
        }
    }
}

/// A like count as it should show: a number, or just "Like" when it's hidden by the author or on this phone.
enum LikeText {
    static func count(_ post: SocialPost, hideEverywhere: Bool) -> String {
        if hideEverywhere || post.likesHidden { return post.liked ? "Liked" : "Like" }
        return "\(post.likes)"
    }
}
