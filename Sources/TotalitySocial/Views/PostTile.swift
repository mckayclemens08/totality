import SwiftUI
import TotalityCore
import TotalityUI

/// One post as one tile, the same shape for every kind (approved redesign, 2026-12-05): what it is at the
/// top (a caption over the photo, an audio clip's title, an article's cover and headline), and who posted it
/// with the actions along the bottom. Used in the feeds, Saved, search and profiles.
struct PostTile: View {
    let model: SocialModel
    let post: SocialPost
    /// Off on your own profile, where every post is yours: the footer shows only the date.
    var showsAuthor = true
    let onAuthor: () -> Void
    let onOpen: () -> Void
    @State private var remindDraft: RemindMeDraft?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
        VStack(alignment: .leading, spacing: Space.s2) {
            if let by = post.repostedBy {
                RepostedLine(by: by, me: model.me).padding(.leading, Space.s1)
            }
            Group {
                if post.isArticle {
                    article
                } else if post.video != nil || !post.photos.isEmpty {
                    media
                } else if let audio = post.audio {
                    audioTile(audio)
                } else {
                    words
                }
            }
            .clipShape(shape)
            .contentShape(shape)
            .contextMenu {
                if post.bluesky != nil {
                    BlueskyPostMenuItems(model: model, post: post)
                } else {
                    Button("Remind me", systemImage: "bell") {
                        let words = MentionText.plain(post.title ?? post.body).trimmingCharacters(in: .whitespacesAndNewlines)
                        remindDraft = RemindMeDraft(
                            target: NotificationTarget(module: .social, kind: "post", item: post.id.uuidString),
                            title: words.isEmpty ? "Post" : String(words.prefix(80)),
                            source: "Social · " + (post.groupName ?? post.authorName ?? "@" + post.author)
                        )
                    }
                }
            }
            .sheet(item: $remindDraft) { draft in
                RemindMeSheet(draft: draft) { remindDraft = nil }
            }
        }
    }

    private var footer: some View {
        PostFooter(model: model, post: post, showsAuthor: showsAuthor, onPhoto: false, onAuthor: onAuthor, onComments: onOpen)
    }

    // MARK: Photo and video

    /// A tall tile, or a wider one for a wide picture, so its sides aren't cut off. Never so wide that the
    /// caption and the buttons meet.
    static func shape(of picture: PostMedia?) -> CGFloat {
        guard let width = picture?.width, let height = picture?.height, width > 0, height > 0 else { return 4.0 / 5 }
        return min(max(CGFloat(width) / CGFloat(height), 4.0 / 5), 3.0 / 2)
    }

    private var media: some View {
        let caption = [post.title, post.body].compactMap { $0 }.first { !$0.isEmpty }
        return Color.clear
            .aspectRatio(Self.shape(of: post.photos.first), contentMode: .fit)
            .overlay { TileMedia(model: model, post: post) }
            .overlay(alignment: .top) {
                if let caption {
                    Text(caption)
                        .font(Typeface.tileRow.weight(.medium))
                        .foregroundStyle(PhotoOverlay.ink.color)
                        .shadow(color: PhotoOverlay.textShadow.color, radius: 2, y: 1)
                        .lineLimit(2)
                        // A tile is one height whatever the text size, and the photo has to show.
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.s4)
                        .padding(.top, Space.s4)
                        .padding(.trailing, post.video != nil ? Space.s7 : 0)
                        .padding(.bottom, post.bluesky == nil ? Space.s6 : 0)
                        .background(alignment: .bottom) {
                            if post.bluesky != nil {
                                // The fade starts where the shade ends, so the two never overlap into a stripe.
                                photoScrim.overlay(alignment: .bottom) {
                                    LinearGradient(colors: [photoScrim, .clear], startPoint: .top, endPoint: .bottom)
                                        .frame(height: Space.s6)
                                        .offset(y: Space.s6)
                                }
                            } else {
                                LinearGradient(colors: [PhotoOverlay.topFade.color, PhotoOverlay.topFade.color.opacity(0.25), .clear],
                                               startPoint: .top, endPoint: .bottom)
                            }
                        }
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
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
            .overlay(alignment: .bottom) {
                PostFooter(model: model, post: post, showsAuthor: showsAuthor, onPhoto: true, onAuthor: onAuthor, onComments: onOpen)
                    .padding(.horizontal, Space.s4)
                    .padding(.bottom, Space.s4)
                    .padding(.top, post.bluesky == nil ? Space.s7 : Space.s2)
                    .background(alignment: .top) {
                        if post.bluesky != nil {
                            photoScrim.overlay(alignment: .top) {
                                LinearGradient(colors: [.clear, photoScrim], startPoint: .top, endPoint: .bottom)
                                    .frame(height: Space.s7)
                                    .offset(y: -Space.s7)
                            }
                            .allowsHitTesting(false)
                        } else {
                            LinearGradient(colors: [.clear, PhotoOverlay.bottomFade.color.opacity(0.2), PhotoOverlay.bottomFade.color],
                                           startPoint: .top, endPoint: .bottom)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .likesOnDoubleTap(onOpen: onOpen) { Task { await model.like(post) } }
    }

    private var photoScrim: Color { PhotoOverlay.backdrop.color.opacity(Glass.fill) }

    // MARK: Words

    private var words: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            VStack(alignment: .leading, spacing: Space.s2) {
                // The largest words lead: the title, or the post itself when it has none.
                let title = post.title.flatMap { $0.isEmpty ? nil : $0 }
                if let title {
                    Text(title).font(Typeface.title).foregroundStyle(Theme.current.textPrimary.color)
                }
                if !post.body.isEmpty {
                    Text(post.body)
                        .font(title == nil ? Typeface.title : Typeface.body)
                        .foregroundStyle(Theme.current.textPrimary.color)
                        .lineLimit(10)
                }
                TagLine(model: model, tags: post.tags)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .likesOnDoubleTap(onOpen: onOpen) { Task { await model.like(post) } }
            footer
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s5)
        .padding(.bottom, Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    // MARK: Audio

    private func audioTile(_ audio: PostMedia) -> some View {
        let title = [post.title, post.body].compactMap { $0 }.first { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: Space.s4) {
            if let title {
                Text(title)
                    .font(Typeface.tileRow.weight(.medium))
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .lineLimit(3)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onOpen)
            }
            TileAudioPlayer(model: model, item: audio, seed: post.id)
            footer
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s4)
        .padding(.bottom, Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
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
            .padding(.top, Space.s4)
            .padding(.bottom, Space.s4)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            footer
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s4)
        }
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// A photo or video tile's picture: photos swipe sideways with small white dots, a video shows its cover with
/// a play button and plays once the post is open.
struct TileMedia: View {
    let model: SocialModel
    let post: SocialPost
    /// How far above the bottom the page dots sit, clear of the footer.
    var dotsInset: CGFloat = Space.s8 + Space.s5
    var allowsPhotoActions = false
    var fitPhotos = false
    @State private var page: Int? = 0

    var body: some View {
        if post.video != nil {
            ZStack {
                if let cover = post.photos.first {
                    PostPhoto(model: model, item: cover, side: 900)
                } else {
                    Rectangle().fill(Theme.current.highlightStrong.color)
                }
                Image(systemName: "play.fill")
                    .font(Typeface.title)
                    .foregroundStyle(PhotoOverlay.ink.color)
                    .fixedIcon()
                    .frame(width: Space.s7 + Space.s2, height: Space.s7 + Space.s2)
                    .background(.ultraThinMaterial, in: Circle())
                    .background(PhotoOverlay.chip.color, in: Circle())
                    .accessibilityHidden(true)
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

/// Who posted it and the actions, along the bottom of every tile: their picture on the left, their name and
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
                actions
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
                Text(post.audience.name)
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

    private var actions: some View {
        let likeIcon = post.liked ? "heart.fill" : "heart"
        let hidden = hideEverywhere || post.likesHidden
        return HStack(spacing: post.bluesky == nil ? Space.s4 : Space.s2) {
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
                // A Bluesky post shows its reposts as a count, since a repost goes to Bluesky (mockup screen 2).
                Button { Task { await model.toggleRepost(post) } } label: { count("arrow.2.squarepath", post.reposts) }
                    .opacity(post.reposted ? 1 : 0.85)
                    .accessibilityLabel(post.reposted ? "Undo repost on Bluesky" : "Repost on Bluesky")
                    .accessibilityValue(post.reposts == 1 ? "1 repost" : "\(post.reposts) reposts")
                if model.canShare(post) {
                    Button { model.share(post) } label: {
                        Image(systemName: "paperplane").font(Typeface.callout)
                            .frame(minWidth: Space.s6, minHeight: Space.s6).contentShape(Rectangle())
                    }
                    .accessibilityLabel(ShareWords.chat)
                }
            } else {
                SendMenu(model: model, post: post, color: ink)
            }
            Spacer(minLength: 0)
            Button { Task { await model.toggleSaved(post) } } label: {
                Image(systemName: post.saved ? "bookmark.fill" : "bookmark")
                    .font(Typeface.callout)
                    .frame(minWidth: Space.s6, minHeight: Space.s6, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(post.saved ? "Unsave" : "Save")
        }
        .buttonStyle(SoftPress())
        .foregroundStyle(ink)
        .shadow(color: onPhoto ? PhotoOverlay.textShadow.color : .clear, radius: 2, y: 1)
        .frame(height: Space.s5)
    }

    private func count(_ icon: String, _ number: Int?) -> some View {
        HStack(spacing: Space.s1 + Space.s1 / 2) {
            Image(systemName: icon).font(Typeface.callout)
            if let number {
                Text(post.bluesky == nil ? String(number) : BlueskyAPI.compactCount(number))
                    .font(Typeface.caption.monospacedDigit())
                    .foregroundStyle(quiet)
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
