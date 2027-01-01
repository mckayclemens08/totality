import SwiftUI
import TotalityCore
import TotalityUI

/// One post, opened: the whole text, its tags, why For You showed it, likes, and the comments with replies.
struct PostDetailView: View {
    let model: SocialModel
    let id: UUID
    /// Goes back one page. The system's own dismiss does nothing for a post that opened with Social, as a
    /// tap on Home's tile does.
    let onBack: () -> Void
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
    /// Leaves once, however many things say the post is gone.
    @State private var left = false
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
    /// Tells the app this post is on screen, so its bottom bar makes way for the comment field.
    @State private var screen = UUID()
    @AppStorage(LikeCountsPreference.key) private var hideEverywhere = false

    private func leave() {
        guard !left else { return }
        left = true
        onBack()
    }

    var body: some View {
        let revision = shared == nil ? [] : sharedRevision()
        let load = SharedLoad(revision: revision ?? [], active: revision != nil && scenePhase == .active, attempt: sharedAttempt)
        let sharedIsReady = load.active && loadedShared == load
        let sharedPost = model.openedSharedPost.flatMap { $0.id == id ? $0 : nil }
        let localPost = loadedOnly ? model.searchablePost(id) : model.postForDetail(id)
        let post = shared == nil ? localPost : (sharedIsReady ? sharedPost : nil)
        Group {
            if let post, Self.opensFullScreen(post) {
                fullScreen(post)
            } else {
                page(post, sharedIsReady: sharedIsReady)
                    .pageHeader(onBack: nil) {
                        PageBar(onBack: { leave() }) {
                            PageBarTitle(post?.isArticle == true ? "" : "Post")
                        } trailing: {
                            if let post {
                                if let url = post.publicArticleURL {
                                    HeaderMenu("Share", systemImage: "square.and.arrow.up") { ShareMenuItems(link: url) }
                                }
                                PostMoreMenu(model: model, post: post, onGone: { leave() })
                            }
                        }
                    }
            }
        }
        .onChange(of: model.deletedPostIDs.contains(id)) { _, gone in if gone { leave() } }
        .onChange(of: model.isWaitingPost(id)) { wasWaiting, waiting in
            if wasWaiting && !waiting && model.post(id) == nil { leave() }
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
        .onAppear { model.openPostScreens.insert(screen) }
        .onDisappear { model.openPostScreens.remove(screen) }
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
                            actions(post)
                            commentList(post)
                        } else {
                            openedCard(post)
                                .modifier(PostHold(model: model, post: post, onGone: { leave() }))
                            if sending || !comments.isEmpty || !model.waitingComments(on: post.id).isEmpty || commentsProblem != nil {
                                VStack(alignment: .leading, spacing: Space.s3) { commentList(post) }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .itemCard()
                            }
                        }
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
            .task(id: model.askReply?.text) {
                guard let asked = model.askReply, asked.post == post.id else { return }
                model.askReply = nil
                draft = draft.isEmpty ? asked.text : draft + "\n" + asked.text
                commenting = true
            }
            .task(id: model.returnedComments[post.id]) { if draft.isEmpty, let kept = await model.takeReturnedComment(post.id) { draft = kept } }
            .task { if !model.usesHomeSample, post.audience == .everyone, post.bluesky == nil { authorProfile = try? await model.profile(post.author) } }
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

    /// One post as one card (mockup "Post"): who and More, the words, the pictures in the page, then the actions.
    private func openedCard(_ post: SocialPost) -> some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                authorLink(post, forArticle: false)
                Spacer(minLength: 0)
                PostMoreMenu(model: model, post: post, bare: true, onGone: { leave() })
            }
            .padding(.leading, Space.s4)
            .padding(.trailing, Space.s2)
            .padding(.top, Space.s4)
            VStack(alignment: .leading, spacing: Space.s2) {
                if let title = post.title { Text(title).font(Typeface.title).foregroundStyle(theme.textPrimary.color) }
                HStack(alignment: .lastTextBaseline, spacing: Space.s1) {
                    if !post.body.isEmpty {
                        Text(linked(post.body, in: post)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                            .tint(theme.accent.color).textSelection(.enabled)
                    }
                    if post.edited { editedMark(theme.textSecondary.color) }
                }
                postNotes(post, showsEdited: false)
            }
            .padding(.horizontal, Space.s4)
            .likesOnDoubleTap { Task { await model.like(post) } }
            if !post.photos.isEmpty {
                Color.clear
                    .aspectRatio(PostTile.shape(of: post.photos.first), contentMode: .fit)
                    .overlay { TileMedia(model: model, post: post, allowsPhotoActions: Self.fillsScreen(post), fitPhotos: post.bluesky != nil) }
                    .clipShape(Rectangle())
            } else if let audio = post.audio {
                AudioCard(model: model, item: audio).padding(.horizontal, Space.s4)
            }
            PostActions(model: model, post: post, onCard: true, hideLikes: hideEverywhere || post.likesHidden,
                        countsReposts: true, onComments: { commenting = true })
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s2)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            // What has to be said about where it's kept and who sees it.
            if post.bluesky != nil || (post.audience.isEncrypted && post.room != nil) {
                Label(post.bluesky != nil ? "From Bluesky: public on Bluesky, not posted on Totality" : post.audience.label,
                      systemImage: post.bluesky != nil ? "cloud" : post.audience.systemImage)
                    .font(Typeface.caption)
                    .foregroundStyle(post.bluesky != nil ? theme.textSecondary.color : theme.success.color)
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(shape)
        .neumorphic(.raised, in: shape)
    }

    private func article(_ post: SocialPost) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s5) {
            if !post.media.isEmpty {
                PostMediaView(model: model, post: post, photoHeight: Space.s8 * 3)
            }
            ArticleHeading(title: post.headline, subtitle: post.articleSubtitle)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s3) {
                    authorLink(post, forArticle: true)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    articleFollow(post)
                }
                VStack(alignment: .leading, spacing: Space.s3) {
                    authorLink(post, forArticle: true)
                    articleFollow(post)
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
    private func articleFollow(_ post: SocialPost) -> some View {
        if post.isArticle, post.audience == .everyone, post.author != model.me {
            ArticleFollowMenu(model: model, handle: post.author)
        }
    }

    @ViewBuilder
    private func postNotes(_ post: SocialPost, showsEdited: Bool = true) -> some View {
        let theme = Theme.current
        let extra = PostTags.notInText(post.tags, text: (post.title ?? "") + " " + post.body)
        if !extra.isEmpty {
            Text(PostTags.linked(extra.map { "#" + $0 }.joined(separator: " "))).font(Typeface.callout)
                .tint(theme.accent.color)
        }
        if showsEdited, post.edited { editedMark(theme.textSecondary.color) }
        if let reason = post.reason {
            Text("Why am I seeing this? \(reason)").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
        }
    }

    private func editedMark(_ ink: Color) -> some View {
        PostHistoryButton(inline: true, ink: ink) { showingVersions = true }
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
                        // Who wrote it is in More, and the byline still opens their profile.
                        Text("\(post.date, format: .dateTime.month(.wide).day()) · \(post.readingMinutes) min")
                            .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    } else if forArticle {
                        Text("\(post.date, format: .dateTime.month(.abbreviated).day()) · \(post.readingMinutes) min read")
                            .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    } else {
                        Text(PostTile.detail(post))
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
                PersonFace(photo: model.photos[model.me ?? ""], name: model.me ?? "", diameter: Space.s6 + Space.s1)
                VStack(alignment: .leading, spacing: Space.s1) {
                    (Text(model.me ?? "").bold() + Text("  " + item.body))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    WaitingMark()
                }
            }
            .padding(.leading, item.parent == nil ? 0 : Space.s6)
        }
        if sending {
            HStack(spacing: Space.s3) {
                ProgressView()
                Text(draft).font(Typeface.body).foregroundStyle(theme.textSecondary.color)
            }
            .padding(.leading, replyingTo == nil ? 0 : Space.s6)
        }
        ForEach(comments) { comment in
            if comment.id != comments.first?.id { Divider() }
            let isRequested = model.requestedComment == comment.id
            HStack(alignment: .top, spacing: Space.s3) {
                PersonFace(photo: model.photos[comment.author], name: faceName(comment), diameter: Space.s6 + Space.s1)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(comment.authorName ?? comment.author).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                    Text(linked(comment.body, in: post, tags: false))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                Menu {
                    Text(comment.date.ago(.numeric))
                    if comment.parent == nil {
                        Button("Reply", systemImage: "arrowshape.turn.up.left") { replyingTo = comment; commenting = true }
                    }
                    if comment.author != model.me {
                        Button("Report", systemImage: "flag") { reporting = comment }
                    }
                    if model.canDelete(comment, on: post) {
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = comment }
                    }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(theme.textSecondary.color)
                        .frame(width: Metric.headerButton, height: Metric.headerButton)
                }
                .menuIndicator(.hidden)
                .accessibilityLabel("Comment actions")
                .accessibilityValue(comment.date.ago(.numeric))
            }
            .padding(.leading, comment.parent == nil ? 0 : Space.s6)
            .padding(.vertical, isRequested ? Space.s1 : 0)
            .selectionWash(isRequested, in: RoundedRectangle(cornerRadius: Radius.sm))
            .id(comment.id)
        }
    }

    private func faceName(_ comment: SocialComment) -> String {
        #if DEBUG
        // The sample's comments use first names, and its drawn faces go by the whole one.
        if model.usesHomeSample, let name = model.sampleName(comment.author) { return name }
        #endif
        return comment.authorName ?? comment.author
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
                        .disabled(sending)
                    Button {
                        let parent = replyingTo
                        let text = draft
                        sending = true
                        Task {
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

    /// Photos and videos have full-screen viewers. Only video starts there.
    static func fillsScreen(_ post: SocialPost) -> Bool {
        !post.isArticle && (post.video != nil || !post.photos.isEmpty)
    }

    static func opensFullScreen(_ post: SocialPost) -> Bool {
        fillsScreen(post) && post.video != nil
    }

    /// A video filling the screen, with the caption, who posted it and the actions over its foot,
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
                    OnPhotoButton(title: "Back", systemImage: "chevron.left") { leave() }
                    Spacer()
                    PostMoreMenu(model: model, post: post, onPhoto: true, onGone: { leave() })
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            }
        }
        .hidesNavigationBar()
        .task(id: post.comments) { await loadComments(post) }
        .task(id: model.returnedComments[post.id]) { if draft.isEmpty, let kept = await model.takeReturnedComment(post.id) { draft = kept } }
        .task { if !model.usesHomeSample, post.audience == .everyone, post.bluesky == nil { authorProfile = try? await model.profile(post.author) } }
        .sheet(isPresented: $showingComments) { commentsSheet(post) }
        .onChange(of: comments, initial: true) { _, loaded in
            guard let target = model.requestedComment, loaded.contains(where: { $0.id == target }) else { return }
            if Self.fillsScreen(post) { showingComments = true }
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
                        if comments.isEmpty && !sending && model.waitingComments(on: post.id).isEmpty && commentsProblem == nil {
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
    }

    private func loadComments(_ post: SocialPost) async {
        #if DEBUG
        if model.sampleScreen == "post" {
            comments = [("dana_w", "Dana", "Worth the 4 AM alarm"), ("sam_okafor", "Sam", "Take me next time"),
                        ("ana_reyes", "Ana", "Saturday. Be ready.")].map { name, label, words in
                SocialComment(id: UUID(), parent: nil, author: name, authorName: label, body: words, date: post.date)
            }
            return
        }
        if model.usesHomeSample { return }
        #endif
        do {
            let loaded = try await model.comments(on: post)
            comments = loaded
            model.setCachedComments(loaded, for: post.id)
            commentsProblem = nil
            if post.bluesky == nil { await model.loadFaces(of: loaded.map(\.author)) }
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
