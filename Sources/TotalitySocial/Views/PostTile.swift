import SwiftUI
import TotalityCore
import TotalityUI

/// One post as one card, the same for every kind and every list (mono glass mockup): the person's face, name,
/// time and More on top, then the words, then the picture edge to edge, then the actions on the card. Nothing is
/// written over the picture but a video's length. Used in the feeds and on profiles.
struct PostTile: View {
    let model: SocialModel
    let post: SocialPost
    let onAuthor: () -> Void
    let onOpen: () -> Void
    @State private var showingVersions = false
    @AppStorage(LikeCountsPreference.key) private var hideEverywhere = false

    var body: some View {
        if !model.deletedPostIDs.contains(post.id), !model.deletingPostIDs.contains(post.id),
           !(model.postUndo?.deleting == true && model.postUndo?.post.id == post.id),
           model.setAside?.post.id != post.id {
            card
        }
    }

    @ViewBuilder private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            if let by = post.repostedBy {
                RepostedLine(by: by, me: model.me).padding(.horizontal, Space.s4).padding(.top, Space.s3)
            }
            header
            if post.isArticle {
                article
            } else {
                words
                if post.video != nil || !post.photos.isEmpty {
                    media
                } else if let audio = post.audio {
                    TileAudioPlayer(model: model, item: audio, seed: post.id).padding(.horizontal, Space.s4)
                }
            }
            PostActions(model: model, post: post, onCard: true, hideLikes: hideEverywhere || post.likesHidden, onComments: onOpen)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(shape)
        .contentShape(shape)
        .neumorphic(.raised, in: shape)
        .modifier(PostHold(model: model, post: post))
        .sheet(isPresented: $showingVersions) { PostVersionsView(model: model, post: post) { showingVersions = false } }
        .accessibilityElement(children: .contain)
    }

    // MARK: Who

    private var header: some View {
        let theme = Theme.current
        return HStack(alignment: .center, spacing: Space.s3) {
            Button(action: onAuthor) { face }
                .buttonStyle(SoftPress())
                .accessibilityLabel("Open \(post.displayName)'s profile")
            Button(action: onAuthor) {
                VStack(alignment: .leading, spacing: Space.hairline) {
                    Text(post.groupName ?? post.displayName)
                        .font(Typeface.tileRow.weight(.medium))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    Text(Self.detail(post))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel("\(post.groupName ?? post.displayName), \(Self.detail(post))")
            PostMoreMenu(model: model, post: post, bare: true)
        }
        .padding(.leading, Space.s4)
        .padding(.trailing, Space.s2)
        .padding(.top, Space.s4)
        .padding(.bottom, Space.s3)
    }

    @ViewBuilder private var face: some View {
        let side = Space.s6 + Space.s1 + Space.hairline * 2
        if let group = post.groupName {
            GroupFace(group, side: side)
        } else if let ring = model.ring(for: post.author) {
            StoryFace(photo: model.photos[post.author], name: post.displayName, ring: ring, diameter: side - Space.s1)
        } else {
            PersonFace(photo: model.photos[post.author], name: post.displayName, diameter: side)
        }
    }

    /// The line under the name: where it's from or who can see it, then how long ago.
    static func detail(_ post: SocialPost, now: Date = Date()) -> String {
        let time = age(post.date, now: now)
        if post.groupName != nil { return "by \(Handle.display(post.author)) · \(time)" }
        if post.bluesky != nil { return "Bluesky · \(time)" }
        if post.audience != .everyone { return "\(post.audienceChip) · \(time)" }
        return time
    }

    /// "12 min", "1 hr", "Yesterday", "3 days", then the date.
    static func age(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) hr" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 1 { return "Yesterday" }
        if days < 7 { return "\(days) days" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return date.formatted(sameYear ? style : style.year())
    }

    // MARK: Words

    @ViewBuilder private var words: some View {
        let title = post.title.flatMap { $0.isEmpty ? nil : $0 }
        let textOnly = post.video == nil && post.photos.isEmpty && post.audio == nil
        if title != nil || !post.body.isEmpty || post.edited || (textOnly && !post.tags.isEmpty) {
            VStack(alignment: .leading, spacing: Space.s2) {
                if let title {
                    Text(title).font(Typeface.headline).foregroundStyle(Theme.current.textPrimary.color)
                        .likesOnDoubleTap(onOpen: onOpen) { Task { await model.like(post) } }
                }
                EditedWords(post: post, lines: textOnly ? 10 : 3, onOpen: onOpen, onLike: { Task { await model.like(post) } }) { showingVersions = true }
                if textOnly { TagLine(model: model, tags: post.tags) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s3)
            .contentShape(Rectangle())
        }
    }

    // MARK: Photo and video

    /// As the picture is shaped, within limits, so one very tall or wide picture doesn't take over the list.
    static func shape(of picture: PostMedia?) -> CGFloat {
        guard let width = picture?.width, let height = picture?.height, width > 0, height > 0 else { return 4.0 / 5 }
        return min(max(CGFloat(width) / CGFloat(height), 4.0 / 5), 3.0 / 2)
    }

    private var media: some View {
        Color.clear
            .aspectRatio(Self.shape(of: post.photos.first), contentMode: .fit)
            .overlay { TileMedia(model: model, post: post) }
            .overlay(alignment: .bottomTrailing) {
                if let video = post.video {
                    Text(ClipTime.text(video.duration ?? 0))
                        .font(Typeface.micro.weight(.semibold).monospacedDigit())
                        .foregroundStyle(PhotoOverlay.ink.color)
                        .padding(.horizontal, Space.s2).padding(.vertical, Space.s1 - Space.hairline)
                        .background(PhotoOverlay.chip.color, in: Capsule())
                        .padding(Space.s3)
                        .accessibilityLabel("Video, \(ClipTime.text(video.duration ?? 0))")
                }
            }
            .clipped()
            .likesOnDoubleTap(onOpen: onOpen) { Task { await model.like(post) } }
    }

    // MARK: Article

    private var article: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: 0) {
            if let cover = post.photos.first {
                PostPhoto(model: model, item: cover, side: 900)
                    .frame(height: Space.s8 * 2 + Space.s1)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .accessibilityLabel("Cover photo")
            }
            VStack(alignment: .leading, spacing: Space.s1 + Space.s1 / 2) {
                Text("Article · \(post.readingMinutes) min read")
                    .font(Typeface.caption.weight(.medium))
                    .foregroundStyle(theme.textSecondary.color)
                if let title = post.title, !title.isEmpty {
                    Text(title).font(Typeface.title).foregroundStyle(theme.textPrimary.color).lineLimit(3)
                }
                if let subtitle = post.articleSubtitle, !subtitle.isEmpty {
                    Text(subtitle).font(Typeface.caption).foregroundStyle(theme.textSecondary.color).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s3)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .accessibilityAddTraits(.isButton)
        }
    }
}

/// A post's words with "edited" after them, which opens what it said before.
struct EditedWords: View {
    let post: SocialPost
    let lines: Int
    let onOpen: () -> Void
    let onLike: () -> Void
    let onEdited: () -> Void

    var body: some View {
        if post.edited {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s1) {
                    if !post.body.isEmpty { words.fixedSize() }
                    mark
                }
                VStack(alignment: .leading, spacing: Space.s1) {
                    if !post.body.isEmpty { words }
                    mark
                }
            }
        } else if !post.body.isEmpty {
            words
        }
    }

    private var words: some View {
        Text(post.body)
            .font(Typeface.tileRow)
            .foregroundStyle(Theme.current.textPrimary.color)
            .lineLimit(lines)
            .likesOnDoubleTap(onOpen: onOpen, onLike: onLike)
    }

    private var mark: some View {
        PostHistoryButton(inline: !post.body.isEmpty, ink: Theme.current.textSecondary.color, open: onEdited)
    }
}

struct PostHistoryButton: View {
    let inline: Bool
    let ink: Color
    let open: () -> Void

    var body: some View {
        Button(inline ? "· edited" : "Edited", action: open)
            .font(Typeface.caption)
            .foregroundStyle(ink)
            .buttonStyle(TextPress())
            .accessibilityLabel("Edited")
            .accessibilityHint("Shows earlier versions")
    }
}

/// Holding a card gives the same actions as its More menu.
struct PostHold: ViewModifier {
    let model: SocialModel
    let post: SocialPost
    var onGone: () -> Void = {}
    var specificPhoto: PostMedia?
    var checkedPhoto = true

    func body(content: Content) -> some View {
        PostMoreMenu(model: model, post: post, onGone: onGone, held: AnyView(content), specificPhoto: specificPhoto, checkedPhoto: checkedPhoto)
    }
}

/// A card's picture: photos swipe sideways with small white dots, a video shows its cover and plays once the
/// post is open.
struct TileMedia: View {
    let model: SocialModel
    let post: SocialPost
    /// How far above the bottom the page dots sit, clear of the footer.
    var dotsInset: CGFloat = Space.s3
    var allowsPhotoActions = false
    var fitPhotos = false
    @State private var page: Int? = 0

    var body: some View {
        if post.video != nil {
            if let cover = post.photos.first {
                PostPhoto(model: model, item: cover, side: 900)
                    .accessibilityLabel("Video")
            } else {
                Rectangle().fill(Theme.current.highlightStrong.color)
                    .accessibilityLabel("Video")
            }
        } else if post.photos.count == 1, let photo = post.photos.first {
            postPhoto(photo)
                .accessibilityLabel("Photo")
        } else {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(post.photos.enumerated()), id: \.offset) { index, item in
                        postPhoto(item)
                            .containerRelativeFrame([.horizontal, .vertical])
                            .id(index)
                            .accessibilityLabel("Photo \(index + 1) of \(post.photos.count)")
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition(id: $page)
            .overlay(alignment: .bottom) {
                HStack(spacing: Space.s1 + Space.hairline) {
                    ForEach(post.photos.indices, id: \.self) { index in
                        Circle()
                            .fill(PhotoOverlay.ink.color.opacity(index == (page ?? 0) ? 1 : 0.5))
                            .frame(width: Metric.pageDot, height: Metric.pageDot)
                    }
                }
                .padding(.bottom, dotsInset)
                .accessibilityElement()
                .accessibilityLabel("Photo \((page ?? 0) + 1) of \(post.photos.count)")
            }
        }
    }

    @ViewBuilder private func postPhoto(_ item: PostMedia) -> some View {
        if allowsPhotoActions {
            ViewablePostPhoto(model: model, post: post, item: item, likesOnDoubleTap: true, fit: fitPhotos)
        } else {
            PostPhoto(model: model, item: item, fit: fitPhotos)
        }
    }
}

/// Who posted it and the actions, on a post's own page: their picture on the left, their name and
/// the time above like, comment and send, with save on the far right. Over a photo it's white.
struct PostFooter: View {
    let model: SocialModel
    let post: SocialPost
    var showsAuthor = true
    /// A group's article says so wherever it is, also on its writer's profile. Off on the article's own page, which
    /// has the byline at the top.
    var showsGroup = true
    /// Off on the post's own page, which says who can see it in full.
    var showsAudience = true
    var onPhoto = false
    let onAuthor: () -> Void
    let onComments: () -> Void
    @AppStorage(LikeCountsPreference.key) private var hideEverywhere = false

    var body: some View {
        HStack(alignment: .center, spacing: Space.s3) {
            if let group {
                Button(action: onAuthor) { GroupFace(group, side: Space.s6 + Space.s1 / 2) }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("Open \(post.displayName)'s profile")
            } else if showsAuthor {
                Button(action: onAuthor) {
                    if let ring = model.ring(for: post.author) {
                        StoryFace(photo: model.photos[post.author], name: post.displayName, ring: ring, diameter: Space.s6 - Space.s1 / 2, overPhoto: onPhoto)
                    } else {
                        PersonFace(photo: model.photos[post.author], name: post.displayName, diameter: Space.s6 + Space.s1 / 2, overPhoto: onPhoto)
                    }
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel("Open \(post.displayName)'s profile")
            }
            VStack(alignment: .leading, spacing: Space.s2) {
                who
                if group != nil {
                    Text("by \(Handle.display(post.author)) · \(post.date.ago(.numeric, unitsStyle: .narrow))")
                        .font(Typeface.micro)
                        .foregroundStyle(quiet)
                        .lineLimit(1)
                        .padding(.top, -Space.s2 + Space.s1 / 2)
                }
                if let handle = post.bluesky?.handle, showsAuthor {
                    Text(Handle.display(handle))
                        .font(Typeface.micro)
                        .foregroundStyle(quiet)
                        .lineLimit(1)
                        .padding(.top, -Space.s2 + Space.s1 / 2)
                        .shadow(color: onPhoto ? PhotoOverlay.textShadow.color : .clear, radius: 2, y: 1)
                }
                PostActions(model: model, post: post, hideLikes: hideEverywhere || post.likesHidden,
                            onPhoto: onPhoto, onComments: onComments)
            }
        }
        .foregroundStyle(ink)
        // One row of counts: any larger and it runs off the side.
        .dynamicTypeSize(...(onPhoto ? DynamicTypeSize.xxxLarge : .accessibility1))
    }

    private var group: String? { showsGroup ? post.groupName : nil }

    private var ink: Color { onPhoto ? PhotoOverlay.ink.color : Theme.current.textPrimary.color }
    private var quiet: Color { onPhoto ? PhotoOverlay.secondaryInk.color : Theme.current.textSecondary.color }

    private var who: some View {
        let time = post.date.ago(.numeric, unitsStyle: .narrow)
        return HStack(alignment: .firstTextBaseline, spacing: Space.s1 + Space.s1 / 2) {
            Group {
                if let group {
                    Button(action: onAuthor) {
                        Text(group).font(Typeface.tileRow.weight(.medium)).lineLimit(1)
                    }
                    .buttonStyle(SoftPress())
                } else if showsAuthor {
                    Button(action: onAuthor) {
                        Text(post.displayName).font(Typeface.tileRow.weight(.medium)).lineLimit(1)
                    }
                    .buttonStyle(SoftPress())
                    Text("· \(time)")
                } else {
                    Text(post.date.ago().capitalizedFirst)
                }
            }
            .shadow(color: onPhoto ? PhotoOverlay.textShadow.color : .clear, radius: 2, y: 1)
            Spacer(minLength: Space.s2)
            if post.bluesky != nil {
                FromBlueskyChip(onPhoto: onPhoto)
            } else if post.audience != .everyone, showsAudience {
                Text(post.audienceChip)
                    .font(Typeface.micro)
                    .foregroundStyle(onPhoto ? PhotoOverlay.ink.color : Theme.current.textSecondary.color)
                    .padding(.horizontal, Space.s2).padding(.vertical, Space.s1 - Space.hairline)
                    .background(onPhoto ? PhotoOverlay.chip.color : Theme.current.highlight.color, in: Capsule())
                    .accessibilityLabel(post.audience.label)
            }
        }
        .font(Typeface.caption)
        .foregroundStyle(quiet)
        .lineLimit(1)
    }
}

/// Like, comment, repost or send, and save. On a card, repost and send are each their own button.
struct PostActions: View {
    let model: SocialModel
    let post: SocialPost
    var onCard = false
    let hideLikes: Bool
    var onPhoto = false
    /// A Bluesky post's own page counts its reposts.
    var countsReposts = false
    let onComments: () -> Void

    private var ink: Color { onPhoto ? PhotoOverlay.ink.color : Theme.current.textPrimary.color }
    private var quiet: Color { onPhoto ? PhotoOverlay.secondaryInk.color : Theme.current.textSecondary.color }

    var body: some View {
        let likeIcon = post.liked ? "heart.fill" : "heart"
        let hidden = hideLikes
        return HStack(spacing: post.bluesky == nil || onCard ? Space.s4 : Space.s2) {
            Button { Task { await model.toggleLike(post) } } label: {
                count(likeIcon, hidden ? nil : post.likes)
            }
            .accessibilityLabel(post.liked ? "Unlike" : "Like")
            .accessibilityValue(hidden ? "" : (post.likes == 1 ? "1 like" : "\(post.likes) likes"))
            if model.isWaiting(post.id) { WaitingMark() }
            Button(action: onComments) { count("message", post.comments) }
                .accessibilityLabel(post.bluesky != nil ? (post.comments == 1 ? "1 reply" : "\(post.comments) replies")
                                    : post.comments == 1 ? "1 comment" : "\(post.comments) comments")
            if post.bluesky != nil {
                // A repost of a Bluesky post goes to Bluesky (mockup screen 2). Only a post's own page counts them.
                Button { Task { await model.toggleRepost(post) } } label: {
                    if onCard && !countsReposts { icon("arrow.2.squarepath", on: post.reposted) } else { count("arrow.2.squarepath", post.reposts) }
                }
                .opacity(post.reposted || onCard ? 1 : 0.85)
                .accessibilityLabel(post.reposted ? "Undo repost on Bluesky" : "Repost on Bluesky")
                .accessibilityValue(post.reposts == 1 ? "1 repost" : "\(post.reposts) reposts")
                if model.canShare(post) { send }
            } else if onCard {
                if post.canRepost(by: model.me) {
                    Button { Task { await model.toggleRepost(post) } } label: { icon("arrow.2.squarepath", on: post.reposted) }
                        .accessibilityLabel(post.reposted ? "Undo repost" : "Repost")
                }
                if model.canShare(post) { send }
            } else {
                SendMenu(model: model, post: post, color: ink)
            }
            Spacer(minLength: 0)
            Button { Task { await model.toggleSaved(post) } } label: {
                Image(systemName: post.saved ? "bookmark.fill" : "bookmark")
                    .font(onCard ? Typeface.body : Typeface.callout)
                    .frame(minWidth: Space.s6, minHeight: Space.s6, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(post.saved ? "Unsave" : "Save")
        }
        .buttonStyle(SoftPress())
        .foregroundStyle(ink)
        .shadow(color: onPhoto ? PhotoOverlay.textShadow.color : .clear, radius: 2, y: 1)
        .frame(height: onCard ? Space.s6 : Space.s5)
    }

    private var send: some View {
        Button { model.share(post) } label: { icon("paperplane") }
            .accessibilityLabel(ShareWords.chat)
    }

    /// On a card a repost you've made is shown filled in a soft disc, since it has no count to change.
    private func icon(_ name: String, on: Bool = false) -> some View {
        Image(systemName: name).font(onCard ? Typeface.body : Typeface.callout)
            .fontWeight(on ? .bold : .regular)
            .frame(minWidth: Space.s6, minHeight: Space.s6)
            .background { if on { Circle().fill(Theme.current.highlightStrong.color) } }
            .contentShape(Rectangle())
    }

    private func count(_ icon: String, _ number: Int?) -> some View {
        HStack(spacing: Space.s1 + Space.s1 / 2) {
            Image(systemName: icon).font(onCard ? Typeface.body : Typeface.callout)
            if let number {
                Text(post.bluesky == nil ? String(number) : BlueskyAPI.compactCount(number))
                    .font(Typeface.caption.monospacedDigit())
                    .foregroundStyle(onCard ? ink : quiet)
                    .fixedSize(horizontal: post.bluesky != nil, vertical: false)
            }
        }
        .frame(minHeight: Space.s6)
        .contentShape(Rectangle())
    }
}

/// The send icon: share to a chat, and repost for public posts. One icon, so the row stays four wide.
private struct SendMenu: View {
    let model: SocialModel
    let post: SocialPost
    let color: Color

    var body: some View {
        let canRepost = post.canRepost(by: model.me)
        let canShare = model.canShare(post)
        if canShare || canRepost {
            Menu {
                if canShare {
                    Button(ShareWords.chat, systemImage: "paperplane") { model.share(post) }
                }
                if canRepost {
                    Button(post.reposted ? "Undo repost" : "Repost", systemImage: "arrow.2.squarepath") {
                        Task { await model.toggleRepost(post) }
                    }
                }
            } label: {
                Image(systemName: post.reposted ? "arrow.2.squarepath" : "paperplane")
                    .font(Typeface.callout)
                    .foregroundStyle(color)
                    .frame(minWidth: Space.s6, minHeight: Space.s6)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(post.reposted ? "Send or undo repost" : "Send or repost")
        }
    }
}

/// An audio clip in a tile: play, the clip's bars, and its length, on one soft band.
struct TileAudioPlayer: View {
    let model: SocialModel
    let item: PostMedia
    /// Picks this clip's bars, so no two posts look alike.
    let seed: UUID
    @State private var load = MediaLoad()
    @State private var player = ClipPlayer()

    var body: some View {
        let theme = Theme.current
        let total = player.length > 0 ? player.length : (item.duration ?? 0)
        let played = total > 0 ? player.position / total : 0
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: Space.s3) {
                Button {
                    if case .ready(let data) = load.state { player.toggle(data) } else { load.retry() }
                } label: {
                    ZStack {
                        Circle().fill(theme.accent.color)
                        if load.state == .loading {
                            ProgressView().tint(theme.accentOn.color)
                        } else {
                            Image(systemName: player.playing ? "pause.fill" : "play.fill")
                                .font(Typeface.caption.weight(.bold))
                                .foregroundStyle(theme.accentOn.color)
                        }
                    }
                    .frame(width: Space.s6 + Space.s1 + Space.s1 / 2, height: Space.s6 + Space.s1 + Space.s1 / 2)
                    .touchTarget(gap: Space.s3)
                }
                .buttonStyle(SoftPress())
                .disabled(load.state == .loading)
                .accessibilityLabel(player.playing ? "Pause" : "Play")
                ClipBars(seed: seed, played: played) { player.seek(to: $0) }
                    .accessibilityElement()
                    .accessibilityLabel("Playback position")
                    .accessibilityValue("\(ClipTime.text(player.position)) of \(ClipTime.text(total))")
                Text(ClipTime.text(player.playing || player.position > 0 ? player.position : total))
                    .font(Typeface.caption.monospacedDigit())
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(.vertical, Space.s2)
            .padding(.leading, Space.s2)
            .padding(.trailing, Space.s3 + Space.s1 / 2)
            .background(theme.highlight.color.opacity(0.7), in: Capsule())
            if case .failed(let message) = load.state {
                Text(message).font(Typeface.caption).foregroundStyle(theme.danger.color)
            } else if let problem = player.problem {
                Text(problem).font(Typeface.caption).foregroundStyle(theme.danger.color)
            }
        }
        .task(id: load.state == .loading) { if load.state == .loading { await load.load(item, from: model) } }
        .onDisappear { player.stop() }
    }
}

/// A clip's bars: a fixed pattern picked from the post's id, so each clip looks different, filled in as it
/// plays. Decoration and a scrubber, not a reading of the sound itself. Tap or drag to move through it.
struct ClipBars: View {
    let seed: UUID
    let played: Double
    let onSeek: (Double) -> Void
    static let count = 32

    var body: some View {
        let theme = Theme.current
        let heights = Self.heights(seed)
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 0) {
                ForEach(heights.indices, id: \.self) { index in
                    let on = Double(index) / Double(heights.count) < played
                    Capsule()
                        .fill(on ? theme.textPrimary.color : theme.textTertiary.color)
                        .frame(width: 2.5, height: max(4, geo.size.height * heights[index]))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
            .touchTarget(gap: 0)
            .gesture(DragGesture(minimumDistance: 0).onEnded { onSeek($0.location.x / max(geo.size.width, 1)) })
        }
        .frame(height: Space.s5 + Space.s1 + Space.s1 / 2)
    }

    /// Heights from 0.15 to 1, wandering like speech, from the bytes of the id.
    static func heights(_ seed: UUID) -> [Double] {
        let bytes = withUnsafeBytes(of: seed.uuid) { Array($0) }
        var level = 0.5
        return (0..<count).map { index in
            let byte = Double(bytes[index % bytes.count] ^ UInt8(truncatingIfNeeded: index &* 37))
            level = min(1, max(0.15, level + (byte / 255 - 0.5) * 0.7))
            return level
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
