import SwiftUI
import TotalityCore
import TotalityUI

/// Encrypted on-device snapshot copy of Music's medium Home card (HOME-17 / Closing 44).
public struct MusicHomeCopy: Codable, Equatable, Sendable {
    public let title: String
    public let byline: String
    public let artKey: String
    public let sceneName: String
    public let isPlaying: Bool
    public let trackID: UUID?
    public let coverData: Data?

    public init(
        title: String,
        byline: String,
        artKey: String,
        sceneName: String,
        isPlaying: Bool,
        trackID: UUID?,
        coverData: Data? = nil
    ) {
        self.title = title
        self.byline = byline
        self.artKey = artKey
        self.sceneName = sceneName
        self.isPlaying = isPlaying
        self.trackID = trackID
        self.coverData = coverData
    }
}

/// Saved Music Home tile showing cached album art when available, and drawing the play button
/// only when a working `onPlay` handler is supplied (Closing 44).
public struct SavedMusicHomeTile: View {
    private let copy: MusicHomeCopy
    private let onOpen: @MainActor () -> Void
    private let onPlay: (@MainActor () -> Void)?

    public init(
        copy: MusicHomeCopy,
        onOpen: @escaping @MainActor () -> Void = {},
        onPlay: (@MainActor () -> Void)? = nil
    ) {
        self.copy = copy
        self.onOpen = onOpen
        self.onPlay = onPlay
    }

    private var coverImage: CGImage? {
        guard let data = copy.coverData else { return nil }
        #if canImport(UIKit)
        return UIImage(data: data)?.cgImage
        #elseif canImport(AppKit)
        return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        return nil
        #endif
    }

    public var body: some View {
        let theme = Theme.current
        HStack(spacing: Metric.tileGap) {
            HStack(spacing: Metric.tileGap) {
                Group {
                    if let image = coverImage {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        SceneArt(copy.sceneName)
                    }
                }
                .frame(width: 78, height: 78)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    TileHeader("Music", systemImage: "music.note", isTinted: copy.isPlaying)
                    Text(copy.title)
                        .font(Typeface.callout.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                        .padding(.top, Space.s1 / 2)
                    Text(copy.byline)
                        .font(Typeface.homeMusicArtist)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .tileLink(copy.title, action: onOpen)
            if let onPlay {
                Button(action: onPlay) {
                    Image(systemName: "play.fill")
                        .font(Typeface.headline.weight(.semibold))
                        .foregroundStyle(theme.accentOn.color)
                        .fixedIcon()
                        .frame(width: 48, height: 48)
                        .background(theme.accent.color, in: Circle())
                        .shadow(color: theme.shadowDark.color, radius: 8, x: 0, y: 4)
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel("Play \(copy.title)")
                .tileControl()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .tilePadding()
        .accessibilityElement(children: .combine)
    }
}

extension MusicModel {
    public var homeCopy: MusicHomeCopy? {
        guard phase == .ready, let item = homeMusicItem else { return nil }
        let cached = item.track.flatMap { cachedArtwork(for: $0) }
        let coverData = cached.flatMap { $0.count <= 256_000 ? $0 : nil }
        return MusicHomeCopy(
            title: item.title,
            byline: item.byline,
            artKey: item.artKey,
            sceneName: SceneArt.scene(for: item.artKey),
            isPlaying: item.playing?.isPlaying == true,
            trackID: item.track?.id,
            coverData: coverData
        )
    }
}

/// Keep the artwork, label and tap tied to the same Home row across queue changes.
struct HomeMusicItem {
    let track: MusicTrack?
    let playing: MusicNowPlaying?
    let title: String
    let byline: String
    let artKey: String

    var playbackGlance: ModuleGlance? {
        guard let playing else { return nil }
        let prefix = playing.isPlaying ? "Playing" : "Paused"
        let artist = byline == playing.sourceName ? "" : " · \(byline)"
        return ModuleGlance(lines: ["\(prefix): \(title)\(artist)"])
    }

    init(track: MusicTrack, playing: MusicNowPlaying? = nil) {
        self.track = track
        self.playing = playing
        title = track.title
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        byline = artist.isEmpty ? track.source.displayName : artist
        artKey = track.id.uuidString
    }

    init(spotify: SpotifyCurrentTrack?, playing: MusicNowPlaying) {
        track = nil
        self.playing = playing
        title = playing.title
        let artists = spotify?.artists.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        byline = artists.isEmpty ? playing.sourceName : artists
        artKey = spotify?.uri ?? playing.title
    }
}

extension MusicModel {
    var homeMusicItem: HomeMusicItem? {
        if let playing = nowPlaying {
            if playing.isSpotify { return HomeMusicItem(spotify: spotify.track, playing: playing) }
            guard let current = appleMusicTrack ?? player.currentTrack else { return nil }
            return HomeMusicItem(track: current, playing: playing)
        }
        return catalog.tracks.first.map { HomeMusicItem(track: $0) }
    }

    func openHomeMusic(_ item: HomeMusicItem) {
        requestOpenPlayer(trackID: item.playing == nil ? item.track?.id : nil)
    }
}

/// Home tile for Music (`ModuleID.player`), supporting Small, Medium, and Large sizes.
public struct MusicHomeTile: View {
    private let model: MusicModel
    private let size: TileSize
    private let onOpen: @MainActor () -> Void

    public init(model: MusicModel, size: TileSize, onOpen: @escaping @MainActor () -> Void = {}) {
        self.model = model
        self.size = size
        self.onOpen = onOpen
    }

    public var body: some View {
        let theme = Theme.current
        Group {
            switch size {
            case .small: smallView(theme: theme)
            case .medium: mediumView(theme: theme)
            case .large: largeView(theme: theme)
            }
        }
        .tilePadding()
        .accessibilityElement(children: .combine)
    }

    private func smallView(theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            TileHeader("Music", systemImage: "music.note", isTinted: model.isListening)
            Spacer(minLength: 0)
            if let playing = model.nowPlaying {
                Text(playing.title)
                    .font(Typeface.tileDetail)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                    .tileLink(playing.title) {
                        model.requestOpenPlayer(trackID: nil)
                        onOpen()
                    }
                HStack(spacing: Space.s2) {
                    Text(playing.sourceName)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    nowPlayingPill(playing, theme: theme)
                }
            } else if let track = model.catalog.tracks.first {
                Text(track.title)
                    .font(Typeface.tileDetail)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                    .tileLink(track.title) {
                        model.requestOpenPlayer(trackID: track.id)
                        onOpen()
                    }
                HStack(spacing: Space.s2) {
                    Text(track.source.displayName)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    playPill(for: track, theme: theme)
                }
            } else {
                Text(model.connectedLibraryStatus ?? "Add files or connect a service")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(2)
            }
        }
    }

    private func mediumView(theme: Theme) -> some View {
        Group {
            if let item = model.homeMusicItem {
                HStack(spacing: Metric.tileGap) {
                    HStack(spacing: Metric.tileGap) {
                        MusicTileArtwork(model: model, track: item.track, key: item.artKey)
                        VStack(alignment: .leading, spacing: Space.s1 / 2) {
                            TileHeader("Music", systemImage: "music.note", isTinted: model.isListening)
                            Text(item.title)
                                .font(Typeface.callout.weight(.semibold))
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                                .padding(.top, Space.s1 / 2)
                            Text(item.byline)
                                .font(Typeface.homeMusicArtist)
                                .foregroundStyle(theme.textSecondary.color)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                    .tileLink(item.title) {
                        model.openHomeMusic(item)
                        onOpen()
                    }
                    if let playing = item.playing {
                        nowPlayingPill(playing, theme: theme)
                    } else if let track = item.track {
                        playPill(for: track, theme: theme)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: Space.s2) {
                    TileHeader("Music", systemImage: "music.note")
                    Spacer(minLength: 0)
                    Text(model.connectedLibraryStatus ?? "Add music")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func largeView(theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            mediumView(theme: theme)
            if !model.catalog.tracks.isEmpty {
                Divider().overlay(theme.shadowDark.color.opacity(0.18))
                VStack(alignment: .leading, spacing: Space.s2) {
                    ForEach(model.catalog.tracks.prefix(3)) { track in
                        Button {
                            Task { await model.play(track) }
                        } label: {
                            HStack(spacing: Space.s2) {
                                Image(systemName: track.source.systemImage)
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.accent.color)
                                    .accessibilityHidden(true)
                                Text(track.title)
                                    .font(Typeface.callout)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Text(track.formattedDuration)
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .monospacedDigit()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func progressBar(_ progress: Double, theme: Theme) -> some View {
        GeometryReader { proxy in
            Capsule()
                .fill(theme.highlight.color)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(theme.accent.color)
                        .frame(width: max(0, proxy.size.width * progress))
                }
        }
        .frame(height: Space.s1)
    }

    private func nowPlayingPill(_ playing: MusicNowPlaying, theme: Theme) -> some View {
        Button(action: model.togglePlayback) {
            Image(systemName: playing.isPlaying ? "pause.fill" : "play.fill")
                .font(Typeface.headline.weight(.semibold))
                .foregroundStyle(theme.accentOn.color)
                .fixedIcon()
                .frame(width: 48, height: 48)
                .background(theme.accent.color, in: Circle())
                .shadow(color: theme.shadowDark.color, radius: 8, x: 0, y: 4)
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(playing.isPlaying ? "Pause \(playing.title)" : "Play \(playing.title)")
        .tileControl()
    }

    private func playPill(for track: MusicTrack, theme: Theme) -> some View {
        let isCurrentPlaying = model.player.currentTrack?.id == track.id && model.player.isPlaying
        return Button {
            if model.player.currentTrack?.id == track.id {
                model.player.togglePause()
            } else {
                Task { await model.play(track) }
            }
        } label: {
            Image(systemName: isCurrentPlaying ? "pause.fill" : "play.fill")
                .font(Typeface.headline.weight(.semibold))
                .foregroundStyle(theme.accentOn.color)
                .fixedIcon()
                .frame(width: 48, height: 48)
                .background(theme.accent.color, in: Circle())
                .shadow(color: theme.shadowDark.color, radius: 8, x: 0, y: 4)
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(isCurrentPlaying ? "Pause \(track.title)" : "Play \(track.title)")
        .tileControl()
    }
}

/// 78×78 rounded-12 cover art for Music on Home, with deterministic `SceneArt` fallback.
private struct MusicTileArtwork: View {
    let model: MusicModel
    let track: MusicTrack?
    let key: String

    @State private var image: CGImage?
    @State private var loadedKey: String?

    private var sceneName: String {
        #if DEBUG
        if let override = DebugSampleAssets.sceneOverride(for: key) { return override }
        #endif
        return SceneArt.scene(for: key)
    }

    var body: some View {
        Group {
            if let image, loadedKey == key {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                SceneArt(sceneName)
            }
        }
        .frame(width: 78, height: 78)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
        .task(id: track?.id) {
            guard let track else { return }
            guard let data = await model.artwork(for: track), !Task.isCancelled else { return }
            #if canImport(UIKit)
            if let ui = UIImage(data: data), let cg = ui.cgImage {
                image = cg
                loadedKey = key
            }
            #elseif canImport(AppKit)
            if let ns = NSImage(data: data), let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                image = cg
                loadedKey = key
            }
            #endif
        }
    }
}
