import AVKit
import SwiftUI

/// What the viewer says about one photo or video.
public struct ViewedMedia: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String?
    /// True only when the server can't read it. Shows the lock.
    public let isSealed: Bool

    public init(id: String, title: String, detail: String? = nil, isSealed: Bool) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isSealed = isSealed
    }
}

extension EnvironmentValues {
    /// The height of a `MediaViewer`'s bottom bar, with the margin around it.
    @Entry public var mediaBarHeight: CGFloat = 0
}

/// The one full-screen viewer for photos and videos: close, "2 of 5" and share on top, the media, and what it
/// is underneath. Swipe between items, and swipe down to close.
public struct MediaViewer<Page: View, Controls: View>: View {
    private let items: [ViewedMedia]
    @Binding private var current: String?
    private let onClose: () -> Void
    private let onShare: (() -> Void)?
    private let page: (ViewedMedia) -> Page
    private let controls: (ViewedMedia) -> Controls

    /// Set by `onBlack`. Nil is the usual look.
    private var more: ((ViewedMedia) -> AnyView)? = nil
    @State private var showsCount = true

    /// Black in both modes, as Photos shows it: close, the name and date and More on top, and only the
    /// controls underneath.
    public func onBlack<More: View>(@ViewBuilder more: @escaping (ViewedMedia) -> More) -> Self {
        var copy = self
        copy.more = { AnyView(more($0)) }
        return copy
    }

    public init(
        _ items: [ViewedMedia], current: Binding<String?>, onClose: @escaping () -> Void, onShare: (() -> Void)? = nil,
        @ViewBuilder page: @escaping (ViewedMedia) -> Page, @ViewBuilder controls: @escaping (ViewedMedia) -> Controls
    ) {
        self.items = items
        _current = current
        self.onClose = onClose
        self.onShare = onShare
        self.page = page
        self.controls = controls
    }

    /// How tall the name and actions under the media are, so a video's controls sit just above them.
    @State private var barHeight: CGFloat = Space.s8 + Space.s8

    private var index: Int? { items.firstIndex { $0.id == current } }

    public var body: some View {
        ZStack {
            if more == nil {
                Backdrop().ignoresSafeArea()
            } else {
                PhotoOverlay.backdrop.color.ignoresSafeArea()
            }
            #if os(iOS)
            TabView(selection: $current) {
                ForEach(items) { item in page(item).tag(Optional(item.id)) }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            #else
            if let index { page(items[index]).id(items[index].id) }
            #endif
        }
        .environment(\.mediaBarHeight, barHeight)
        .overlay(alignment: .top) { if let more { blackTop(more) } else { top } }
        .overlay(alignment: .bottom) { bottom.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 } }
        .foregroundStyle(more == nil ? Theme.current.textPrimary.color : PhotoOverlay.ink.color)
        .tint(Theme.current.accent.color)
        .onKeyPress(.escape) { onClose(); return .handled }
        #if os(macOS)
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        #endif
        .accessibilityAction(.escape, onClose)
    }

    private var top: some View {
        ZStack {
            if items.count > 1, let index { GlassChip("\(index + 1) of \(items.count)") }
            HStack(spacing: Space.s2) {
                round("xmark", "Close", action: onClose)
                Spacer(minLength: 0)
                if let onShare { round("square.and.arrow.up", "Share", action: onShare) }
            }
        }
        .padding(Space.s4)
    }

    private func blackTop(_ more: @escaping (ViewedMedia) -> AnyView) -> some View {
        VStack(spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Button(action: onClose) { plain("xmark") }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("Close")
                Spacer(minLength: 0)
                if let index {
                    VStack(spacing: Space.hairline) {
                        Text(items[index].title).font(Typeface.headline)
                        if let detail = items[index].detail { Text(detail).font(Typeface.caption) }
                    }
                    .lineLimit(1)
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
                if let index {
                    Menu { more(items[index]) } label: { plain("ellipsis") }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .accessibilityLabel("More")
                }
            }
            if showsCount, items.count > 1, let index {
                Text("\(index + 1) of \(items.count)")
                    .font(Typeface.caption)
                    .padding(.horizontal, Space.s3)
                    .padding(.vertical, Space.s1)
                    .background(PhotoOverlay.chip.color, in: Capsule())
            }
        }
        .padding(Space.s4)
        .task(id: current) {
            showsCount = true
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { withMotion(Motion.snappy) { showsCount = false } }
        }
    }

    private func plain(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(Typeface.body.weight(.semibold))
            .foregroundStyle(PhotoOverlay.ink.color)
            .fixedIcon()
            .frame(width: Metric.headerButton, height: Metric.headerButton)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var bottom: some View {
        if more != nil, let index {
            controls(items[index]).padding(Space.s4)
        } else if let index {
            let item = items[index]
            VStack(spacing: Space.s3) {
                HStack(alignment: .center, spacing: Space.s3) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(item.title).font(Typeface.headline).lineLimit(3)
                        if let detail = item.detail {
                            Text(detail).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                        }
                    }
                    Spacer(minLength: 0)
                    if item.isSealed {
                        Image(systemName: "lock.fill")
                            .font(Typeface.caption)
                            .foregroundStyle(Theme.current.textSecondary.color)
                            .accessibilityLabel("End-to-end encrypted")
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
                .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                .accessibilityElement(children: .combine)
                controls(item)
            }
            .padding(Space.s4)
        }
    }

    private func round(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(Typeface.body)
                .fixedIcon()
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .contentShape(Circle())
                .neumorphic(.subtle, in: Circle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(label)
    }

    private func move(_ step: Int) {
        guard let index, items.indices.contains(index + step) else { return }
        current = items[index + step].id
    }
}

/// Pinch or double-tap to zoom, drag to look around, and swipe down at normal size to close.
public struct Zoomable<Content: View>: View {
    private let onClose: () -> Void
    private let onSwipeUp: (() -> Void)?
    private let content: Content
    @State private var scale: CGFloat = 1
    @State private var settledScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

    public init(onClose: @escaping () -> Void, onSwipeUp: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.onClose = onClose
        self.onSwipeUp = onSwipeUp
        self.content = content()
    }

    public var body: some View {
        content
            .scaleEffect(scale)
            .offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(magnify)
            .simultaneousGesture(drag)
            .onTapGesture(count: 2) {
                withMotion(Motion.snappy) {
                    if scale > 1 { reset() } else { scale = 2.5; settledScale = 2.5 }
                }
            }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { scale = min(max(settledScale * $0.magnification, 1), 6) }
            .onEnded { _ in
                settledScale = scale
                if scale <= 1.01 { withMotion(Motion.snappy) { reset() } }
            }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if scale > 1 {
                    offset = CGSize(width: settledOffset.width + value.translation.width, height: settledOffset.height + value.translation.height)
                } else if value.translation.height > 0, abs(value.translation.height) > abs(value.translation.width) {
                    offset = CGSize(width: 0, height: value.translation.height)
                }
            }
            .onEnded { value in
                if scale > 1 {
                    settledOffset = offset
                } else if value.translation.height > 120, abs(value.translation.height) > abs(value.translation.width) {
                    onClose()
                } else if value.translation.height < -80, abs(value.translation.height) > abs(value.translation.width) * 2,
                          let onSwipeUp {
                    onSwipeUp()
                } else {
                    withMotion(Motion.snappy) { offset = .zero }
                }
            }
    }

    private func reset() {
        scale = 1
        settledScale = 1
        offset = .zero
        settledOffset = .zero
    }
}

/// Play, a thin track you can drag, and the time left: the controls under every video.
public struct PlayerBar: View {
    private let player: AVPlayer
    private let title: String
    @State private var playing = false
    @State private var now: Double = 0
    @State private var length: Double = 0
    @State private var dragging = false

    public init(_ title: String, player: AVPlayer) {
        self.title = title
        self.player = player
    }

    /// "3:04", or "1:02:09" past an hour.
    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        return Duration.seconds(seconds.rounded())
            .formatted(.time(pattern: seconds >= 3_600 ? .hourMinuteSecond : .minuteSecond))
    }

    public var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Button(action: toggle) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(Typeface.body)
                    .fixedIcon()
                    .frame(width: Metric.headerButton, height: Metric.headerButton)
                    .contentShape(Circle())
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel(playing ? "Pause" : "Play")
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).font(Typeface.callout).lineLimit(1)
                HStack(spacing: Space.s2) {
                    track
                    Text(Self.time(max(length - now, 0)))
                        .font(Typeface.caption.monospacedDigit())
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .padding(.leading, Space.s1)
        .padding(.trailing, Space.s4)
        .padding(.vertical, Space.s1)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .task(id: ObjectIdentifier(player)) {
            // Follows the player while it's on screen, so nothing is left observing one that closed.
            while !Task.isCancelled {
                playing = player.timeControlStatus != .paused
                if let seconds = player.currentItem?.duration.seconds, seconds.isFinite { length = seconds }
                if !dragging, player.currentTime().seconds.isFinite { now = player.currentTime().seconds }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private var track: some View {
        let theme = Theme.current
        return GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(theme.textTertiary.color.opacity(0.35))
                Capsule().fill(theme.accent.color).frame(width: length > 0 ? width * min(max(now / length, 0), 1) : 0)
            }
            .frame(height: Space.s1)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard length > 0, width > 0 else { return }
                    dragging = true
                    now = length * min(max(value.location.x / width, 0), 1)
                }
                .onEnded { _ in seek(to: now) })
        }
        .frame(height: Space.s5)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Self.time(now)) of \(Self.time(length))")
        .accessibilityAdjustableAction { direction in
            seek(to: min(max(now + (direction == .increment ? 5 : -5), 0), length))
        }
    }

    private func toggle() {
        if player.timeControlStatus != .paused { return player.pause() }
        // Played to the end: start again.
        if length > 0, player.currentTime().seconds >= length - 0.1 { player.seek(to: .zero) }
        PlaybackSession.use(sound: !player.isMuted)
        player.play()
    }

    private func seek(to seconds: Double) {
        now = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in dragging = false }
        }
    }
}

/// A video with no controls of its own; `PlayerBar` goes with it.
public struct PlayerPicture: View {
    private let player: AVPlayer
    public init(player: AVPlayer) { self.player = player }
    public var body: some View { PlayerSurface(player: player).allowsHitTesting(false).accessibilityHidden(true) }
}

#if os(iOS)
/// The iPhone's own share sheet.
public struct SystemShareSheet: UIViewControllerRepresentable {
    private let items: [Any]
    private let onDone: () -> Void
    private let onShared: () -> Void

    /// `onShared` runs only when something was really done with them, not when the sheet was put away.
    public init(items: [Any], onDone: @escaping () -> Void = {}, onShared: @escaping () -> Void = {}) {
        self.items = items
        self.onShared = onShared
        self.onDone = onDone
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, completed, _, _ in
            if completed { onShared() }
            onDone()
        }
        return sheet
    }

    public func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
