import Foundation
import SwiftUI
import TotalityUI

struct MusicOverview: View {
    let model: MusicModel
    let artwork: CGImage?
    /// The music service tile: whichever of Spotify, Apple Music or YouTube Music is connected.
    let service: MusicServiceTile
    let openPlayer: () -> Void
    let openPlaylists: () -> Void
    let openService: () -> Void

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            // Only when there's something in them: empty ones were filler above the track list.
            if model.nowPlaying != nil || model.player.errorMessage != nil {
                nowPlaying(theme)
            }
            if model.nowPlaying?.isSpotify != true, model.queue.count > model.queueIndex + 1 {
                MusicUpNext(model: model, limit: 3) { track in
                    Task { await model.play(track, in: model.queue) }
                }
            }
            HStack(spacing: Space.s3) {
                Button(action: openPlaylists) {
                    StatTile(
                        "Playlists", value: model.catalog.playlists.count.formatted(),
                        detail: playlistDetail
                    )
                }
                .buttonStyle(SoftPress())
                Button(action: openService) {
                    StatTile(service.title, value: service.value, detail: service.detail)
                }
                .buttonStyle(SoftPress())
            }
            MusicWeekTile(history: model.player.listeningHistory)
        }
    }

    private var playlistDetail: String {
        guard model.phase == .ready else { return "Loading playlists…" }
        let latest = model.catalog.playlists.max { $0.updatedAt < $1.updatedAt }
        return latest.map { "Last: \($0.name)" } ?? "No playlists yet"
    }

    private func nowPlaying(_ theme: Theme) -> some View {
        GlassGroup {
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack {
                    tileLabel("Now playing", theme)
                    Spacer(minLength: Space.s2)
                    if let playing = model.nowPlaying {
                        GlassChip(playing.sourceName)
                    }
                }
                if model.nowPlaying?.isSpotify != true, let errorMessage = model.player.errorMessage {
                    Text(errorMessage)
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textSecondary.color)
                } else if let playing = model.nowPlaying {
                    HStack(spacing: Space.s3) {
                        Button(action: openPlayer) {
                            HStack(spacing: Space.s3) {
                                trackArtwork(playing, theme)
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(playing.title)
                                        .font(Typeface.headline)
                                        .foregroundStyle(theme.textPrimary.color)
                                    if !playing.subtitle.isEmpty {
                                        Text(playing.subtitle)
                                            .font(Typeface.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                                .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(SoftPress())
                        HeaderPill(
                            playing.isPlaying ? "Pause" : "Play",
                            systemImage: playing.isPlaying ? "pause.fill" : "play.fill",
                            isProminent: true, iconOnly: true, action: model.togglePlayback
                        )
                    }
                    ProgressView(value: playing.progress)
                        .tint(theme.textPrimary.color)
                        .accessibilityLabel("Playback progress")
                    HStack {
                        Text(MusicTrack.playbackTimeText(playing.currentTime))
                        Spacer()
                        Text(MusicTrack.playbackTimeText(playing.duration))
                    }
                    .font(Typeface.micro)
                    .foregroundStyle(theme.textSecondary.color)
                    .monospacedDigit()
                } else {
                    Text("Choose a track to start listening.")
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(.vertical, Space.s2)
        }
    }

    private func trackArtwork(_ playing: MusicNowPlaying, _ theme: Theme) -> some View {
        ZStack {
            theme.highlight.color
            if let url = playing.artworkURL {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: playing.systemImage)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                }
            } else if !playing.isSpotify, let artwork {
                Image(decorative: artwork, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: playing.systemImage)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }
        }
        .frame(width: Metric.addButton, height: Metric.addButton)
        .clipShape(.rect(cornerRadius: Radius.md))
        .accessibilityHidden(true)
    }
}

struct MusicUpNext: View {
    let model: MusicModel
    var limit: Int = .max
    let onPlay: (MusicTrack) -> Void

    var body: some View {
        let theme = Theme.current
        let upcoming = model.queue.dropFirst(model.queueIndex + 1).prefix(limit)
        GlassGroup {
            HStack {
                tileLabel("Up next", theme)
                Spacer(minLength: Space.s2)
                HeaderPill("Shuffle", isProminent: model.isShuffled) {
                    model.isShuffled.toggle()
                }
                .accessibilityAddTraits(model.isShuffled ? .isSelected : [])
            }
            if upcoming.isEmpty {
                Text("No upcoming tracks.")
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.vertical, Space.s2)
            } else {
                ForEach(Array(upcoming.enumerated()), id: \.offset) { _, track in
                    HStack(spacing: Space.s2) {
                        Text(track.title)
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                        if !track.artist.isEmpty {
                            Text("· \(track.artist)")
                                .font(Typeface.tileDetail)
                                .foregroundStyle(theme.textSecondary.color)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        HeaderPill("Play \(track.title)", systemImage: "play.fill", isProminent: true, iconOnly: true) {
                            onPlay(track)
                        }
                    }
                }
            }
        }
    }
}

private struct MusicWeekTile: View {
    let history: DeviceListeningHistory
    private let labels = ["M", "T", "W", "T", "F", "S", "S"]
    private let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    var body: some View {
        TimelineView(.everyMinute) { context in
            let theme = Theme.current
            let week = ListeningHistory.week(history.totals, containing: context.date, calendar: .autoupdatingCurrent)
            let fractions = ListeningHistory.barFractions(for: week.seconds)
            GlassGroup {
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(alignment: .firstTextBaseline) {
                        tileLabel("This week", theme)
                        Spacer(minLength: Space.s2)
                        Text(ListeningHistory.summary(for: week.total))
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack(spacing: Space.s2) {
                        ForEach(labels.indices, id: \.self) { index in
                            let today = index == week.todayIndex
                            VStack(spacing: Space.s1) {
                                RoundedRectangle(cornerRadius: Space.s1)
                                    .fill(theme.textPrimary.color.opacity(today ? 1 : Glass.sheen))
                                    .frame(height: Metric.addButton * CGFloat(fractions[index]))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: Metric.addButton, alignment: .bottom)
                                Text(labels[index])
                                    .font(Typeface.micro)
                                    .foregroundStyle(today ? theme.textPrimary.color : theme.textSecondary.color)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(today ? "\(weekdays[index]), today" : weekdays[index])
                            .accessibilityValue(
                                week.seconds[index] > 0 ? ListeningHistory.summary(for: week.seconds[index]) : "No listening"
                            )
                        }
                    }
                }
                .padding(.vertical, Space.s2)
            }
        }
    }
}

private func tileLabel(_ label: String, _ theme: Theme) -> some View {
    Text(label.uppercased())
        .font(Typeface.tileLabel)
        .tracking(Typeface.tileLabelTracking)
        .foregroundStyle(theme.textSecondary.color)
}

/// What the service tile beside Playlists shows. It follows the connected service, so someone on Apple
/// Music or YouTube Music sees theirs rather than Spotify (owner, 2026-12-05).
struct MusicServiceTile: Equatable {
    let title: String
    let value: String
    let detail: String
}
