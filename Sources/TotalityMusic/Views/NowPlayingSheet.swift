import ImageIO
import SwiftUI
import TotalityCore
import TotalityUI

struct NowPlayingSheet: View {
    let model: MusicModel
    let onClose: () -> Void
    let onPlayQueuedTrack: (MusicTrack) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showingQueue = false

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(spacing: Metric.tileGap) {
                if showingQueue {
                    ModuleHeader("Queue", backTitle: "Back to Now Playing", onBack: { showingQueue = false })
                    MusicUpNext(model: model) { track in
                        showingQueue = false
                        onPlayQueuedTrack(track)
                    }
                } else {
                    playerHeader
                    if let track = model.player.currentTrack {
                        artwork(theme)
                        trackDetails(track, theme)
                        if let error = model.player.errorMessage {
                            GlassGroup {
                                Text(error)
                                    .font(Typeface.tileRow)
                                    .foregroundStyle(theme.danger.color)
                                    .padding(.vertical, Space.s2)
                            }
                        }
                        timeline(theme)
                        transport(theme)
                        actions(for: track, theme)
                    } else if model.phase == .loading {
                        GlassGroup {
                            ProgressView("Loading music…")
                                .font(Typeface.tileRow)
                                .foregroundStyle(theme.textSecondary.color)
                                .tint(theme.accent.color)
                                .padding(.vertical, Space.s2)
                        }
                    } else {
                        EmptyCard(
                            "Nothing is playing",
                            systemImage: "music.note",
                            detail: "Go back to Music and choose a track to start listening."
                        )
                    }
                }
            }
            .frame(maxWidth: Metric.formWidth)
            .padding(.horizontal, Space.s4 + Space.s1)
            .padding(.top, Space.s4)
            .padding(.bottom, Space.s5)
            .frame(maxWidth: .infinity)
        }
        .id(showingQueue)
        #if os(macOS)
        .frame(minWidth: Metric.formWidth, minHeight: Metric.formWidth)
        #endif
        .background(Backdrop())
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
            Group {
                if let track = model.player.currentTrack {
                    GlassChip(track.source.displayName)
                        .accessibilityLabel("Now playing from \(track.source.displayName)")
                } else {
                    GlassChip("Now playing")
                }
            }
            .frame(maxWidth: .infinity)
            HeaderButton("Queue", systemImage: "list.bullet") { showingQueue = true }
        }
    }

    private func artwork(_ theme: Theme) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        return shape.fill(theme.textPrimary.color.opacity(Glass.chip))
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: Space.s8 * 5)
            .overlay {
                if let bytes = model.player.artworkData,
                   let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                   let art = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                    GeometryReader { proxy in
                        Image(decorative: art, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    }
                } else {
                    Image(systemName: "opticaldisc")
                        .font(Typeface.heroNumber)
                        .foregroundStyle(theme.textTertiary.color)
                }
            }
            .clipShape(shape)
            .neumorphic(.raised, in: shape)
            .padding(.horizontal, Space.s4 + Space.s1)
            .padding(.top, Space.s4)
            .padding(.bottom, Space.s2)
            .accessibilityHidden(true)
    }

    private func trackDetails(_ track: MusicTrack, _ theme: Theme) -> some View {
        HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(track.title)
                    .font(Typeface.title)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(track.subtitle)
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textSecondary.color)
                Text("\(track.formatLabel) · \(track.source.privacyBadge)")
                    .textCase(.uppercase)
                    .font(Typeface.tileLabel)
                    .tracking(Typeface.tileLabelTracking)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let savedTrack = model.catalog.tracks.first(where: { $0.id == track.id }) {
                HeaderButton(
                    savedTrack.isLiked ? "Remove from favorites" : "Add to favorites",
                    systemImage: savedTrack.isLiked ? "heart.fill" : "heart"
                ) {
                    Task { await model.toggleLike(savedTrack) }
                }
            }
        }
    }

    private func timeline(_ theme: Theme) -> some View {
        VStack(spacing: Space.s1) {
            Slider(
                value: Binding(
                    get: { model.player.progress },
                    set: { model.player.seek(to: $0) }
                ),
                in: 0...1
            ) {
                Text("Playback position")
            }
            .tint(theme.accent.color)

            HStack {
                Text(MusicTrack.playbackTimeText(model.player.currentTime))
                Spacer()
                let remaining = MusicTrack.playbackTimeText(max(0, model.player.duration - model.player.currentTime))
                Text("−\(remaining)")
                    .accessibilityLabel("\(remaining) remaining")
            }
            .font(Typeface.tileDetail)
            .foregroundStyle(theme.textSecondary.color)
            .monospacedDigit()
        }
    }

    private func transport(_ theme: Theme) -> some View {
        HStack(spacing: Space.s1) {
            transportButton(
                "Shuffle", systemImage: "shuffle", font: Typeface.body,
                color: model.isShuffled ? theme.accent.color : theme.textSecondary.color
            ) {
                model.isShuffled.toggle()
            }
            .accessibilityAddTraits(model.isShuffled ? .isSelected : [])

            transportButton("Previous track", systemImage: "backward.end.fill", font: Typeface.title, color: theme.textPrimary.color) {
                Task { await model.skipPrevious() }
            }

            Button(action: model.player.togglePause) {
                Image(systemName: model.player.isPlaying ? "pause.fill" : "play.fill")
                    .font(Typeface.title)
                    .foregroundStyle(theme.accentOn.color)
                    .frame(width: Space.s8 + Space.s2, height: Space.s8 + Space.s2)
                    .background(theme.accent.color, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel(model.player.isPlaying ? "Pause" : "Play")

            transportButton("Next track", systemImage: "forward.end.fill", font: Typeface.title, color: theme.textPrimary.color) {
                Task { await model.skipNext() }
            }

            transportButton(
                "Repeat", systemImage: model.repeatMode == .one ? "repeat.1" : "repeat", font: Typeface.body,
                color: model.repeatMode == .off ? theme.textSecondary.color : theme.accent.color
            ) {
                model.repeatMode = switch model.repeatMode {
                case .off: .all
                case .all: .one
                case .one: .off
                }
            }
            .accessibilityValue(Text(model.repeatMode.rawValue))
        }
        .padding(.horizontal, Space.s2)
    }

    private func transportButton(
        _ title: String, systemImage: String, font: Font, color: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(font)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
    }

    private func actions(for track: MusicTrack, _ theme: Theme) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Space.s2))
            : AnyLayout(HStackLayout(spacing: Space.s2))
        return layout {
            HeaderPill("Up next") { showingQueue = true }
            Menu {
                ForEach(MusicAudioPlayer.speeds, id: \.self) { rate in
                    Button("\(rate.formatted(.number.precision(.fractionLength(0...2))))×") {
                        model.player.setSpeed(rate)
                    }
                }
            } label: {
                Text("Speed: \(model.player.speed.formatted(.number.precision(.fractionLength(0...2))))×")
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .padding(.horizontal, Space.s4)
                    .frame(minHeight: Metric.headerButton)
                    .contentShape(Capsule())
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .neumorphic(.raised, in: Capsule())
            AskTotalityButton(context: AIAskContext(
                id: track.id.uuidString,
                module: .player,
                title: track.title,
                detail: track.subtitle
            ))
        }
        .frame(maxWidth: .infinity)
    }
}
