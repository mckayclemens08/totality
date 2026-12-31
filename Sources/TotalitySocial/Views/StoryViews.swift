import AVFoundation
import AVKit
import CoreTransferable
import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

// MARK: Colours

extension StoryBackground {
    /// Each swatch is a content colour from `Tokens.swift`, with white text; the first follows the app.
    var fill: ColorToken {
        switch self {
        case .accent: Theme.current.accent
        case .blush: ContentTone.red
        case .sage: ContentTone.green
        case .lilac: ContentTone.purple
        case .slate: Theme.light.textSecondary
        }
    }

    var ink: ColorToken { self == .accent ? Theme.current.accentOn : Theme.light.accentOn }

    var name: String {
        switch self {
        case .accent: "App color"
        case .blush: "Red"
        case .sage: "Green"
        case .lilac: "Purple"
        case .slate: "Grey"
        }
    }
}

// MARK: Rings

/// A person's photo with the story ring round it: the accent while something's new, a soft grey once
/// you've seen it all, and nothing when they have no story.
struct StoryFace: View {
    let photo: Data?
    let name: String
    let ring: StoryRing?
    var diameter: CGFloat = Space.s7
    var overPhoto = false

    var body: some View {
        let theme = Theme.current
        let width = max(2, diameter / 18)
        PersonFace(photo: photo, name: name, diameter: diameter, overPhoto: overPhoto)
            .padding(width + 2)
            .overlay {
                if let ring {
                    Circle().strokeBorder(ring.allViewed ? theme.highlightStrong.color : theme.accent.color, lineWidth: width)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(ring.map { "\(name), \($0.allViewed ? "story seen" : "new story")" } ?? name)
    }
}

/// The + on your own face, which starts a new story.
struct AddStoryButton: View {
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: action) {
            Image(systemName: "plus")
                .font(Typeface.tileLabel.weight(.bold))
                .foregroundStyle(theme.accentOn.color)
                .fixedIcon()
                .frame(width: Metric.choiceMark, height: Metric.choiceMark)
                .background(theme.accent.color, in: Circle())
                .overlay { Circle().strokeBorder(theme.surface.color, lineWidth: Metric.selectionOutline) }
                .frame(width: Metric.headerButton, height: Metric.headerButton, alignment: .bottomTrailing)
                .contentShape(Circle())
        }
        .buttonStyle(SoftPress())
        .offset(x: -Space.s1 / 2, y: -Space.s1 / 2)
        .accessibilityLabel("Add to your story")
    }
}

/// The feed's row of story circles, starting with your own.
struct StoryRowView: View {
    let model: SocialModel
    let onOpen: (String) -> Void
    let onNew: () -> Void

    var body: some View {
        let theme = Theme.current
        let rings = model.storyRings
        let meKey = model.me?.lowercased()
        let mine = meKey.flatMap { key in rings.first { $0.author.lowercased() == key } }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: Metric.tileGap) {
                VStack(spacing: Space.s1) {
                    Button {
                        if let mine { onOpen(mine.author) } else { onNew() }
                    } label: {
                        if let mine {
                            StoryFace(photo: model.me.flatMap { model.photos[$0] }, name: model.me ?? "You", ring: mine, diameter: Space.s7 + Space.s1)
                        } else {
                            // With no story up, a plain circle that starts one (mockup).
                            let side = Space.s7 + Space.s1 + max(2, (Space.s7 + Space.s1) / 18) * 2 + Space.s1
                            Image(systemName: "plus")
                                .font(Typeface.headline)
                                .foregroundStyle(theme.textPrimary.color)
                                .fixedIcon()
                                .frame(width: side, height: side)
                                .neumorphic(.raised, in: Circle())
                        }
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel(mine == nil ? "New story" : "Your story")
                    .overlay(alignment: .bottomTrailing) {
                        if mine != nil { AddStoryButton(action: onNew) }
                    }
                    Text("You").font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
                }
                .frame(width: Space.s8)
                .multilineTextAlignment(.center)
                ForEach(rings.filter { $0.author.lowercased() != meKey }) { ring in
                    Button { onOpen(ring.author) } label: {
                        VStack(spacing: Space.s1) {
                            StoryFace(photo: model.photos[ring.author], name: ring.name, ring: ring, diameter: Space.s7 + Space.s1)
                            Text(ring.name.split(separator: " ").first.map(String.init) ?? ring.author).font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color).lineLimit(1)
                            if let audience = ring.stories.last?.audience, audience.isEncrypted {
                                // Its name doesn't fit under a face.
                                Image(systemName: audience.systemImage)
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .accessibilityLabel(audience.name)
                            }
                        }
                        .frame(width: Space.s8)
                        .multilineTextAlignment(.center)
                    }
                    .buttonStyle(SoftPress())
                }
            }
            .padding(.vertical, Space.s1)
            // The names sit under circles of one size.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        .scrollClipDisabled()
    }
}

// MARK: Viewer

/// What the viewer is playing: the rings as they were when it opened, and whose to start with.
struct StoryWatch: Identifiable {
    let id = UUID()
    let rings: [StoryRing]
    let author: String
}

extension View {
    /// The story viewer, full screen on iPhone.
    func storyCover<Content: View>(item: Binding<StoryWatch?>, @ViewBuilder content: @escaping (StoryWatch) -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(item: item, content: content)
        #else
        sheet(item: item, content: content)
        #endif
    }

    /// The story composer, full screen on iPhone.
    func storyComposerCover<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }
}

/// Fills what it's given and no more. A filled picture or video is wider or taller than the screen, and
/// left to size itself it would widen the page, pushing everything on top of it off both sides.
struct StoryStage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Color.clear
            .overlay { ZStack { content } }
            .clipShape(Rectangle())
    }
}

/// Stories full screen. Photos and text stay five seconds, a video for its length. Tap the right side for
/// the next, the left to go back, hold to pause, swipe down to close. One person's end leads into the next.
struct StoryViewer: View {
    let model: SocialModel
    /// Taken when it opened, so marking stories seen doesn't reshuffle what's playing.
    let rings: [StoryRing]
    let onClose: () -> Void
    @State private var ringIndex: Int
    @State private var storyIndex: Int
    @State private var progress: Double = 0
    @State private var holding = false
    @State private var ready = false
    @State private var viewersStory: SocialStory?
    @State private var confirmingDelete = false
    @State private var drag: CGFloat = 0

    init(model: SocialModel, rings: [StoryRing], start author: String, onClose: @escaping () -> Void) {
        self.model = model
        self.rings = rings
        self.onClose = onClose
        let index = rings.firstIndex { $0.author == author } ?? 0
        _ringIndex = State(initialValue: index)
        _storyIndex = State(initialValue: rings.indices.contains(index) ? rings[index].firstUnviewed : 0)
    }

    private var story: SocialStory? {
        guard rings.indices.contains(ringIndex), rings[ringIndex].stories.indices.contains(storyIndex) else { return nil }
        return rings[ringIndex].stories[storyIndex]
    }

    static func nextPosition(in rings: [StoryRing], ring: Int, index: Int) -> (ring: Int, index: Int)? {
        guard rings.indices.contains(ring), rings[ring].stories.indices.contains(index) else { return nil }
        if index + 1 < rings[ring].stories.count { return (ring, index + 1) }
        guard rings.indices.contains(ring + 1), !rings[ring + 1].stories.isEmpty else { return nil }
        return (ring + 1, rings[ring + 1].firstUnviewed)
    }

    private var upcoming: (ring: Int, index: Int)? {
        Self.nextPosition(in: rings, ring: ringIndex, index: storyIndex)
    }

    private var paused: Bool { holding || viewersStory != nil || confirmingDelete }

    /// The story fills the screen, and everything else sits on it (approved redesign, 2026-12-05): progress
    /// lines and who posted it at the top, the caption, who can see it and when it goes at the foot.
    var body: some View {
        ZStack {
            PhotoOverlay.backdrop.color.ignoresSafeArea()
            if let story {
                stage(story)
                    .ignoresSafeArea()
                VStack(spacing: Space.s3) {
                    bars
                    top(story)
                    Spacer(minLength: 0)
                    foot(story)
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s3)
                .background(alignment: .top) {
                    LinearGradient(colors: [PhotoOverlay.topFade.color, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Space.s8 * 2 + Space.s5)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
                .background(alignment: .bottom) {
                    LinearGradient(colors: [.clear, PhotoOverlay.bottomFade.color], startPoint: .top, endPoint: .bottom)
                        .frame(height: Space.s8 * 3)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            } else {
                VStack(spacing: Space.s4) {
                    EmptyFeed(systemImage: "circle.dashed", title: "That story is gone", detail: "Stories vanish after 24 hours.")
                    HeaderPill("Close", isProminent: true, action: onClose)
                    Spacer()
                }
                .background(Backdrop().ignoresSafeArea())
            }
        }
        .offset(y: max(0, drag))
        .gesture(DragGesture(minimumDistance: 20)
            .onChanged { drag = $0.translation.height }
            .onEnded { if $0.translation.height > 120 { onClose() } else { withMotion(Motion.smooth) { drag = 0 } } })
        .task(id: story?.id) {
            guard let upcoming else { return }
            let next = rings[upcoming.ring].stories[upcoming.index]
            if let video = next.video {
                if VideoPreload.allowedNow { _ = try? await model.videoFile(video) }
            } else if let photo = next.photo {
                _ = try? await model.mediaData(photo)
            }
        }
        .task(id: story?.id) {
            guard let story else { return }
            progress = 0
            ready = story.kind != .video
            if model.usesHomeSample { progress = 0.4; return }
            await model.markViewed(story)
            let step = 0.05
            while !Task.isCancelled && progress < 1 {
                try? await Task.sleep(for: .milliseconds(Int(step * 1000)))
                if !paused && ready { progress += step / story.showFor }
            }
            if !Task.isCancelled { next() }
        }
        .sheet(item: $viewersStory) { story in
            StoryViewersSheet(model: model, story: story) { viewersStory = nil }
        }
        .confirmationDialog("Delete this story?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete story", role: .destructive) {
                guard let story else { return }
                Task {
                    await model.deleteStory(story)
                    onClose()
                }
            }
        } message: {
            Text("It's gone for everyone straight away, and so is its file.")
        }
    }

    private var bars: some View {
        let stories = rings[ringIndex].stories
        return HStack(spacing: Space.s1) {
            ForEach(stories.indices, id: \.self) { index in
                GeometryReader { geo in
                    let fraction = index < storyIndex ? 1 : index == storyIndex ? progress : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(PhotoOverlay.ink.color.opacity(0.4))
                        Capsule().fill(PhotoOverlay.ink.color).frame(width: geo.size.width * min(1, fraction))
                    }
                }
                .frame(height: 2.5)
            }
        }
        .padding(.top, Space.s2)
        .accessibilityElement()
        .accessibilityLabel("Story \(storyIndex + 1) of \(stories.count)")
    }

    private func top(_ story: SocialStory) -> some View {
        HStack(spacing: Space.s3) {
            PersonFace(photo: model.photos[story.author], name: story.displayName, diameter: Space.s6 + Space.s1 / 2, overPhoto: true)
            Text(story.author == model.me ? "Your story" : story.displayName)
                .font(Typeface.headline)
                .foregroundStyle(PhotoOverlay.ink.color)
                .lineLimit(1)
                .shadow(color: PhotoOverlay.textShadow.color, radius: 2, y: 1)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark").font(Typeface.title).foregroundStyle(PhotoOverlay.ink.color)
                    .frame(width: Metric.headerButton, height: Metric.headerButton)
            }
            .accessibilityLabel("Close")
        }
    }

    /// What the story is, edge to edge: words on their colour, a photo, or a video.
    private func stage(_ story: SocialStory) -> some View {
        StoryStage {
            switch story.kind {
            case .text:
                let background = story.background ?? .accent
                Rectangle().fill(background.fill.color)
                Text(story.text)
                    .font(Typeface.display)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(background.ink.color)
                    .padding(Space.s6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .photo:
                if let photo = story.photo {
                    PostPhoto(model: model, item: photo, side: 1600)
                        .id(story.id)
                }
            case .video:
                if let video = story.video {
                    StoryVideo(model: model, item: video, paused: paused) { ready = true }
                        .id(story.id)
                }
            }
        }
        .overlay {
            // Tap the left third to go back, anywhere else for the next; hold to pause.
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { point in
                        if point.x < geo.size.width / 3 { previous() } else { next() }
                    }
                    .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 30) {} onPressingChanged: { holding = $0 }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(story.kind == .text ? story.text : "\(story.kind.name) story\(story.text.isEmpty ? "" : ": \(story.text)")")
        .accessibilityAction(named: "Next") { next() }
        .accessibilityAction(named: "Previous") { previous() }
    }

    private func foot(_ story: SocialStory) -> some View {
        let left = max(0, story.expires.timeIntervalSinceNow)
        let hours = Int((left / 3600).rounded(.up))
        return VStack(alignment: .leading, spacing: Space.s3) {
            if story.kind != .text, !story.text.isEmpty {
                Text(story.text)
                    .font(Typeface.tileRow)
                    .foregroundStyle(PhotoOverlay.ink.color)
                    .shadow(color: PhotoOverlay.textShadow.color, radius: 2, y: 1)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
            }
            HStack(spacing: Space.s2) {
                if story.author == model.me {
                    Button { viewersStory = story } label: {
                        Label("Seen by", systemImage: "eye")
                            .font(Typeface.caption.weight(.medium))
                            .foregroundStyle(PhotoOverlay.ink.color)
                            .padding(.horizontal, Space.s3)
                            .frame(height: Metric.headerButton - Space.s1)
                            .background(.ultraThinMaterial, in: Capsule())
                            .background(PhotoOverlay.chip.color, in: Capsule())
                    }
                    .buttonStyle(SoftPress())
                }
                if story.author == model.me {
                    Text("\(story.audience.name) · gone in \(hours)h")
                    .font(Typeface.micro)
                    .foregroundStyle(PhotoOverlay.secondaryInk.color)
                    .accessibilityLabel("\(story.audience.label). Vanishes in \(hours) hours")
                } else if model.onMessage != nil || model.usesHomeSample {
                    let first = story.displayName.split(separator: " ").first.map(String.init) ?? story.author
                    Button {
                        onClose()
                        model.onMessage?(story.author)
                    } label: {
                        Text("Reply to " + first)
                            .font(Typeface.body)
                            .padding(.horizontal, Space.s4)
                            .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                            .background(PhotoOverlay.chip.color, in: Capsule())
                    }
                    .foregroundStyle(PhotoOverlay.ink.color)
                    .accessibilityHint("Opens Messages")
                    if model.onStoryReaction != nil || model.usesHomeSample {
                        Button {
                            onClose()
                            model.onStoryReaction?(story.author)
                        } label: {
                            Image(systemName: "heart").font(Typeface.title).foregroundStyle(PhotoOverlay.ink.color)
                                .frame(width: Metric.headerButton, height: Metric.headerButton)
                        }
                        .accessibilityLabel("Reply with a heart in Messages")
                    }
                }
                if story.author != model.me, story.audience != .everyone {
                    Text(story.audience.name)
                        .font(Typeface.micro)
                        .foregroundStyle(PhotoOverlay.ink.color)
                        .padding(.horizontal, Space.s2).padding(.vertical, Space.s1 - Space.hairline)
                        .background(PhotoOverlay.chip.color, in: Capsule())
                        .accessibilityLabel(story.audience.label)
                }
                if story.author == model.me {
                    Spacer(minLength: 0)
                    OnPhotoButton(title: "Delete story", systemImage: "trash") { confirmingDelete = true }
                }
            }
        }
    }

    private func next() {
        guard viewersStory == nil else { return }
        if let upcoming {
            ringIndex = upcoming.ring
            storyIndex = upcoming.index
        } else {
            onClose()
        }
    }

    private func previous() {
        guard viewersStory == nil else { return }
        if storyIndex > 0 {
            storyIndex -= 1
        } else if ringIndex > 0 {
            ringIndex -= 1
            storyIndex = max(0, rings[ringIndex].stories.count - 1)
        } else {
            progress = 0
        }
    }
}

/// Who opened your story. Only you ever see this list.
struct StoryViewersSheet: View {
    let model: SocialModel
    let story: SocialStory
    let onClose: () -> Void
    @State private var people: [String]?

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            Text("Only you can see who opened your story.").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            if let people {
                if people.isEmpty {
                    EmptyFeed(systemImage: "eye", title: "No one yet")
                } else {
                    PageScroll {
                        VStack(spacing: Space.s2) {
                            ForEach(people, id: \.self) { name in
                                HStack(spacing: Space.s3) {
                                    PersonFace(photo: model.photos[name], name: name, diameter: Space.s6)
                                    Text(Handle.display(name)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                    Spacer()
                                }
                                .padding(Space.s4)
                                .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                            }
                        }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s4)
        .sheetHeader(people.map { "Seen by \($0.count)" } ?? "Seen by", onClose: onClose)
        .background(Backdrop().ignoresSafeArea())
        .task { people = await model.viewers(of: story) }
    }
}

// MARK: Picking a video

/// Picking, trimming and making small one video, for a post or a story. The original stays where it was;
/// only the made-small copy of the kept part is ever sent.
@MainActor
@Observable
final class VideoPick {
    enum State: Equatable { case empty, preparing, ready, failed(String) }
    private(set) var state: State = .empty
    private(set) var source: URL?
    private(set) var length: Double = 0
    private(set) var range = TrimRange(start: 0, end: 0)
    private(set) var prepared: VideoPrep.Prepared?
    private(set) var originalBytes = 0
    @ObservationIgnored private var preparationID = UUID()
    @ObservationIgnored private var preparation: Task<VideoPrep.Prepared, Error>?

    var attachments: [Attachment] {
        guard state == .ready, let prepared else { return [] }
        return [prepared.video, prepared.cover]
    }

    /// Takes a video the shared chooser opened as a file. Nil means it couldn't be opened.
    func pick(_ file: URL?) async {
        discard()
        state = .preparing
        do {
            guard let file else { throw SocialError.failed("That video couldn't be opened.") }
            source = file
            originalBytes = ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? Int) ?? 0
            let seconds = try await VideoPrep.length(of: file)
            guard source == file else { return }
            length = seconds
            range = TrimRange.clamped(start: 0, end: length, length: length)
            await prepare()
        } catch {
            guard source == file else { return }
            state = .failed((error as? SocialError)?.message ?? "That video couldn't be opened.")
        }
    }

    /// Pending trims retain the prior cover in the editor while blocking submission of that export.
    func select(_ range: TrimRange) {
        guard range != self.range || (state != .ready && state != .preparing) else { return }
        self.range = range
        state = .preparing
        preparation?.cancel()
        let id = UUID()
        preparationID = id
        Task {
            guard preparationID == id else { return }
            await prepare()
        }
    }

    private func prepare() async {
        guard let source else { return }
        preparation?.cancel()
        let id = UUID()
        preparationID = id
        state = .preparing
        range = TrimRange.clamped(start: range.start, end: range.end, length: length)
        let keep = range
        let work = Task.detached(priority: .userInitiated) { try await VideoPrep.prepare(source, keeping: keep) }
        preparation = work
        defer {
            if preparationID == id { preparation = nil }
        }
        do {
            let result = try await work.value
            guard preparationID == id else { return }
            prepared = result
            state = .ready
        } catch {
            guard preparationID == id else { return }
            prepared = nil
            state = .failed((error as? SocialError)?.message ?? "That video couldn't be prepared.")
        }
    }

    /// The video of a post that couldn't be sent, already made ready. There is no original left to trim.
    func restore(_ kept: VideoPrep.Prepared) {
        discard()
        prepared = kept
        range = TrimRange(start: 0, end: kept.video.duration ?? 0)
        length = kept.video.duration ?? 0
        state = .ready
    }

    func discard() {
        preparationID = UUID()
        preparation?.cancel()
        preparation = nil
        if let source { try? FileManager.default.removeItem(at: source) }
        source = nil
        prepared = nil
        length = 0
        originalBytes = 0
        state = .empty
    }
}

private struct VideoTrimFilmstrip: View {
    let source: URL
    let duration: Double
    let selection: TrimRange
    let adjust: (Bool, Double) -> Void
    let commit: () -> Void
    @State private var frames: [CGImage?] = []
    private static let frameCount = 6

    var body: some View {
        let theme = Theme.current
        GeometryReader { geometry in
            let start = geometry.size.width * selection.start / duration
            let width = geometry.size.width * selection.length / duration
            HStack(spacing: Space.hairline) {
                ForEach(0..<Self.frameCount, id: \.self) { index in
                    Color.clear
                        .overlay {
                            if frames.indices.contains(index), let frame = frames[index] {
                                Image(decorative: frame, scale: 1)
                                    .resizable()
                                    .scaledToFill()
                            }
                        }
                        .clipped()
                }
            }
            .background(Backdrop())
            .overlay(alignment: .leading) {
                HStack(spacing: 0) {
                    Rectangle().fill(PhotoOverlay.backdrop.color.opacity(0.48)).frame(width: start)
                    Rectangle().strokeBorder(theme.accent.color, lineWidth: 3).frame(width: width)
                    Rectangle().fill(PhotoOverlay.backdrop.color.opacity(0.48))
                }
            }
            .overlay(alignment: .topLeading) {
                handle(at: start, width: geometry.size.width, leading: true)
                handle(at: start + width, width: geometry.size.width, leading: false)
            }
            .coordinateSpace(name: "video trim strip")
        }
        .frame(height: Metric.trimStrip)
        .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
        .accessibilityHidden(true)
        .task(id: source) {
            frames = []
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 160, height: 120)
            var thumbnails: [CGImage?] = []
            for index in 0..<Self.frameCount {
                let time = duration * (Double(index) + 0.5) / Double(Self.frameCount)
                let frame = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
                guard !Task.isCancelled else { return }
                thumbnails.append(frame)
            }
            frames = thumbnails
        }
    }
    private func handle(at position: CGFloat, width: CGFloat, leading: Bool) -> some View {
        let theme = Theme.current
        return Capsule()
            .fill(theme.accent.color)
            .frame(width: Metric.trimHandle.width, height: Metric.trimHandle.height)
            .frame(width: Metric.choiceMark, height: Metric.trimStrip)
            .touchTarget()
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("video trim strip"))
                    .onChanged { value in
                        guard width > 0 else { return }
                        let time = duration * min(1, max(0, value.location.x / width))
                        adjust(leading, time)
                    }
                    .onEnded { _ in commit() }
            )
            .offset(x: min(max(0, position - Metric.choiceMark / 2), max(0, width - Metric.choiceMark)))
    }
}

/// The video part of a composer: pick, preview the cover, drag the start and end, and see the size it'll
/// go up at.
struct VideoPickSection: View {
    let pick: VideoPick
    var storyLayout = false
    @State private var choosing = false
    @State private var showingPreview = false
    @State private var previewPlayer: MoviePlayer?
    @State private var start: Double = 0
    @State private var end: Double = 0

    var body: some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        VStack(alignment: .leading, spacing: Space.s3) {
            if !storyLayout, let cover = pick.prepared?.cover, let image = PhotoDecode.image(cover.data, side: 800) {
                Image(image, scale: 1, label: Text("Video cover")).resizable().scaledToFit()
                    .frame(maxWidth: .infinity).frame(height: Metric.cover).clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .overlay(alignment: .topLeading) { VideoChip(text: ClipTime.text(pick.range.length), systemImage: "video").padding(Space.s2) }
            }
            if let source = pick.source, pick.length > 0 {
                SectionLabel("Trim", sentenceCase: true)
                VideoTrimFilmstrip(
                    source: source, duration: pick.length, selection: selectedRange,
                    adjust: { leading, time in
                        if leading {
                            start = min(max(time, end - MediaLimits.videoSeconds), max(0, end - 0.31))
                        } else {
                            end = max(min(time, start + MediaLimits.videoSeconds), min(pick.length, start + 0.31))
                        }
                    },
                    commit: apply
                )
                DisclosureGroup("Adjust start and end") {
                    HStack(alignment: .top, spacing: Space.s2) {
                        trimMetric("Start", seconds: selectedRange.start)
                        trimMetric("Duration", seconds: selectedRange.length)
                        trimMetric("End", seconds: selectedRange.end)
                    }
                    .padding(Space.s2)
                    .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    HeaderPill("Preview selection", systemImage: "play.fill") { previewSelection() }
                        .disabled(selectedRange.length <= 0.3)
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Slider(value: $start, in: 0...max(pick.length, 0.1)) { editing in if !editing { apply() } }
                            .accessibilityLabel("Start of the part to keep")
                            .accessibilityValue(ClipTime.text(start))
                        Slider(value: $end, in: 0...max(pick.length, 0.1)) { editing in if !editing { apply() } }
                            .accessibilityLabel("End of the part to keep")
                            .accessibilityValue(ClipTime.text(end))
                        Text("Up to 3 minutes")
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .padding(.top, Space.s2)
                }
                .font(Typeface.caption)
                .foregroundStyle(theme.textPrimary.color)
                .tint(theme.accent.color)
            }
            HStack(spacing: Space.s2) {
                Button { choosing = true } label: {
                    PickLabel(text: pick.source == nil && pick.prepared == nil ? "Choose a video" : "Choose another")
                }
                .buttonStyle(TextPress())
                .disabled(pick.state == .preparing)
                Spacer(minLength: 0)
                if pick.state == .preparing { ProgressView() }
            }
            switch pick.state {
            case .ready:
                if !storyLayout, let video = pick.prepared?.video, pick.originalBytes > 0 {
                    Text("Prepared on this iPhone: \(Self.size(pick.originalBytes)) → \(Self.size(video.data.count))")
                        .font(Typeface.caption.monospacedDigit()).foregroundStyle(theme.success.color)
                }
            case .preparing:
                Text("Preparing video on this iPhone…").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            case .failed(let message):
                Text(message).font(Typeface.caption).foregroundStyle(theme.danger.color)
            case .empty:
                Text("Up to three minutes. Totality prepares it on this iPhone and leaves off location and camera details.")
                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.highlight.color, in: shape)
        .neumorphic(.raised, in: shape)
        .photoChooser(isPresented: $choosing, kinds: .videos) { media in
            if case .video(let url)? = media.first { await pick.pick(url) } else { await pick.pick(nil) }
            start = pick.range.start
            end = pick.range.end
        }
        .onChange(of: pick.length, initial: true) { _, _ in start = pick.range.start; end = pick.range.end }
        .sheet(isPresented: $showingPreview, onDismiss: {
            previewPlayer?.stop()
            previewPlayer = nil
        }) {
            VStack(spacing: Space.s3) {
                ModuleHeader("Selected video", backTitle: "Close", onBack: { showingPreview = false })
                .padding(.bottom, Space.s1)
                if let previewPlayer {
                    PlayerPicture(player: previewPlayer.player)
                    PlayerBar("Selected video", player: previewPlayer.player)
                }
            }
            .headerPageInsets()
            .background(Backdrop().ignoresSafeArea())
        }
    }

    private func previewSelection() {
        guard let url = pick.source else { return }
        let range = selectedRange
        let item = AVPlayerItem(url: url)
        item.forwardPlaybackEndTime = CMTime(seconds: range.end, preferredTimescale: 600)
        let player = MoviePlayer(item: item)
        previewPlayer = player
        showingPreview = true
        player.player.seek(to: CMTime(seconds: range.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func trimMetric(_ title: String, seconds: Double) -> some View {
        let theme = Theme.current
        return VStack(spacing: Space.s1) {
            Text(title).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            Text(ClipTime.text(seconds))
                .font(Typeface.callout.monospacedDigit())
                .foregroundStyle(theme.textPrimary.color)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var selectedRange: TrimRange {
        TrimRange.clamped(start: start, end: end, length: pick.length)
    }

    private func apply() {
        let range = selectedRange
        start = range.start
        end = range.end
        pick.select(range)
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// The raised "Choose a video" capsule.
private struct PickLabel: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "video.badge.plus")
            .font(Typeface.callout.weight(.semibold)).foregroundStyle(Theme.current.accent.color)
            .padding(.horizontal, Space.s3).padding(.vertical, Space.s2)
            .neumorphic(.subtle, in: Capsule())
    }
}

// MARK: New story

/// A new story: a photo, a video or text on a colour. Picked audience, its label, and nothing goes up until
/// you press Share (non-negotiable 6).
struct StoryComposer: View {
    let model: SocialModel
    let onClose: () -> Void
    @State private var kind: SocialStory.Kind = .text
    @State private var text = ""
    @State private var background: StoryBackground = .accent
    @State private var audience: Audience = .everyone
    @State private var photo: Attachment?
    @State private var choosingPhoto = false
    @State private var photoProblem: String?
    @State private var video = VideoPick()
    @State private var sharing = false

    private var attachments: [Attachment] {
        switch kind {
        case .text: []
        case .photo: photo.map { [$0] } ?? []
        case .video: video.attachments
        }
    }

    private var canShare: Bool {
        if sharing { return false }
        switch kind {
        case .text: return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= StoryLimits.text
        case .photo: return photo != nil && text.count <= StoryLimits.text
        case .video: return video.state == .ready && text.count <= StoryLimits.text
        }
    }

    @State private var editingCloseFriends = false

    private var selectedVideo: Bool { kind == .video && video.prepared != nil }

    private var sampleTrim: Bool {
        #if DEBUG
        model.sampleScreen == "story-new" && model.usesHomeSample
        #else
        false
        #endif
    }

    /// "Your story" (mockup): the story as it will look, its choices under it, and one button to share it.
    var body: some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if sampleTrim {
                    SceneArt("dusk1").aspectRatio(1, contentMode: .fit).clipShape(shape)
                    VStack(alignment: .leading, spacing: Space.s3) {
                        SectionLabel("Trim", sentenceCase: true)
                        HStack(spacing: Space.hairline) {
                            ForEach(0..<6, id: \.self) { index in
                                SceneArt(index.isMultiple(of: 2) ? "dusk1" : "dusk4").frame(height: Metric.trimStrip)
                            }
                        }
                    }
                    .itemCard()
                } else if kind == .video {
                    if let data = video.prepared?.cover.data, let image = PhotoDecode.image(data, side: 900) {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { Image(image, scale: 1, label: Text("Video cover")).resizable().scaledToFill() }
                            .clipShape(shape)
                    }
                    VideoPickSection(pick: video, storyLayout: true)
                } else {
                    Color.clear
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            ZStack {
                                canvas
                                if kind == .text { words.padding(Space.s4) }
                            }
                        }
                        .clipShape(shape)
                }
                if selectedVideo {
                    DisclosureGroup("Caption and format") {
                        captionField
                        formats
                    }
                    .tint(theme.textPrimary.color)
                } else if !sampleTrim {
                    if kind == .text {
                        swatches
                    } else {
                        captionField
                    }
                    if let problem = kind == .photo ? photoProblem : nil {
                        Text(problem).font(Typeface.caption).foregroundStyle(theme.danger.color)
                    }
                    formats
                }
                chips {
                    ForEach(Audience.allCases) { choice in
                        HeaderPill(choice.composerName, isProminent: audience == choice) { audience = choice }
                            .disabled(!sampleTrim && choice.isEncrypted && model.privateReason != nil)
                            .accessibilityAddTraits(audience == choice ? .isSelected : [])
                    }
                }
                if audience.isEncrypted {
                    HStack(spacing: Space.s2) {
                        Label(audience.label, systemImage: audience.systemImage)
                            .font(Typeface.caption).foregroundStyle(theme.success.color)
                        Spacer(minLength: 0)
                        if audience == .closeFriends {
                            HeaderPill("Edit list") { editingCloseFriends = true }
                        }
                    }
                }
                if !sampleTrim, let reason = model.privateReason {
                    Text(reason).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }

            }
            .padding(Space.s4)
            .disabled(sharing)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            ModuleHeader("Your story", backTitle: "Cancel", onBack: onClose)
                .disabled(sharing)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
                .background(Backdrop())
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HeaderPill(sharing ? "Sharing…" : "Share for 24 hours", isProminent: true, expands: true) {
                Task {
                    sharing = true
                    if await model.postStory(audience, kind: kind, text: text, background: background, attachments: attachments) {
                        video.discard()
                        onClose()
                    }
                    sharing = false
                }
            }
            .disabled(!canShare)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
            .background(Backdrop())
        }
        .noticeBanner(Binding(get: { model.notice }, set: { model.notice = $0 }))
        .background(Backdrop().ignoresSafeArea())
        .sheet(isPresented: $editingCloseFriends) { CloseFriendsView(model: model) { editingCloseFriends = false } }
        .photoChooser(isPresented: $choosingPhoto) { media in
            photoProblem = nil
            do {
                guard case .photo(let data, _)? = media.first else { throw SocialError.failed("That photo couldn't be opened.") }
                photo = try await Task.detached(priority: .userInitiated) { try Attachment.photo(data) }.value
            } catch {
                photoProblem = (error as? SocialError)?.message ?? "That photo couldn't be opened."
            }
        }
        .interactiveDismissDisabled(!text.isEmpty || photo != nil || video.source != nil)
        .onDisappear { video.discard() }
    }

    private var formats: some View {
        chips {
            ForEach(SocialStory.Kind.allCases) { choice in
                HeaderPill(choice == .text ? "Words" : choice.name, isProminent: kind == choice) { kind = choice }
                    .accessibilityAddTraits(kind == choice ? .isSelected : [])
            }
        }
    }

    private func chips(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: Space.s2, content: content).padding(.vertical, Space.s1)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    /// The whole screen: the colour with the words typed on it, the photo, or the video picker.
    @ViewBuilder
    private var canvas: some View {
        switch kind {
        case .text:
            background.fill.color
        case .photo:
            ZStack {
                PhotoOverlay.backdrop.color
                if let photo, let image = PhotoDecode.image(photo.data, side: 1600) {
                    Image(image, scale: 1, label: Text("Photo for the story")).resizable().scaledToFill()
                        .onTapGesture { choosingPhoto = true }
                } else {
                    Button { choosingPhoto = true } label: {
                        Label("Choose a photo", systemImage: "photo")
                            .font(Typeface.callout)
                            .foregroundStyle(PhotoOverlay.ink.color)
                            .padding(.horizontal, Space.s5)
                            .padding(.vertical, Space.s2)
                            .frame(minHeight: Metric.headerButton)
                            .background(PhotoOverlay.chip.color, in: Capsule())
                            .overlay { Capsule().stroke(PhotoOverlay.ink.color.opacity(0.2), lineWidth: Space.hairline) }
                    }
                    .buttonStyle(SoftPress())
                }
            }
            .clipped()
        case .video:
            EmptyView()
        }
    }

    /// Typed straight onto the colour.
    private var words: some View {
        TextField("Story text", text: $text, prompt: Text("Say something").foregroundStyle(background.ink.color.opacity(0.6)), axis: .vertical)
            .font(Typeface.display)
            .multilineTextAlignment(.center)
            .foregroundStyle(background.ink.color)
            .tint(background.ink.color)
            .lineLimit(1...8)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, Space.s2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var swatches: some View {
        HStack(spacing: Space.s3) {
            ForEach(StoryBackground.allCases) { choice in
                Button { background = choice } label: {
                    Circle()
                        .fill(choice.fill.color)
                        .frame(width: Space.s6 - Space.s1 / 2, height: Space.s6 - Space.s1 / 2)
                        .overlay { Circle().stroke(Theme.current.textPrimary.color.opacity(choice == background ? 1 : 0.3), lineWidth: choice == background ? 3 : 1.5) }
                        .padding(Space.s1)
                        .touchTarget(gap: Space.s3)
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel(choice.name)
                .accessibilityAddTraits(background == choice ? .isSelected : [])
            }
            if text.count > StoryLimits.text - 40 {
                Text("\(text.count) / \(StoryLimits.text)")
                    .font(Typeface.micro.monospacedDigit())
                    .foregroundStyle(Theme.current.textPrimary.color)
            }
        }
    }

    private var captionField: some View {
        TextField("Caption", text: $text, prompt: .prompt("Add a caption"), axis: .vertical)
            .lineLimit(1...4)
            .raisedField()
    }
}
