import Foundation
import TotalityCore

/// Where a track originates and how Totality plays it cleanly and honestly.
public enum MusicSourceKind: String, Codable, Sendable, CaseIterable, Hashable {
    case upload
    case openSubsonic
    case appleMusic
    case spotify
    case youTubeMusic

    /// Speed is only for audio this app plays itself: the person's own files and server.
    public var allowsSpeed: Bool { self == .upload || self == .openSubsonic }

    public var displayName: String {
        switch self {
        case .upload: "My Files"
        case .openSubsonic: "OpenSubsonic"
        case .appleMusic: "Apple Music"
        case .spotify: "Spotify"
        case .youTubeMusic: "YouTube Music"
        }
    }

    public var privacyBadge: String {
        switch self {
        case .upload: AudioSourceBadge.uploaded.rawValue
        case .openSubsonic: AudioSourceBadge.openSubsonic.rawValue
        case .appleMusic: AudioSourceBadge.appleMusic.rawValue
        case .spotify: AudioSourceBadge.spotify.rawValue
        case .youTubeMusic: AudioSourceBadge.youTubeMusic.rawValue
        }
    }

    public var audioBadge: AudioSourceBadge {
        switch self {
        case .upload: .uploaded
        case .openSubsonic: .openSubsonic
        case .appleMusic: .appleMusic
        case .spotify: .spotify
        case .youTubeMusic: .youTubeMusic
        }
    }

    public var systemImage: String {
        switch self {
        case .upload: "lock.doc"
        case .openSubsonic: "server.rack"
        case .appleMusic: "music.note"
        case .spotify: "dot.radiowaves.left.and.right"
        case .youTubeMusic: "play.rectangle"
        }
    }
}

/// One track in Music — uploaded file (sealed with ContentCipher), OpenSubsonic track, or connected stream.
public struct MusicTrack: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var artist: String
    public var album: String
    public var duration: TimeInterval
    public var formatLabel: String
    public var source: MusicSourceKind
    /// Opaque identifier within the source: blob UUID for uploads, song ID for Subsonic/Apple Music/Spotify/YouTube.
    public var sourceID: String
    /// Original file extension (e.g. "flac", "mp3", "m4a") kept strictly inside the encrypted catalog.
    public var fileExtension: String
    /// Optional server ID when `source == .openSubsonic`.
    public var serverID: UUID?
    /// Separate sealed artwork blob ID (stripped EXIF JPEG under `KeyPurpose.musicArt`).
    public var artworkID: UUID?
    /// Server-provided cover ID, stored inside the sealed catalog.
    public var serverCoverID: String?
    public var byteCount: Int
    public var isLiked: Bool
    public var isOfflineSaved: Bool
    /// Whether this uploaded track's audio file joins the sealed store sync (MUS-01, GAP-38).
    public var syncAudio: Bool
    public var addedAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        artist: String = "",
        album: String = "",
        duration: TimeInterval = 0,
        formatLabel: String = "Audio",
        source: MusicSourceKind,
        sourceID: String,
        fileExtension: String = "",
        serverID: UUID? = nil,
        artworkID: UUID? = nil,
        serverCoverID: String? = nil,
        byteCount: Int = 0,
        isLiked: Bool = false,
        isOfflineSaved: Bool = false,
        syncAudio: Bool = false,
        addedAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.formatLabel = formatLabel
        self.source = source
        self.sourceID = sourceID
        self.fileExtension = fileExtension
        self.serverID = serverID
        self.artworkID = artworkID
        self.serverCoverID = serverCoverID
        self.byteCount = byteCount
        self.isLiked = isLiked
        self.isOfflineSaved = isOfflineSaved
        self.syncAudio = syncAudio
        self.addedAt = addedAt
        self.updatedAt = updatedAt ?? addedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        album = try c.decode(String.self, forKey: .album)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        formatLabel = try c.decode(String.self, forKey: .formatLabel)
        source = try c.decode(MusicSourceKind.self, forKey: .source)
        sourceID = try c.decode(String.self, forKey: .sourceID)
        fileExtension = try c.decode(String.self, forKey: .fileExtension)
        serverID = try c.decodeIfPresent(UUID.self, forKey: .serverID)
        artworkID = try c.decodeIfPresent(UUID.self, forKey: .artworkID)
        serverCoverID = try c.decodeIfPresent(String.self, forKey: .serverCoverID)
        byteCount = try c.decode(Int.self, forKey: .byteCount)
        isLiked = try c.decode(Bool.self, forKey: .isLiked)
        isOfflineSaved = try c.decode(Bool.self, forKey: .isOfflineSaved)
        syncAudio = try c.decodeIfPresent(Bool.self, forKey: .syncAudio) ?? false
        addedAt = try c.decode(Date.self, forKey: .addedAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? addedAt
    }

    /// The artist and album, then where it's from. A file with neither says where it's from once.
    public var subtitleAndSource: String {
        subtitle == source.displayName ? subtitle : "\(subtitle) · \(source.displayName)"
    }

    /// A row's second line: the artist, then which service or place the song is from.
    public var rowDetail: String {
        let place = switch source {
        case .upload: "your file"
        case .openSubsonic: "your server"
        default: source.displayName
        }
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? place : "\(name) · \(place)"
    }

    public var subtitle: String {
        let parts = [artist, album].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? source.displayName : parts.joined(separator: " · ")
    }

    public var formattedDuration: String {
        guard duration.isFinite, duration > 0 else { return "--:--" }
        return Self.playbackTimeText(duration)
    }

    nonisolated static func playbackTimeText(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Shareable public provider metadata for a currently playing track. Holds only public catalog
/// details and never includes playback timestamps or listening history.
public struct MusicShareItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let artist: String
    public let source: MusicSourceKind
    public let url: URL

    init(id: UUID, title: String, artist: String, source: MusicSourceKind, url: URL) {
        self.id = id
        self.title = title
        self.artist = artist
        self.source = source
        self.url = url
    }

    public var headline: String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.isEmpty { return cleanArtist.isEmpty ? source.displayName : cleanArtist }
        return cleanArtist.isEmpty ? cleanTitle : "\(cleanTitle) — \(cleanArtist)"
    }

    /// Searches on other services, so someone without this one can still open the song. Built here; nothing is asked.
    public var otherServiceLinks: [(source: MusicSourceKind, url: URL)] {
        let words = "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return [] }
        let places: [(MusicSourceKind, String, String)] = [
            (.appleMusic, "https://music.apple.com/us/search", "term"),
            (.youTubeMusic, "https://music.youtube.com/search", "q"),
        ]
        return places.compactMap { place, base, name in
            guard place != source, var parts = URLComponents(string: base) else { return nil }
            parts.queryItems = [URLQueryItem(name: name, value: words)]
            return parts.url.map { (place, $0) }
        }
    }

    /// The title and one link. Other services are offered where the song is opened, never pasted alongside.
    public var shareText: String { "\(headline)\n\(url.absoluteString)" }

    public func chatRequest() -> ShareRequest {
        ShareRequest(
            ref: ContentRef(module: .player, kind: .audio, id: id, keyRef: .plain, preview: .init(title: headline)),
            author: "",
            authorName: headline,
            snippet: url.absoluteString,
            link: url,
            linkReason: nil,
            text: shareText
        )
    }

    public func socialDraft() -> PostDraft {
        PostDraft(
            title: headline,
            body: url.absoluteString,
            source: ContentRef(module: .player, kind: .audio, id: id, keyRef: .plain, preview: .init(title: headline))
        )
    }
}

/// Unified playlist that can combine tracks from uploads, OpenSubsonic, Apple Music, Spotify, and YouTube Music.
public struct MusicPlaylist: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var trackIDs: [UUID]
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, trackIDs: [UUID] = [], updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.trackIDs = trackIDs
        self.updatedAt = updatedAt
    }
}

/// OpenSubsonic / Navidrome / Jellyfin compatible server entry. Passwords live only in device Keychain.
public struct OpenSubsonicServer: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var baseURL: String
    public var username: String
    public var lastSyncedAt: Date?
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        username: String,
        lastSyncedAt: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.username = username
        self.lastSyncedAt = lastSyncedAt
        self.updatedAt = updatedAt
    }
}

/// The person's Music library catalog, playlists, and server configurations sealed into one record.
public struct MusicCatalog: Codable, Equatable, Sendable, MergedRecord {
    public var tracks: [MusicTrack]
    public var playlists: [MusicPlaylist]
    public var servers: [OpenSubsonicServer]
    public var removedTrackDates: [UUID: Date]
    public var removedPlaylistDates: [UUID: Date]
    public var removedServerDates: [UUID: Date]
    /// When true, all uploaded audio files join the sealed store sync (MUS-01).
    public var syncAllUploads: Bool
    public var syncAllUpdatedAt: Date
    /// Audio blob UUIDs explicitly removed from sync (or deleted), so sync clears them from the server.
    public var removedAudioDates: [UUID: Date]

    public init(
        tracks: [MusicTrack] = [],
        playlists: [MusicPlaylist] = [],
        servers: [OpenSubsonicServer] = [],
        removedTrackDates: [UUID: Date] = [:],
        removedPlaylistDates: [UUID: Date] = [:],
        removedServerDates: [UUID: Date] = [:],
        syncAllUploads: Bool = false,
        syncAllUpdatedAt: Date = .distantPast,
        removedAudioDates: [UUID: Date] = [:]
    ) {
        self.tracks = tracks
        self.playlists = playlists
        self.servers = servers
        self.removedTrackDates = removedTrackDates
        self.removedPlaylistDates = removedPlaylistDates
        self.removedServerDates = removedServerDates
        self.syncAllUploads = syncAllUploads
        self.syncAllUpdatedAt = syncAllUpdatedAt
        self.removedAudioDates = removedAudioDates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try c.decode([MusicTrack].self, forKey: .tracks)
        playlists = try c.decode([MusicPlaylist].self, forKey: .playlists)
        servers = try c.decode([OpenSubsonicServer].self, forKey: .servers)
        removedTrackDates = try c.decode([UUID: Date].self, forKey: .removedTrackDates)
        removedPlaylistDates = try c.decode([UUID: Date].self, forKey: .removedPlaylistDates)
        removedServerDates = try c.decode([UUID: Date].self, forKey: .removedServerDates)
        syncAllUploads = try c.decodeIfPresent(Bool.self, forKey: .syncAllUploads) ?? false
        syncAllUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .syncAllUpdatedAt) ?? .distantPast
        removedAudioDates = try c.decodeIfPresent([UUID: Date].self, forKey: .removedAudioDates) ?? [:]
    }

    public static func merged(_ one: MusicCatalog, _ other: MusicCatalog) -> MusicCatalog {
        let removedTracks = one.removedTrackDates.merging(other.removedTrackDates, uniquingKeysWith: max)
        var trackMap: [UUID: MusicTrack] = [:]
        for item in one.tracks + other.tracks {
            if let removed = removedTracks[item.id], removed >= item.updatedAt { continue }
            if let existing = trackMap[item.id], existing.updatedAt > item.updatedAt { continue }
            trackMap[item.id] = item
        }

        let removedPlaylists = one.removedPlaylistDates.merging(other.removedPlaylistDates, uniquingKeysWith: max)
        var playlistMap: [UUID: MusicPlaylist] = [:]
        for item in one.playlists + other.playlists {
            if let removed = removedPlaylists[item.id], removed >= item.updatedAt { continue }
            if let existing = playlistMap[item.id], existing.updatedAt > item.updatedAt { continue }
            playlistMap[item.id] = item
        }

        let removedServers = one.removedServerDates.merging(other.removedServerDates, uniquingKeysWith: max)
        var serverMap: [UUID: OpenSubsonicServer] = [:]
        for item in one.servers + other.servers {
            if let removed = removedServers[item.id], removed >= item.updatedAt { continue }
            if let existing = serverMap[item.id], existing.updatedAt > item.updatedAt { continue }
            serverMap[item.id] = item
        }

        let removedAudio = one.removedAudioDates.merging(other.removedAudioDates, uniquingKeysWith: max)
        let (syncAll, syncAllAt) = other.syncAllUpdatedAt > one.syncAllUpdatedAt
            ? (other.syncAllUploads, other.syncAllUpdatedAt)
            : (one.syncAllUploads, one.syncAllUpdatedAt)

        return MusicCatalog(
            tracks: trackMap.values.sorted { $0.addedAt > $1.addedAt },
            playlists: playlistMap.values.sorted { $0.updatedAt > $1.updatedAt },
            servers: serverMap.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending },
            removedTrackDates: removedTracks,
            removedPlaylistDates: removedPlaylists,
            removedServerDates: removedServers,
            syncAllUploads: syncAll,
            syncAllUpdatedAt: syncAllAt,
            removedAudioDates: removedAudio
        )
    }
}

public enum MusicFilterTab: String, CaseIterable, Identifiable, Sendable {
    case library = "Library"
    case playlists = "Playlists"
    case liked = "Liked"
    case albums = "Albums"

    public var id: String { rawValue }
}

/// The library's songs that share an album name.
public struct MusicAlbum: Identifiable, Equatable, Sendable {
    public let name: String
    public let artist: String
    public let tracks: [MusicTrack]
    public var id: String { "\(artist)\u{1F}\(name)" }
}

public enum MusicRepeatMode: String, Codable, Sendable, CaseIterable {
    case off, one, all
}

/// Connection metadata shown on the Connections screen for external streaming accounts.
public struct StreamingConnectionStatus: Equatable, Sendable {
    public let provider: MusicSourceKind
    public var isConnected: Bool
    public var accountLabel: String
    public var scopesDescription: String
    public var lastSyncedAt: Date?
    public var note: String?

    public init(
        provider: MusicSourceKind,
        isConnected: Bool = false,
        accountLabel: String = "",
        scopesDescription: String,
        lastSyncedAt: Date? = nil,
        note: String? = nil
    ) {
        self.provider = provider
        self.isConnected = isConnected
        self.accountLabel = accountLabel
        self.scopesDescription = scopesDescription
        self.lastSyncedAt = lastSyncedAt
        self.note = note
    }
}

/// What Music is playing right now, whichever source it comes from.
public struct MusicNowPlaying: Equatable {
    public let title: String
    public let subtitle: String
    public let sourceName: String
    public let systemImage: String
    public let isPlaying: Bool
    public let progress: Double
    public let currentTime: TimeInterval
    public let duration: TimeInterval
    public let artworkURL: URL?
    public let isSpotify: Bool
}
