import SwiftUI
import TotalityCore
import TotalityUI

/// The Spotify player, laid out like Music's own Now Playing screen. Closing it leaves music playing;
/// the bar at the bottom of the app brings it back.
struct SpotifyPlayerSheet: View {
    let model: MusicModel
    let onClose: () -> Void
    let onShareHandoff: (@escaping () -> Void) -> Void
    @State private var sharingItem: MusicShareItem?

    private var spotify: SpotifyPlayer { model.spotify }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(spacing: Metric.tileGap) {
                header
                if let request = spotify.request {
                    artwork(request, theme)
                    details(request, theme)
                    if let message = statusMessage {
                        GlassGroup {
                            HStack(spacing: Space.s3) {
                                if spotify.problem == nil {
                                    ProgressView().tint(theme.textSecondary.color)
                                }
                                Text(message)
                                    .font(Typeface.tileRow)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, Space.s2)
                        }
                    }
                    timeline(theme)
                    transport(theme)
                    if let url = request.spotifyURL {
                        Link(destination: url) {
                            Label("Open in Spotify", systemImage: "arrow.up.right")
                                .font(Typeface.callout.weight(.semibold))
                                .foregroundStyle(theme.textPrimary.color)
                                .padding(.horizontal, Space.s4)
                                .frame(minHeight: Metric.headerButton)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(SoftPress())
                        .neumorphic(.raised, in: Capsule())
                    }
                    if spotify.shareItem != nil {
                        HStack(spacing: Space.s2) {
                            HeaderPill("Share", systemImage: "square.and.arrow.up") {
                                sharingItem = spotify.shareItem
                            }
                        }
                    }
                } else {
                    EmptyCard(
                        "Nothing is playing",
                        systemImage: "music.note",
                        detail: "Go back to Music and choose a Spotify playlist or track."
                    )
                }
            }
            .frame(maxWidth: Metric.formWidth)
            .padding(.horizontal, Space.s4 + Space.s1)
            .padding(.top, Space.s4)
            .padding(.bottom, Space.s5)
            .frame(maxWidth: .infinity)
        }
        .background(Backdrop())
        .trackSharePreview($sharingItem, model: model, onHandoff: onShareHandoff)
    }

    private var statusMessage: String? {
        if let problem = spotify.problem { return problem }
        switch spotify.status {
        case .connecting: return spotify.openedSpotify ? "Opening Spotify… Come back here once it's open." : "Finding your Spotify app…"
        case .starting: return "Starting playback…"
        case .idle, .active, .failed: return nil
        }
    }

    private var header: some View {
        HStack(spacing: Space.s2) {
            HeaderButton("Back to Music", systemImage: "chevron.left", action: onClose)
            GlassChip("Playing in your Spotify app")
                .frame(maxWidth: .infinity)
            // Keeps the chip centred against the back button.
            Color.clear.frame(width: Metric.headerButton, height: Metric.headerButton)
        }
    }

    private func artwork(_ request: SpotifyPlaybackRequest, _ theme: Theme) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        return shape.fill(theme.textPrimary.color.opacity(Glass.chip))
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: Space.s8 * 5)
            .overlay {
                AsyncImage(url: spotify.track?.artwork ?? request.artwork) { phase in
                    if let image = phase.image {
                        GeometryReader { proxy in
                            image.resizable().scaledToFill()
                                .frame(width: proxy.size.width, height: proxy.size.height)
                                .clipped()
                        }
                    } else {
                        Image(systemName: "opticaldisc")
                            .font(Typeface.heroNumber)
                            .foregroundStyle(theme.textTertiary.color)
                    }
                }
            }
            .clipShape(shape)
            .neumorphic(.raised, in: shape)
            .padding(.horizontal, Space.s4 + Space.s1)
            .padding(.top, Space.s4)
            .padding(.bottom, Space.s2)
            .accessibilityHidden(true)
    }

    private func details(_ request: SpotifyPlaybackRequest, _ theme: Theme) -> some View {
        let title = spotify.track?.title ?? request.title
        let subtitle = spotify.track?.subtitle ?? request.subtitle
        return VStack(alignment: .leading, spacing: Space.s1) {
            Text(title)
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if spotify.track != nil, case .playlist = request.source {
                Text("From \(request.title)")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timeline(_ theme: Theme) -> some View {
        VStack(spacing: Space.s1) {
            Slider(
                value: Binding(get: { spotify.progress }, set: { spotify.seek(toProgress: $0) }),
                in: 0...1
            ) {
                Text("Playback position")
            }
            .tint(theme.accent.color)
            .disabled(!spotify.canSeek || spotify.track == nil)

            HStack {
                Text(MusicTrack.playbackTimeText(spotify.position))
                Spacer()
                let remaining = MusicTrack.playbackTimeText(max(0, spotify.duration - spotify.position))
                Text("−\(remaining)")
                    .accessibilityLabel("\(remaining) remaining")
            }
            .font(Typeface.tileDetail)
            .foregroundStyle(theme.textSecondary.color)
            .monospacedDigit()
        }
    }

    private func transport(_ theme: Theme) -> some View {
        let busy = spotify.status == .connecting || spotify.status == .starting
        return HStack(spacing: Space.s1) {
            transportButton("Previous track", systemImage: "backward.end.fill", enabled: spotify.canPrevious, theme) {
                spotify.previous()
            }
            Button(action: spotify.togglePlay) {
                Image(systemName: spotify.isPlaying ? "pause.fill" : "play.fill")
                    .font(Typeface.title)
                    .foregroundStyle(theme.accentOn.color)
                    .frame(width: Space.s8 + Space.s2, height: Space.s8 + Space.s2)
                    .background(theme.accent.color, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(SoftPress())
            .disabled(busy)
            .accessibilityLabel(spotify.isPlaying ? "Pause" : "Play")
            transportButton("Next track", systemImage: "forward.end.fill", enabled: spotify.canNext, theme) {
                spotify.next()
            }
        }
        .padding(.horizontal, Space.s2)
    }

    private func transportButton(
        _ title: String, systemImage: String, enabled: Bool, _ theme: Theme, action: @escaping () -> Void
    ) -> some View {
        let active = enabled && spotify.track != nil
        return Button(action: action) {
            Image(systemName: systemImage)
                .font(Typeface.title)
                .foregroundStyle(active ? theme.textPrimary.color : theme.textTertiary.color)
                .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .disabled(!active)
        .accessibilityLabel(title)
    }
}
