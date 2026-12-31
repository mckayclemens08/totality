import ImageIO
import SwiftUI
import TotalityCore
import TotalityUI

enum MusicCoverDecoder {
    static func thumbnail(_ data: Data, pixels: Int) async -> CGImage? {
        guard pixels > 0, !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
    }
}

struct NowPlayingSheet: View {
    @State private var cover: CGImage?
    @Environment(\.displayScale) private var displayScale
    let model: MusicModel
    let onClose: () -> Void
    let onShareHandoff: (@escaping () -> Void) -> Void
    let onPlayQueuedTrack: (MusicTrack) -> Void
    @State private var showingQueue = false
    @State private var sharingItem: MusicShareItem?
    @State private var appleMusicShare: MusicShareItem?
    @State private var trackShare: MusicShareItem?

    private var track: MusicTrack? { model.appleMusicTrack ?? model.player.currentTrack }
    private var appleMusicShareCandidate: MusicTrack? {
        guard let track = model.appleMusicTrack, model.providers.isCurrentAppleMusicSong(track) else { return nil }
        return track
    }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(spacing: Metric.tileGap) {
                playerHeader
                if let track {
                    artwork(track)
                    trackDetails(track, theme)
                    if let error = model.player.errorMessage {
                        StateBanner(error, systemImage: "exclamationmark.triangle")
                    }
                    timeline(theme)
                    transport(theme)
                } else if model.phase == .loading {
                    LoadingCard("Music", status: "Loading")
                } else {
                    EmptyCard("Nothing is playing", systemImage: "music.note")
                }
            }
            .frame(maxWidth: Metric.formWidth)
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s4)
            .padding(.bottom, Space.s5)
            .frame(maxWidth: .infinity)
        }
        #if os(macOS)
        .frame(minWidth: Metric.formWidth, minHeight: Metric.formWidth)
        #endif
        .background(Backdrop())
        .sheet(isPresented: $showingQueue) {
            MusicQueueSheet(model: model, onClose: { showingQueue = false }, onPlay: { track in
                showingQueue = false
                onPlayQueuedTrack(track)
            })
        }
        .trackSharePreview($sharingItem, model: model, onHandoff: onShareHandoff)
        .task(id: appleMusicShareCandidate?.id) {
            appleMusicShare = nil
            guard let candidate = appleMusicShareCandidate else { return }
            let share = await model.providers.publicAppleMusicShareItem(for: candidate)
            guard !Task.isCancelled, appleMusicShareCandidate?.id == candidate.id else { return }
            appleMusicShare = share
        }
        .alert("Music", isPresented: Binding(
            get: { model.notice != nil },
            set: { if !$0 { model.notice = nil } }
        )) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
    }

    private var playerHeader: some View {
        HStack(spacing: Space.s2) {
            HeaderButton("Back to Music", systemImage: "chevron.left", action: onClose)
            Spacer(minLength: 0)
            HeaderButton("Up next", systemImage: "list.bullet") { showingQueue = true }
            if let track {
                moreMenu(for: track)
            }
        }
    }

    /// What the mockup's player has no button for.
    private func moreMenu(for track: MusicTrack) -> some View {
        HeaderMenu("More", systemImage: "ellipsis") {
            Section("\(track.source.displayName) · \(track.formatLabel) · \(track.source.privacyBadge)") {
                if track.source.allowsSpeed {
                    Menu("Speed: \(model.player.speed.formatted(.number.precision(.fractionLength(0...2))))×") {
                        ForEach(MusicAudioPlayer.speeds, id: \.self) { rate in
                            Button("\(rate.formatted(.number.precision(.fractionLength(0...2))))×") {
                                model.player.setSpeed(rate)
                            }
                        }
                    }
                }
                if let share = appleMusicShare, appleMusicShareCandidate?.id == share.id {
                    Button("Share", systemImage: "square.and.arrow.up") {
                        if appleMusicShareCandidate?.id == share.id { sharingItem = share }
                    }
                }
                AskTotalityMenuButton(context: AIAskContext(id: track.id.uuidString, module: .player))
            }
        }
    }

    private func artwork(_ track: MusicTrack) -> some View {
        GeometryReader { proxy in
            Group {
                if let cover {
                    Image(decorative: cover, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    SceneArt(TrackArtwork.sceneName(for: track, name: track.title))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: model.player.artworkData) {
            cover = nil
            guard let data = model.player.artworkData else { return }
            let decoded = await MusicCoverDecoder.thumbnail(data, pixels: Int(Metric.formWidth * displayScale))
            guard !Task.isCancelled, data == model.player.artworkData else { return }
            cover = decoded
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .accessibilityHidden(true)
    }

    private func trackDetails(_ track: MusicTrack, _ theme: Theme) -> some View {
        HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.hairline * 2) {
                Text(track.title)
                    .font(Typeface.screenTitle)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(track.subtitle)
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let savedTrack = model.catalog.tracks.first(where: { $0.id == track.id }) {
                HeaderButton(
                    savedTrack.isLiked ? "Unlike" : "Like",
                    systemImage: savedTrack.isLiked ? "heart.fill" : "heart"
                ) {
                    Task { await model.toggleLike(savedTrack) }
                }
            }
        }
    }

    private func timeline(_ theme: Theme) -> some View {
        let playing = model.nowPlaying
        let currentTime = playing?.currentTime ?? 0
        let duration = playing?.duration ?? 0
        return VStack(spacing: Space.s1) {
            SeekBar(progress: playing?.progress ?? 0, duration: duration) { value in
                if model.appleMusicTrack != nil { model.seekAppleMusic(to: value) } else { model.player.seek(to: value) }
            }

            HStack(spacing: Space.s2) {
                Text(MusicTrack.playbackTimeText(currentTime))
                Spacer()
                let remaining = MusicTrack.playbackTimeText(max(0, duration - currentTime))
                Text("\(remaining) left")
            }
            .font(Typeface.tileDetail)
            .foregroundStyle(theme.textSecondary.color)
            .monospacedDigit()
        }
    }

    private func transport(_ theme: Theme) -> some View {
        let isPlaying = model.nowPlaying?.isPlaying == true
        return HStack(spacing: 0) {
            HeaderButton("Shuffle", systemImage: "shuffle") { model.isShuffled.toggle() }
                .overlay(alignment: .bottom) { mark(model.isShuffled) }
                .accessibilityAddTraits(model.isShuffled ? .isSelected : [])
            Spacer(minLength: Space.s1)
            HeaderButton("Previous track", systemImage: "backward.end.fill") { Task { await model.skipPrevious() } }
            Spacer(minLength: Space.s1)
            Button(action: model.togglePlayback) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(Typeface.title)
                    .foregroundStyle(theme.accentOn.color)
                    .fixedIcon()
                    .frame(width: Space.s8 + Space.s4, height: Space.s8 + Space.s4)
                    .background(theme.accent.color, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            Spacer(minLength: Space.s1)
            HeaderButton("Next track", systemImage: "forward.end.fill") { Task { await model.skipNext() } }
            Spacer(minLength: Space.s1)
            HeaderButton("Repeat", systemImage: model.repeatMode == .one ? "repeat.1" : "repeat") {
                model.repeatMode = switch model.repeatMode {
                case .off: .all
                case .all: .one
                case .one: .off
                }
            }
            .overlay(alignment: .bottom) { mark(model.repeatMode != .off) }
            .accessibilityValue(Text(model.repeatMode.rawValue))
        }
    }

    /// The dot under a button that's turned on.
    private func mark(_ isOn: Bool) -> some View {
        Circle()
            .fill(Theme.current.textPrimary.color)
            .frame(width: Metric.pageDot, height: Metric.pageDot)
            .opacity(isOn ? 1 : 0)
            .offset(y: -Space.s1)
            .accessibilityHidden(true)
    }
}

/// The playback line: drag or tap to seek.
private struct SeekBar: View {
    let progress: Double
    let duration: TimeInterval
    let onSeek: (Double) -> Void

    var body: some View {
        let theme = Theme.current
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.textPrimary.color.opacity(Glass.chip))
                Capsule()
                    .fill(theme.accent.color)
                    .frame(width: proxy.size.width * min(1, max(0, progress)))
            }
            .frame(height: Space.s1 + Space.hairline)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard proxy.size.width > 0 else { return }
                onSeek(min(1, max(0, drag.location.x / proxy.size.width)))
            })
        }
        .frame(height: Metric.headerButton)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(MusicTrack.playbackTimeText(progress * duration))
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            let step = 10 / duration
            onSeek(min(1, max(0, progress + (direction == .increment ? step : -step))))
        }
    }
}
