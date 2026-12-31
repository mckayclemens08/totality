import SwiftUI
import TotalityCore
import TotalityUI

/// One post, opened: the whole text, its tags, why For You showed it, likes, and the comments with replies.
struct PostDetailView: View {
    let model: SocialModel
    let id: UUID
    let open: (SocialHomeView.Route) -> Void
    var loadedOnly = false
    var shared: SharedContentLink.Shared? = nil
    var sharedRevision: @MainActor () -> [UUID]? = { [] }
    var publicLinkOnly = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadedShared: SharedLoad?
    @State private var sharedLoadFailed = false
    @State private var sharedAttempt = 0

    private struct SharedLoad: Equatable {
        let revision: [UUID]
        let active: Bool
        let attempt: Int
    }
    @Environment(\.dismiss) private var dismiss
    @State private var comments: [SocialComment] = []
    @State private var commentsProblem: String?
    @State private var draft = ""
    @FocusState private var commenting: Bool
    @State private var replyingTo: SocialComment?
    @State private var sending = false
    @State private var reporting: SocialComment?
    @State private var deleting: SocialComment?
    /// The author's settings that matter here: whether you may comment.
    @State private var authorProfile: SocialProfile?
    @State private var showingComments = false
    @State private var captionOpen = false
    @State private var showingVersions = false

    var body: some View {
        let revision = shared == nil ? [] : sharedRevision()
        let load = SharedLoad(revision: revision ?? [], active: revision != nil && scenePhase == .active, attempt: sharedAttempt)
        let sharedIsReady = load.active && loadedShared == load
        let sharedPost = model.openedSharedPost.flatMap { $0.id == id ? $0 : nil }
        let localPost = loadedOnly ? model.searchablePost(id) : model.postForDetail(id)
        let post = shared == nil ? localPost : (sharedIsReady ? sharedPost : nil)
        Group {
            if let post, Self.fillsScreen(post) {
                fullScreen(post)
            } else {
                page(post, sharedIsReady: sharedIsReady)
                    .pageHeader(onBack: nil) {
                        PageBar(onBack: { dismiss() }) {
                            PageBarTitle(post?.isArticle == true ? "Article" : "Post")
                        } trailing: {
                            if let post {
                                AskTotalityButton(context: AIAskContext(id: post.id.uuidString, module: .social))
                                PostMoreMenu(model: model, post: post) { dismiss() }
                            }
                        }
                    }
            }
        }
        .task(id: load) {
            guard let shared else { return }
            model.openedSharedPost = nil
            loadedShared = nil
            comments = []
            guard load.active else { return }
            let found: SocialPost?
            var failed = false
            let staged = model.stagedSharedPost
            model.stagedSharedPost = nil
            if !publicLinkOnly, let staged, staged.post.id == shared.ref.id, staged.revision == load.revision {
                found = staged.post
            } else {
                do {
                    if publicLinkOnly {
                        found = try await model.resolvePublicPostLink(id)
                    } else {
                        found = try await model.resolveSharedPost(shared.ref, author: shared.author)
                    }
                } catch SocialError.signedOut {
                    found = nil
                } catch {
                    found = nil
                    failed = true
                }
            }
            guard !Task.isCancelled, load.revision == sharedRevision() else { return }
            model.openedSharedPost = found
            sharedLoadFailed = failed
            loadedShared = load
        }
        .onDisappear {
            guard shared != nil else { return }
            if model.openedSharedPost?.id == id { model.openedSharedPost = nil }
            loadedShared = nil
        }
        .background(Backdrop().ignoresSafeArea())
        .sheet(isPresented: $showingVersions) {
            if let post { PostVersionsView(model: model, post: post) { showingVersions = false } }
        }
        // The post screen shows its own notice, so "Saved to the Reader." appears where it was asked for.
        .noticeBanner(Binding(get: { model.notice }, set: { model.notice = $0 }))
    }

    /// A post of words, sound or an article, or what's shown while there's none.
    @ViewBuilder
    private func page(_ post: SocialPost?, sharedIsReady: Bool) -> some View {
        let theme = Theme.current
        if let post {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        if post.isArticle {
                            article(post)
                        } else {
                            authorLink(post, forArticle: false)
                            if !post.media.isEmpty { PostMediaView(model: model, post: post) }
                            VStack(alignment: .leading, spacing: Space.s3) {
                                if let title = post.title { Text(title).font(Typeface.title).foregroundStyle(theme.textPrimary.color) }
                                if !post.body.isEmpty {
                                    Text(linked(post.body, in: post)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                        .tint(theme.accent.color).textSelection(.enabled)
                                }
                                postNotes(post)
                            }
                            .itemCard()
                            .likesOnDoubleTap { Task { await model.like(post) } }
                        }
                        actions(post)
                        commentList(post)
                    }
                    .frame(maxWidth: post.isArticle ? 660 : .infinity)
                    .padding(post.isArticle ? Space.s5 : Space.s4)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: comments, initial: true) { _, loaded in
                    guard let target = model.requestedComment, loaded.contains(where: { $0.id == target }) else { return }
                    withMotion(Motion.smooth) { proxy.scrollTo(target, anchor: .center) }
                    model.requestedComment = nil
                }
            }
            .topScrollFade()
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
            .task(id: model.returnedComments[post.id]) { if draft.isEmpty, let kept = await model.takeReturnedComment(post.id) { draft = kept } }
            .task { if post.audience == .everyone, post.bluesky == nil { authorProfile = try? await model.profile(post.author) } }
            .confirmationDialog("Delete this comment?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { comment in
                Button("Delete for everyone", role: .destructive) {
                    Task { if let left = await model.deleteComment(comment, on: post, from: comments) { comments = left } }
                }
            } message: { _ in
                Text("People who already saw it may remember it.")
            }
            .sheet(item: $reporting) { comment in
                ReportSheet(model: model, username: comment.author, post: post, comment: comment) { reporting = nil }
            }
        } else {
            VStack(spacing: 0) {
                if shared != nil, !sharedIsReady {
                    ProgressView()
                } else if shared != nil, sharedLoadFailed {
                    ProblemView(systemImage: "exclamationmark.circle", title: "Couldn't load this post", detail: "Check your connection.") {
                        sharedAttempt += 1
                    }
                } else {
                    EmptyFeed(systemImage: "questionmark.circle", title: "This post isn't here any more", detail: "Its author may have deleted it.")
                        .task { if shared == nil && !loadedOnly { await model.fetchPost(id) } }
                }
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private func article(_ post: SocialPost) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s5) {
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
            HeaderPill("Listen", systemImage: "headphones") { listen(post) }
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
        if post.edited { editedMark(theme.textSecondary.color) }
        if let reason = post.reason {
            Text("Why am I seeing this? \(reason)").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
        }
    }

    private func editedMark(_ ink: Color) -> some View {
        Button("Edited") { showingVersions = true }
            .font(Typeface.caption)
            .foregroundStyle(ink)
            .buttonStyle(TextPress())
            .accessibilityHint("Shows earlier versions")
    }

    private func authorLink(_ post: SocialPost, forArticle: Bool) -> some View {
        let theme = Theme.current
        return Button { open(.profile(post.author)) } label: {
            HStack(spacing: Space.s3) {
                if let group = post.groupName {
                    GroupFace(group)
                } else {
                    PersonFace(photo: model.photos[post.author], name: post.displayName, diameter: forArticle ? 44 : Space.s6 + Space.s1)
                }
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(post.groupName ?? post.displayName).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                    if forArticle, post.groupName != nil {
                        Text("by \(Handle.display(post.author)) · \(post.date, format: .dateTime.month(.abbreviated).day()) · \(post.readingMinutes) min")
                            .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    } else if forArticle {
                        Text("\(post.date, format: .dateTime.month(.abbreviated).day()) · \(post.readingMinutes) min read")
                            .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    } else {
                        Text(Handle.display(post.bluesky?.handle ?? post.author))
                            .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                }
                .multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(SoftPress())
    }

    private func actions(_ post: SocialPost) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            PostFooter(model: model, post: post, showsAuthor: false, showsGroup: false, showsAudience: false, onAuthor: { open(.profile(post.author)) }, onComments: {})
            if post.isArticle, post.audience == .everyone, post.author != model.me {
                ArticleSubscribeButton(model: model, handle: post.author)
            }
            if let url = post.publicArticleURL {
                HeaderMenu("Share", systemImage: "square.and.arrow.up") { ShareMenuItems(link: url) }
            }
            if post.bluesky != nil {
                // Literally true (non-negotiable 5): it's a public post on Bluesky, not on Totality.
                Label("From Bluesky: public on Bluesky, not posted on Totality", systemImage: "cloud")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                Label(post.audience.label, systemImage: post.audience.systemImage)
                    .font(Typeface.caption)
                    .foregroundStyle(post.audience.isEncrypted ? theme.success.color : theme.textSecondary.color)
            }
        }
    }

    @ViewBuilder
    private func commentList(_ post: SocialPost) -> some View {
        let theme = Theme.current
        if let commentsProblem {
            Text(commentsProblem).font(Typeface.caption).foregroundStyle(theme.danger.color)
        }
        ForEach(model.waitingComments(on: post.id)) { item in
            HStack(alignment: .top, spacing: Space.s3) {
                PersonFace(photo: model.photos[model.me ?? ""], name: model.me ?? "", diameter: Space.s5 + Space.s1)
                VStack(alignment: .leading, spacing: Space.s1) {
                    (Text(model.me ?? "").bold() + Text("  " + item.body))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    WaitingMark()
                }
            }
            .padding(.leading, item.parent == nil ? 0 : Space.s6)
        }
        ForEach(comments) { comment in
            let isRequested = model.requestedComment == comment.id
            HStack(alignment: .top, spacing: Space.s3) {
                PersonFace(photo: model.photos[comment.author], name: comment.authorName ?? comment.author, diameter: Space.s5 + Space.s1)
                VStack(alignment: .leading, spacing: Space.s1) {
                    (Text(comment.author).bold() + Text(linked("  " + comment.body, in: post, tags: false)))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    HStack(spacing: Space.s3) {
                        Text(comment.date.ago(.numeric))
                        if comment.parent == nil {
                            Button("Reply") { replyingTo = comment }.foregroundStyle(theme.accent.color)
                        }
                        if comment.author != model.me {
                            Button("Report") { reporting = comment }
                        }
                        if model.canDelete(comment, on: post) {
                            Button("Delete") { deleting = comment }
                        }
                    }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(.leading, comment.parent == nil ? 0 : Space.s6)
            .padding(.vertical, isRequested ? Space.s1 : 0)
            .selectionWash(isRequested, in: RoundedRectangle(cornerRadius: Radius.sm))
            .id(comment.id)
        }
    }

    /// A Bluesky post's names are Bluesky's, not people here.
    private func linked(_ words: String, in post: SocialPost?, tags: Bool = true) -> AttributedString {
        let text = tags ? PostTags.linked(words) : AttributedString(words)
        return (post?.bluesky == nil ? text.linkingPeople() : text).linkingAddresses(webOnly: true)
    }

    private func commentBox(_ post: SocialPost) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            if model.isWaiting(post.id) { WaitingMark() }
            if let replyingTo {
                HStack(spacing: Space.s2) {
                    Text("Replying to \(Handle.display(replyingTo.author))").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    Button("Cancel") { self.replyingTo = nil }.font(Typeface.caption)
                }
            }
            let isEmpty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            MentionEditor(text: $draft, active: commenting && post.bluesky == nil, peopleOnly: true) { words in
                HStack(spacing: Space.s2) {
                    TextField("Comment", text: words, prompt: .prompt("Comment"), axis: .vertical)
                        .lineLimit(1...4)
                        .raisedField()
                        .focused($commenting)
                    Button {
                        let parent = replyingTo
                        let text = draft
                        Task {
                            sending = true
                            let posted: Bool
                            if post.bluesky != nil {
                                posted = await model.replyOnBluesky(text, to: post, parent: parent)
                            } else {
                                posted = await model.comment(text, on: post, replyingTo: parent?.id, mayWait: true)
                            }
                            if posted {
                                draft = ""
                                replyingTo = nil
                            }
                            sending = false
                        }
                    } label: {
                        Text("Send").font(Typeface.callout).foregroundStyle(isEmpty ? theme.textTertiary.color : theme.accentOn.color)
                            .padding(.horizontal, Space.s4).frame(minHeight: Space.s7)
                            .background { if !isEmpty { Capsule().fill(theme.accent.color) } }
                            .neumorphic(.subtle, in: Capsule())
                    }
                    .buttonStyle(SoftPress())
                    .disabled(isEmpty || sending)
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .background(Backdrop())
    }

    /// Photos and videos open full screen; words, audio and articles open as a page.
    static func fillsScreen(_ post: SocialPost) -> Bool {
        !post.isArticle && (post.video != nil || !post.photos.isEmpty)
    }

    /// A photo or video filling the screen, with the caption, who posted it and the actions over its foot,
    /// and the comments in a sheet (approved redesign, 2026-12-05).
    private func fullScreen(_ post: SocialPost) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                PhotoOverlay.backdrop.color
                Group {
                    if let video = post.video {
                        VideoCard(model: model, item: video, cover: post.photos.first, height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
                            .likesOnDoubleTap { Task { await model.like(post) } }
                    } else {
                        TileMedia(model: model, post: post, dotsInset: Space.s8 * 3, allowsPhotoActions: true,
                                  fitPhotos: post.bluesky != nil)
                    }
                }
                // Keep the media within the screen so the caption and controls stay aligned.
                .frame(width: geo.size.width, height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
                .clipped()
                VStack(alignment: .leading, spacing: Space.s4) {
                    caption(post, maxHeight: geo.size.height * 0.4)
                    if post.edited { editedMark(PhotoOverlay.secondaryInk.color) }
                    PostFooter(model: model, post: post, onPhoto: true,
                               onAuthor: { open(.profile(post.author)) }, onComments: { showingComments = true })
                    Button { showingComments = true } label: {
                        Text(post.comments == 0 ? "Add a comment" : post.comments == 1 ? "View 1 comment" : "View all \(post.comments) comments")
                            .font(Typeface.caption)
                            .foregroundStyle(PhotoOverlay.secondaryInk.color)
                            .frame(minHeight: Space.s6)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s8 + Space.s5)
                .padding(.bottom, geo.safeAreaInsets.bottom + Space.s3)
                .background {
                    LinearGradient(colors: [.clear, PhotoOverlay.bottomFade.color.opacity(0.3), PhotoOverlay.bottomFade.color.opacity(1.25)],
                                   startPoint: .top, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                HStack(spacing: Space.s2) {
                    OnPhotoButton(title: "Back", systemImage: "chevron.left") { dismiss() }
                    Spacer()
                    PostMoreMenu(model: model, post: post, onPhoto: true) { dismiss() }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            }
        }
        .hidesNavigationBar()
        .task(id: post.comments) { await loadComments(post) }
        .task(id: model.returnedComments[post.id]) { if draft.isEmpty, let kept = await model.takeReturnedComment(post.id) { draft = kept } }
        .task { if post.audience == .everyone, post.bluesky == nil { authorProfile = try? await model.profile(post.author) } }
        .sheet(isPresented: $showingComments) { commentsSheet(post) }
        .onChange(of: comments, initial: true) { _, loaded in
            guard let target = model.requestedComment, loaded.contains(where: { $0.id == target }) else { return }
            if Self.fillsScreen(post) { showingComments = true }
        }
        .sheet(item: $reporting) { comment in
            ReportSheet(model: model, username: comment.author, post: post, comment: comment) { reporting = nil }
        }
    }

    /// The caption over the photo: three lines, then "more" opens the rest, which scrolls in the lower part
    /// of the screen so the photo always shows (owner, 2026-12-05).
    @ViewBuilder
    private func caption(_ post: SocialPost, maxHeight: CGFloat) -> some View {
        let text = [post.title, post.body].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        if !text.isEmpty {
            let long = text.count > 120 || text.filter { $0 == "\n" }.count >= 2
            Group {
                if captionOpen {
                    ScrollView {
                        Text(linked(text, in: post)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: maxHeight)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(linked(text, in: post)).lineLimit(3)
                }
            }
            .font(Typeface.tileRow)
            .foregroundStyle(PhotoOverlay.ink.color)
            .tint(PhotoOverlay.ink.color)
            .shadow(color: PhotoOverlay.textShadow.color, radius: 2, y: 1)
            if long {
                Button(captionOpen ? "less" : "more") { withMotion(Motion.snappy) { captionOpen.toggle() } }
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(PhotoOverlay.secondaryInk.color)
                    .buttonStyle(TextPress())
                    .padding(.top, -Space.s3)
            }
        }
    }

    private func commentsSheet(_ post: SocialPost) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text("Comments").font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text("\(post.comments)").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                Spacer()
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s5)
            .padding(.bottom, Space.s3)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        if comments.isEmpty && commentsProblem == nil {
                            Text("No comments yet.").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                        }
                        commentList(post)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s4)
                }
                .onChange(of: comments, initial: true) { _, loaded in
                    guard let target = model.requestedComment, loaded.contains(where: { $0.id == target }) else { return }
                    withMotion(Motion.smooth) { proxy.scrollTo(target, anchor: .center) }
                    model.requestedComment = nil
                }
            }
            if post.audience == .everyone, let authorProfile, !authorProfile.canComment, post.author != model.me {
                Text("\(post.displayName) has turned comments off for you.")
                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity).padding(Space.s3)
            } else {
                commentBox(post)
            }
        }
        .background(Backdrop().ignoresSafeArea())
        .halfSheet()
    }

    private func loadComments(_ post: SocialPost) async {
        do {
            let loaded = try await model.comments(on: post)
            comments = loaded
            model.setCachedComments(loaded, for: post.id)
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
        return post.bluesky == nil ? String(post.likes) : BlueskyAPI.compactCount(post.likes)
    }
}
