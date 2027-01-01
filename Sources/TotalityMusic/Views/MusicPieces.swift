import Foundation
import SwiftUI
import TotalityUI

/// A song's or album's picture: what the service or file gives, otherwise one of the drawn covers,
/// picked from the album name so an album always gets the same one.
struct TrackArtwork: View {
    let model: MusicModel
    let track: MusicTrack?
    /// The album or playlist name the fallback is picked from, when there's no track.
    var name = ""
    var url: URL?
    var side: CGFloat = Metric.headerButton
    var radius: CGFloat = Radius.sm
    @State private var cover: CGImage?
    @Environment(\.displayScale) private var displayScale

    static func sceneName(for track: MusicTrack?, name: String) -> String {
        #if DEBUG
        if let id = track?.id.uuidString, let scene = DebugSampleAssets.sceneOverride(for: id) { return scene }
        if let scene = DebugSampleAssets.sceneOverride(for: name) { return scene }
        #endif
        guard let track else { return SceneArt.scene(for: name) }
        return SceneArt.scene(for: track.album.isEmpty ? "\(track.artist) \(track.title)" : track.album)
    }

    var body: some View {
        let drawn = SceneArt(Self.sceneName(for: track, name: name))
        Group {
            if let url {
                RemoteDownsampledImage(url: url, maxPixels: side * 3) { drawn }
            } else if let cover {
                Image(decorative: cover, scale: 1).resizable().scaledToFill()
            } else {
                drawn
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .accessibilityHidden(true)
        .task(id: track?.artworkID) {
            cover = nil
            guard let track, track.artworkID != nil, let data = await model.artwork(for: track) else { return }
            let decoded = await MusicCoverDecoder.thumbnail(data, pixels: Int(side * displayScale))
            guard !Task.isCancelled else { return }
            cover = decoded
        }
    }
}

/// The mockup's row: artwork, a name over one line, and the row's own menu.
struct MusicRow<Art: View, Trailing: View>: View {
    let title: String
    var detail: String?
    var isDownloaded = false
    let action: () -> Void
    @ViewBuilder let art: Art
    @ViewBuilder let trailing: Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Button(action: action) {
                HStack(spacing: Space.s3) {
                    art
                    VStack(alignment: .leading, spacing: Space.hairline * 2) {
                        Text(title)
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                        if let detail, !detail.isEmpty {
                            HStack(spacing: Space.s1) {
                                if isDownloaded {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .accessibilityLabel("Downloaded")
                                }
                                Text(detail)
                            }
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: Metric.headerButton)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            trailing
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2 + Space.hairline * 2)
    }
}

/// Rows in one card with a line between them, built as they scroll into view.
struct MusicRowCard<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                if item.id != items.first?.id {
                    Rectangle()
                        .fill(Theme.current.textPrimary.color.opacity(0.08))
                        .frame(height: Space.hairline)
                        .accessibilityHidden(true)
                }
                row(item)
            }
        }
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// The ⋯ at the end of a row.
struct MusicRowMenu<Content: View>: View {
    let name: String
    @ViewBuilder let content: Content

    var body: some View {
        Menu {
            content
        } label: {
            Image(systemName: "ellipsis")
                .font(Typeface.callout)
                .foregroundStyle(Theme.current.textSecondary.color)
                .fixedIcon()
                .frame(width: Space.s6, height: Space.s6)
                .touchTarget()
        }
        .accessibilityLabel("More for \(name)")
    }
}

/// Up next, as its own sheet.
struct MusicQueueSheet: View {
    let model: MusicModel
    let onClose: () -> Void
    let onPlay: (MusicTrack) -> Void
    var onAddToPlaylist: ((MusicTrack) -> Void)?

    private struct Entry: Identifiable {
        let id: Int
        let track: MusicTrack
    }

    var body: some View {
        let upcoming = model.queue.enumerated().dropFirst(model.queueIndex + 1).map { Entry(id: $0.offset, track: $0.element) }
        NavigationStack {
            ScrollView {
                VStack(spacing: Metric.tileGap) {
                    if upcoming.isEmpty {
                        EmptyCard("Nothing up next", systemImage: "list.bullet")
                    } else {
                        MusicRowCard(items: upcoming) { entry in
                            let track = entry.track
                            MusicRow(title: track.title, detail: track.artist, action: { onPlay(track) }) {
                                TrackArtwork(model: model, track: track)
                            } trailing: {
                                MusicRowMenu(name: track.title) {
                                    Button("Play now", systemImage: "play") { onPlay(track) }
                                    if let onAddToPlaylist {
                                        Button("Add to a playlist", systemImage: "plus") { onAddToPlaylist(track) }
                                    }
                                    Button(track.isLiked ? "Unlike" : "Like", systemImage: track.isLiked ? "heart.slash" : "heart") {
                                        Task { await model.toggleLike(track) }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(Space.s4)
                .fitsSheet()
            }
            .sheetHeader("Up next", onClose: onClose)
        }
        .underGrabber()
    }
}

/// This week's listening, kept on this iPhone: a small card of seven bars with today's in colour.
struct MusicWeekTile: View {
    let history: DeviceListeningHistory
    private let weekdays = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]

    static func total(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds) / 60)
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            #if DEBUG
            let totals = DebugSampleAssets.isSample ? MusicModel.sampleWeek(ending: context.date) : history.totals
            #else
            let totals = history.totals
            #endif
            week(totals, on: context.date)
        }
    }

    private func week(_ totals: ListeningHistory.Totals, on date: Date) -> some View {
        let theme = Theme.current
        let week = ListeningHistory.week(totals, containing: date, calendar: .autoupdatingCurrent)
        let fractions = ListeningHistory.barFractions(for: week.seconds)
        return GlassGroup {
            VStack(alignment: .leading, spacing: Space.s3) {
                SideBySide(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Text("This week")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Self.total(week.total))
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                }
                HStack(alignment: .bottom, spacing: Space.s2) {
                    ForEach(weekdays.indices, id: \.self) { index in
                        let today = index == week.todayIndex
                        RoundedRectangle(cornerRadius: Space.s1, style: .continuous)
                            .fill(today ? theme.plum.color : theme.textPrimary.color.opacity(Glass.chip))
                            .frame(height: max(Space.s2, Metric.addButton * CGFloat(fractions[index])))
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel(today ? "\(weekdays[index]), today" : weekdays[index])
                            .accessibilityValue(week.seconds[index] > 0 ? Self.total(week.seconds[index]) : "No listening")
                    }
                }
                .frame(height: Metric.addButton, alignment: .bottom)
            }
            .padding(.vertical, Space.s3)
        }
    }
}
