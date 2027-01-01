import Foundation
import Network
import ImageIO
import UniformTypeIdentifiers
import Observation
import TotalityCore
#if canImport(UIKit)
import UIKit
#endif

/// Main observable state and queue engine for Totality Music (`.player`).
@MainActor
@Observable
public final class MusicModel {
    public enum Phase: Equatable {
        case idle, loading, ready
    }

    public internal(set) var phase = Phase.idle
    public internal(set) var catalog = MusicCatalog()
    private var catalogRead = UUID()
    private var closed = false
    public private(set) var activeTab = MusicFilterTab.library
    /// Set by the failed sample state only.
    var sampleRefreshFailed = false
    /// True once made-up sample songs are showing. Nothing is read from or written to the library after that.
    private(set) var isSample = false
    /// The sample screen `-show music -at …` asked for.
    var debugRoute: String?
    /// Music's settings screen: connections, files and servers.
    public var showingConnections = false
    public var selectedSourceFilter: MusicSourceKind? = nil
    public var searchQuery = ""

    public private(set) var queue: [MusicTrack] = []
    public private(set) var queueIndex = 0
    public var isShuffled = false
    public var repeatMode: MusicRepeatMode = .off

    public private(set) var isImporting = false
    public private(set) var isSyncing = false
    /// Server songs sealed on this iPhone, which play with no network.
    public private(set) var keptTrackIDs: Set<UUID> = []
    public private(set) var downloadProgress: (done: Int, total: Int)?
    /// The songs a download couldn't get, for Retry.
    public private(set) var failedDownloads: [UUID] = []
    /// The video the queue moved on to, which starts without a tap.
    /// Songs waiting for a yes because Low Data Mode is on.
    public private(set) var lowDataDownload: [MusicTrack]?
    @ObservationIgnored var isLowDataMode: @Sendable () async -> Bool = {
        for await path in NWPathMonitor() { return path.isConstrained }
        return false
    }
    public private(set) var youTubeAutoplayID: UUID?
    /// Bumped by a disconnect, so a read that was already on its way adds nothing back.
    @ObservationIgnored private var connectionEpoch: [MusicSourceKind: Int] = [:]
    /// The songs Apple's own queue was given.
    @ObservationIgnored private var appleQueuedIDs: Set<UUID> = []
    public var notice: String?
    /// One-shot request from the Music Home tile to open a track or the active player (HOME-06).
    public var requestedPlayerTrackID: UUID?
    public var requestedNowPlaying = false
    /// Queued from the saved Music Home card so playback starts as soon as `load()` finishes, however long that takes (Closing 48).
    public private(set) var pendingPlayTrackID: UUID?

    public func requestPlayWhenReady(_ trackID: UUID) {
        // Single playback owner: do NOT also set `requestedPlayerTrackID`, or MusicHomeView starts the stream twice.
        if phase == .ready {
            guard let track = catalog.tracks.first(where: { $0.id == trackID }) else { return }
            requestedPlayerTrackID = nil
            requestedNowPlaying = true
            Task { await play(track, in: catalog.tracks) }
        } else {
            requestedPlayerTrackID = nil
            requestedNowPlaying = false
            pendingPlayTrackID = trackID
        }
    }

    public func requestOpenPlayer(trackID: UUID?) {
        if let trackID {
            requestedPlayerTrackID = trackID
            requestedNowPlaying = false
        } else {
            requestedPlayerTrackID = nil
            requestedNowPlaying = true
        }
    }

    public func takeRequestedPlayer() -> (trackID: UUID?, nowPlaying: Bool)? {
        guard requestedPlayerTrackID != nil || requestedNowPlaying else { return nil }
        defer {
            requestedPlayerTrackID = nil
            requestedNowPlaying = false
        }
        return (requestedPlayerTrackID, requestedNowPlaying)
    }
    public var requestedItemID: String?
    @ObservationIgnored public var onSendToChat: ((ShareRequest) -> Void)?
    @ObservationIgnored public var onShareToSocial: ((PostDraft) -> Void)?
    /// Active YouTube video ID when playing a track through the TOS-compliant embedded WebKit player.
    public var activeYouTubeTrack: MusicTrack? {
        didSet {
            if activeYouTubeTrack?.id != oldValue?.id { youTubeSample = nil }
        }
    }
    /// Spotify's player, which keeps running after its screen closes.
    public let spotify: SpotifyPlayer
    /// Set each time Spotify playback starts, so Music can bring its player up.
    public private(set) var spotifyStartID: UUID?
    private var spotifyIsPlaying: Bool { spotify.request != nil && spotify.isPlaying }
    @ObservationIgnored private var spotifySample: ListeningSample?
    @ObservationIgnored private var youTubeSample: ListeningSample?
    @ObservationIgnored private var appleMusicListeningTask: Task<Void, Never>?
    private(set) var appleMusicTrack: MusicTrack?
    private(set) var appleMusicTime: TimeInterval = 0
    private(set) var appleMusicIsPlaying = false

    public var isListening: Bool {
        player.isPlaying || spotifyIsPlaying || providers.isAppleMusicPlaying
    }

    func youTubePlaybackSample(position: TimeInterval?, rate: Double, trackID: UUID) {
        guard activeYouTubeTrack?.id == trackID else { return }
        guard !player.isPlaying, !spotifyIsPlaying, let position else {
            youTubeSample = nil
            return
        }
        let current = ListeningSample(position: position)
        if let youTubeSample {
            player.listeningHistory.record(from: youTubeSample, to: current, rate: rate)
        }
        youTubeSample = current
    }

    private func spotifyPlaybackChanged(_ playing: Bool, position: TimeInterval?) {
        guard !player.isPlaying, let position, position.isFinite, position >= 0 else {
            spotifySample = nil
            return
        }
        let current = ListeningSample(position: position)
        if let spotifySample {
            player.listeningHistory.record(from: spotifySample, to: current, rate: 1)
        }
        spotifySample = playing ? current : nil
    }

    private func trackAppleMusicListening() {
        appleMusicListeningTask?.cancel()
        appleMusicListeningTask = Task { @MainActor [weak self] in
            var previous: ListeningSample?
            while !Task.isCancelled, let self {
                // Set only when they change, so a paused song redraws nothing.
                let position = self.providers.appleMusicPosition ?? 0, playing = self.providers.isAppleMusicPlaying
                if let songID = self.providers.appleMusicSongID { self.appleMusicMoved(to: songID) }
                if self.appleMusicTime != position { self.appleMusicTime = position }
                if self.appleMusicIsPlaying != playing { self.appleMusicIsPlaying = playing }
                if self.appleMusicIsPlaying || self.player.audioFocus?.activeModule == .player {
                    self.publishAppleMusic()
                }
                if self.appleMusicIsPlaying {
                    let current = ListeningSample(position: self.appleMusicTime)
                    if let previous {
                        self.player.listeningHistory.record(from: previous, to: current, rate: 1)
                    }
                    previous = current
                } else {
                    previous = nil
                }
                // Paused, it only has to notice the song starting again somewhere else, like the lock screen.
                try? await Task.sleep(for: .milliseconds(self.appleMusicIsPlaying ? 250 : 1000))
            }
        }
    }

    public let player: MusicAudioPlayer
    @ObservationIgnored public let vault: MusicVault
    @ObservationIgnored public let subsonic: OpenSubsonicClient
    @ObservationIgnored public let providers: MusicProviderManager
    @ObservationIgnored private let artworkCache: NSCache<NSUUID, NSData> = {
        let cache = NSCache<NSUUID, NSData>()
        cache.totalCostLimit = 16 * 1024 * 1024
        cache.countLimit = 128
        return cache
    }()
    /// Compact ≤ 200px JPEG thumbnails for HomeSnapshot persistence (observable via `coverThumbRevision`, Closing 48).
    private var coverThumbnails: [UUID: Data] = [:]
    public private(set) var coverThumbRevision = 0

    public init(
        vault: MusicVault,
        subsonic: OpenSubsonicClient = OpenSubsonicClient(),
        providers: MusicProviderManager = MusicProviderManager(),
        audioFocus: AudioTransportCoordinator? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.vault = vault
        self.subsonic = subsonic
        self.providers = providers
        self.player = MusicAudioPlayer(defaults: defaults)
        self.spotify = SpotifyPlayer(providers: providers)
        self.player.audioFocus = audioFocus
        spotify.onPlayback = { [weak self] playing, position in
            self?.spotifyPlaybackChanged(playing, position: position)
        }
        spotify.onChange = { [weak self] in self?.publishSpotify() }
        player.routeAction = { [weak self] action in self?.route(action) ?? false }
        player.onFocusLost = { [weak self] in
            self?.spotify.pause()
            if self?.appleMusicTrack != nil { self?.providers.pauseAppleMusic() }
        }
        self.player.onTrackFinished = { [weak self] in
            Task { @MainActor in
                await self?.advanceAfterFinish()
            }
        }
    }

    // MARK: Derived Library & Glance

    /// A name with something to see in it: not only spaces, zero-width or control characters.
    nonisolated static func hasVisibleName(_ track: MusicTrack) -> Bool {
        track.title.unicodeScalars.contains { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar) && !CharacterSet.controlCharacters.contains(scalar)
                && scalar.properties.generalCategory != .format
        }
    }

    /// A Spotify entry that can't be played: no visible name, or no `spotify:track:` link. An older sync could
    /// save these; they showed as a blank "Spotify · Spotify" row that did nothing (owner, 2026-12-15).
    nonisolated static func isBrokenSpotifyEntry(_ track: MusicTrack) -> Bool {
        guard track.source == .spotify else { return false }
        return !hasVisibleName(track) || track.sourceID.wholeMatch(of: /spotify:track:[A-Za-z0-9]{10,40}/) == nil
    }

    public var filteredTracks: [MusicTrack] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return catalog.tracks.filter { track in
            if let filter = selectedSourceFilter, track.source != filter { return false }
            guard !q.isEmpty else { return true }
            return track.title.lowercased().contains(q)
                || track.artist.lowercased().contains(q)
                || track.album.lowercased().contains(q)
        }
    }

    public var connections: [StreamingConnectionStatus] {
        // The sample shows the mockup's made-up services, never this phone's sign-ins.
        if isSample { return Self.sampleConnections }
        return providers.connectionStatuses(appleAuthorized: providers.appleMusicConnected(
            authorized: providers.isAppleMusicAuthorized(), hasSongs: songCount(from: .appleMusic) > 0))
    }

    var appleMusicRefused: Bool { !isSample && providers.isAppleMusicRefused() }

    static let sampleConnections = [MusicSourceKind.appleMusic, .spotify, .youTubeMusic].map {
        StreamingConnectionStatus(provider: $0, isConnected: true, scopesDescription: "")
    }

    /// What Connections says under Your files and each service.
    var fileCounts: (songs: Int, synced: Int) {
        if isSample { return (312, 40) }
        let uploads = catalog.tracks.filter { $0.source == .upload }
        return (uploads.count, uploads.filter { catalog.syncAllUploads || $0.syncAudio }.count)
    }

    func songCount(from source: MusicSourceKind) -> Int {
        isSample ? 2104 : catalog.tracks.filter { $0.source == source }.count
    }

    var connectedLibraryStatus: String? {
        if isSyncing { return "Syncing library…" }
        let services = connections.filter(\.isConnected).map(\.provider)
        if services.contains(.spotify) { return "Browse Spotify playlists in Music" }
        if !services.isEmpty { return services.map(\.displayName).joined(separator: ", ") + " connected" }
        if !catalog.servers.isEmpty { return "OpenSubsonic connected" }
        return nil
    }

    public var glance: ModuleGlance? {
        guard phase == .ready else { return nil }
        if let active = homeMusicItem?.playbackGlance { return active }
        if let latest = catalog.tracks.first {
            let suffix = catalog.tracks.count == 1 ? "" : " (+\(catalog.tracks.count - 1) more)"
            return ModuleGlance(lines: ["\(latest.title)\(suffix)"])
        }
        return ModuleGlance(lines: [connectedLibraryStatus ?? "Add music files or connect a service"], isQuiet: true)
    }

    public func cachedArtwork(for track: MusicTrack) -> Data? {
        guard !closed, let artID = track.artworkID else { return nil }
        return coverThumbnails[artID] ?? (artworkCache.object(forKey: artID as NSUUID) as Data?)
    }

    public func cachedCoverThumbnail(for track: MusicTrack) -> Data? {
        guard !closed, let artID = track.artworkID else { return nil }
        return coverThumbnails[artID]
    }

    public func artwork(for track: MusicTrack) async -> Data? {
        guard !closed, let artID = track.artworkID else { return nil }
        if let cached = artworkCache.object(forKey: artID as NSUUID) {
            if coverThumbnails[artID] == nil {
                let data = cached as Data
                Task { @MainActor [weak self] in
                    await self?.storeCoverThumbnail(data, for: artID)
                }
            }
            return cached as Data
        }
        if let loaded = await vault.loadArtwork(for: track) {
            guard !closed, !Task.isCancelled else { return nil }
            artworkCache.setObject(loaded as NSData, forKey: artID as NSUUID, cost: loaded.count)
            await storeCoverThumbnail(loaded, for: artID)
            return loaded
        }
        return nil
    }

    private func storeCoverThumbnail(_ data: Data, for artID: UUID) async {
        guard !closed, coverThumbnails[artID] == nil else { return }
        if let thumb = await Task.detached(priority: .utility, operation: { Self.downsampleCover(data) }).value {
            guard !closed else { return }
            coverThumbnails[artID] = thumb
            coverThumbRevision &+= 1
        }
    }

    /// Downsamples cover art of any size to a compact JPEG (max 200px) safe for `HomeSnapshot` (Closing 48).
    nonisolated public static func downsampleCover(_ data: Data, maxPixel: Int = 200) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return output as Data
    }

    // MARK: Lifecycle

    private func saveCatalog() async throws -> MusicCatalog {
        guard !isSample else { return catalog }
        return try await vault.saveCatalog(catalog)
    }

    #if DEBUG
    /// Called before any sample data goes in.
    func holdSample() {
        isSample = true
        catalogRead = UUID()
    }

    func showSampleQueue(_ tracks: [MusicTrack]) {
        queue = tracks
        queueIndex = 0
        if let first = tracks.first { player.showSample(first, at: 98) }
    }
    #endif

    public func load() async {
        guard !closed, !isSample, phase == .idle else { return }
        player.listeningHistory.prune()
        phase = .loading
        let read = UUID()
        catalogRead = read
        let loaded = (try? await vault.loadCatalog()) ?? MusicCatalog()
        guard !isSample else { return }
        guard catalogRead == read else { return }
        catalog = loaded
        keptTrackIDs = await vault.keptTrackIDs()
        await dropRemovedDownloads()
        // An earlier sync could save a Spotify entry with no name; it showed as a blank row that couldn't play.
        // Each is marked removed, so saving doesn't merge it back in from the copy on disk.
        if dropTracks(where: Self.isBrokenSpotifyEntry) { _ = try? await saveCatalog() }
        if catalogRead == read {
            phase = .ready
            await fulfillPendingPlay()
            if let first = homeMusicItem?.track, first.artworkID != nil, cachedCoverThumbnail(for: first) == nil {
                Task { @MainActor [weak self] in _ = await self?.artwork(for: first) }
            }
        }
    }

    private func fulfillPendingPlay() async {
        guard let trackID = pendingPlayTrackID else { return }
        pendingPlayTrackID = nil
        if let track = catalog.tracks.first(where: { $0.id == trackID }) {
            await play(track, in: catalog.tracks)
            requestedNowPlaying = true
        }
    }

    /// Resolve after loading, with one fresh read when the search hit came from a just-synced catalog.
    func trackForRequest(_ request: String) async -> MusicTrack? {
        guard let id = UUID(uuidString: request) else { return nil }
        if let track = catalog.tracks.first(where: { $0.id == id }) { return track }
        await reload()
        guard !Task.isCancelled else { return nil }
        return catalog.tracks.first { $0.id == id }
    }

    func playRequestedTrack() async {
        guard phase == .ready, let request = requestedItemID else { return }
        let track = await trackForRequest(request)
        guard !Task.isCancelled, requestedItemID == request else { return }
        defer { if requestedItemID == request { requestedItemID = nil } }
        guard let track else {
            notice = "This track is no longer available."
            return
        }
        await play(track)
    }

    public func reload() async {
        guard !closed, !isSample else { return }
        if phase == .idle { await load(); return }
        let read = UUID()
        catalogRead = read
        let before = catalog
        let loaded = try? await vault.loadCatalog()
        guard catalogRead == read else { return }
        if let loaded { catalog = catalog == before ? loaded : MusicCatalog.merged(loaded, catalog) }
        phase = .ready
        await fulfillPendingPlay()
    }

    public func close() async {
        closed = true
        catalogRead = UUID()
        requestedItemID = nil
        player.stop()
        stopAppleMusic()
        activeYouTubeTrack = nil
        stopSpotify()
        queue = []
        pendingPlayTrackID = nil
        artworkCache.removeAllObjects()
        coverThumbnails.removeAll()
        coverThumbRevision = 0
        catalog = MusicCatalog()
        keptTrackIDs = []
        lowDataDownload = nil
        failedDownloads = []
        await vault.close()
        isSample = false
        phase = .idle
    }

    public func selectTab(_ tab: MusicFilterTab) {
        activeTab = tab
        showingConnections = false
    }

    public var likedTracks: [MusicTrack] { catalog.tracks.filter(\.isLiked) }

    /// Songs without an album name aren't an album.
    public var albums: [MusicAlbum] {
        Dictionary(grouping: catalog.tracks.filter { !$0.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            "\($0.artist)\u{1F}\($0.album)"
        }
        .values.map { MusicAlbum(name: $0[0].album, artist: $0[0].artist, tracks: $0) }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: Importing Audio Files

    public func importFiles(_ urls: [URL]) async {
        guard !isSample else { return }
        guard !urls.isEmpty else { return }
        isImporting = true
        defer { isImporting = false }

        var importedCount = 0
        var lastError: String?

        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let meta = await ImportedAudioInfo.extract(from: url, fallbackFilename: url.lastPathComponent)
                _ = try await vault.importAudioFile(from: url, metadata: meta)
                importedCount += 1
            } catch {
                lastError = error.localizedDescription
            }
        }

        await reload()
        if let lastError, importedCount == 0 {
            notice = lastError
        } else if let lastError {
            notice = "Imported \(importedCount) file(s). One couldn't be imported: \(lastError)"
        }
    }

    public func toggleLike(_ track: MusicTrack) async {
        guard let index = catalog.tracks.firstIndex(where: { $0.id == track.id }) else { return }
        catalog.tracks[index].isLiked.toggle()
        catalog.tracks[index].updatedAt = Date()
        _ = try? await saveCatalog()
    }

    /// Toggles whether an uploaded track's audio file joins the sealed store sync (MUS-01, GAP-38).
    public func setSyncAudio(_ track: MusicTrack, on: Bool) async {
        guard track.source == .upload, let index = catalog.tracks.firstIndex(where: { $0.id == track.id }) else { return }
        let now = Date()
        catalog.tracks[index].syncAudio = on
        catalog.tracks[index].updatedAt = now
        if let blobID = UUID(uuidString: track.sourceID) {
            if on {
                catalog.removedAudioDates[blobID] = nil
            } else {
                catalog.removedAudioDates[blobID] = now
            }
        }
        _ = try? await saveCatalog()
    }

    /// Toggles syncing all uploaded audio files to the sealed store (MUS-01).
    public func setSyncAllUploads(_ on: Bool) async {
        let now = Date()
        catalog.syncAllUploads = on
        catalog.syncAllUpdatedAt = now
        for idx in catalog.tracks.indices where catalog.tracks[idx].source == .upload {
            catalog.tracks[idx].syncAudio = on
            catalog.tracks[idx].updatedAt = now
            if let blobID = UUID(uuidString: catalog.tracks[idx].sourceID) {
                catalog.removedAudioDates[blobID] = on ? nil : now
            }
        }
        _ = try? await saveCatalog()
    }

    public func deleteTrack(_ track: MusicTrack) async {
        let now = Date()
        if player.currentTrack?.id == track.id {
            player.stop()
        }
        queue.removeAll { $0.id == track.id }
        catalog.tracks.removeAll { $0.id == track.id }
        catalog.removedTrackDates[track.id] = now
        if track.source == .upload, let blobID = UUID(uuidString: track.sourceID) {
            catalog.removedAudioDates[blobID] = now
        }
        for idx in catalog.playlists.indices {
            catalog.playlists[idx].trackIDs.removeAll { $0 == track.id }
            catalog.playlists[idx].updatedAt = now
        }
        if track.source == .upload {
            await vault.deleteUploadedBlobs(for: track)
        }
        _ = try? await saveCatalog()
    }

    // MARK: Unified Playlists (Mix Any Source)

    public func createPlaylist(name: String, initialTrack: MusicTrack? = nil) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let now = Date()
        let playlist = MusicPlaylist(
            name: trimmed,
            trackIDs: initialTrack.map { [$0.id] } ?? [],
            updatedAt: now
        )
        catalog.playlists.insert(playlist, at: 0)
        _ = try? await saveCatalog()
    }

    public func add(_ track: MusicTrack, to playlistID: UUID) async {
        guard let idx = catalog.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if !catalog.playlists[idx].trackIDs.contains(track.id) {
            catalog.playlists[idx].trackIDs.append(track.id)
            catalog.playlists[idx].updatedAt = Date()
            _ = try? await saveCatalog()
        }
    }

    public func tracks(in playlist: MusicPlaylist) -> [MusicTrack] {
        let map = Dictionary(uniqueKeysWithValues: catalog.tracks.map { ($0.id, $0) })
        return playlist.trackIDs.compactMap { map[$0] }
    }

    public func renamePlaylist(_ id: UUID, to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await editPlaylist(id) { $0.name = trimmed }
    }

    /// Takes the song out of this playlist only; the song stays in the library.
    public func removeFromPlaylist(_ trackID: UUID, playlist id: UUID) async {
        await editPlaylist(id) { $0.trackIDs.removeAll { $0 == trackID } }
    }

    /// `offsets` and `destination` count the songs shown, as a list's drag reports them.
    public func movePlaylistTracks(_ id: UUID, from offsets: IndexSet, to destination: Int) async {
        guard let playlist = catalog.playlists.first(where: { $0.id == id }) else { return }
        var shown = tracks(in: playlist).map(\.id)
        guard offsets.allSatisfy(shown.indices.contains), (0...shown.count).contains(destination) else { return }
        let moved = offsets.map { shown[$0] }
        let insert = destination - offsets.filter { $0 < destination }.count
        for offset in offsets.reversed() { shown.remove(at: offset) }
        shown.insert(contentsOf: moved, at: insert)
        // Songs this device doesn't have yet aren't shown; keep them, after the rest.
        let hidden = playlist.trackIDs.filter { !shown.contains($0) }
        await editPlaylist(id) { $0.trackIDs = shown + hidden }
    }

    private func editPlaylist(_ id: UUID, _ change: (inout MusicPlaylist) -> Void) async {
        guard let index = catalog.playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&catalog.playlists[index])
        catalog.playlists[index].updatedAt = Date()
        _ = try? await saveCatalog()
    }

    public func deletePlaylist(_ playlist: MusicPlaylist) async {
        catalog.playlists.removeAll { $0.id == playlist.id }
        catalog.removedPlaylistDates[playlist.id] = Date()
        _ = try? await saveCatalog()
    }

    // MARK: Queue & Playback

    /// False when it couldn't start; `notice` says why.
    @discardableResult
    public func play(_ track: MusicTrack, in list: [MusicTrack]? = nil) async -> Bool {
        let sourceList = list ?? filteredTracks
        if let idx = sourceList.firstIndex(where: { $0.id == track.id }) {
            queue = sourceList
            queueIndex = idx
        } else {
            queue = [track]
            queueIndex = 0
        }
        return await startPlayback(of: track)
    }

    func playSpotifyPlaylist(_ playlist: SpotifyPlaylist) {
        player.pause()
        stopAppleMusic()
        activeYouTubeTrack = nil
        startSpotify(SpotifyPlaybackRequest(title: playlist.name, subtitle: "Spotify playlist", source: .playlist(playlist)))
    }

    public func playNext(_ track: MusicTrack) {
        guard !queue.isEmpty else {
            queue = [track]
            queueIndex = 0
            return
        }
        let insertIndex = min(queue.count, queueIndex + 1)
        queue.insert(track, at: insertIndex)
        addToAppleQueue(track, next: true)
    }

    private func addToAppleQueue(_ track: MusicTrack, next: Bool) {
        // At the end only while everything after the current song is Apple's, or it would jump the others.
        guard appleMusicTrack != nil, track.source == .appleMusic,
              next || queue.dropFirst(queueIndex + 1).allSatisfy({ $0.source == .appleMusic }) else { return }
        appleQueuedIDs.insert(track.id)
        Task { await providers.queueAppleMusicTrack(id: track.sourceID, next: next) }
    }

    /// Apple moved on by itself (the lock screen, or the end of a song).
    func appleMusicMoved(to songID: String) {
        guard let current = appleMusicTrack, current.sourceID != songID else { return }
        let matches = queue.indices.filter { queue[$0].sourceID == songID && appleQueuedIDs.contains(queue[$0].id) }
        guard let index = matches.first(where: { $0 > queueIndex }) ?? matches.first else { return }
        queueIndex = index
        appleMusicTrack = queue[index]
        publishAppleMusic()
    }

    /// Only reverse the reviewed insertion while the queue and playback position still match.
    public func unqueueForAsk(_ id: UUID, info: [String: String]) -> Bool {
        guard let index = info["index"].flatMap(Int.init), queue.indices.contains(index),
              queue[index].id == id, info["current"] == String(queueIndex),
              info["queue"] == queue.map({ $0.id.uuidString }).joined(separator: ","),
              index != queueIndex || (queue.count == 1 && player.currentTrack == nil
                  && activeYouTubeTrack == nil && spotify.request == nil && appleMusicTrack == nil) else { return false }
        queue.remove(at: index)
        return true
    }

    /// Plays a track or a playlist now, and says what was in the queue so it can be put back. `nil` when it's gone.
    public func playForAsk(_ id: UUID, isPlaylist: Bool) async -> [String: String]? {
        let list: [MusicTrack]
        if isPlaylist {
            guard let playlist = catalog.playlists.first(where: { $0.id == id }) else { return nil }
            list = playlist.trackIDs.compactMap { id in catalog.tracks.first { $0.id == id } }
        } else {
            list = catalog.tracks.filter { $0.id == id }
        }
        guard let first = list.first else { return nil }
        var info = ["queue": queue.map(\.id.uuidString).joined(separator: ","), "index": String(queueIndex)]
        let before = (queue: queue, index: queueIndex)
        let attempt = playAttempt + 1
        guard await play(first, in: list) else {
            // Something played by hand meanwhile keeps its own queue.
            guard attempt == playAttempt else { return ["problem": "Something else started playing."] }
            // Nothing is playing, so the queue that was there comes back.
            queue = before.queue
            queueIndex = before.index
            return ["problem": notice ?? "Music couldn’t play that."]
        }
        info["played"] = queue.map(\.id.uuidString).joined(separator: ",")
        return info
    }

    /// Stops what Ask started and puts the earlier queue back, while that queue is still the one Ask made.
    public func undoPlayForAsk(_ info: [String: String]) -> Bool {
        guard info["played"] == queue.map(\.id.uuidString).joined(separator: ",") else { return false }
        stopAppleMusic()
        stopSpotify()
        activeYouTubeTrack = nil
        player.stop()
        queue = (info["queue"] ?? "").split(separator: ",").compactMap { id in catalog.tracks.first { $0.id.uuidString == id } }
        queueIndex = min(max(info["index"].flatMap(Int.init) ?? 0, 0), max(queue.count - 1, 0))
        return true
    }

    public func enqueue(_ track: MusicTrack) {
        if queue.isEmpty && player.currentTrack == nil {
            Task { await play(track) }
        } else {
            addToAppleQueue(track, next: false)
            queue.append(track)
        }
    }

    /// A visible video reached its end. True means play it again. A closed or replaced player changes nothing.
    public func youTubeEnded(trackID: UUID) async -> Bool {
        guard activeYouTubeTrack?.id == trackID else { return false }
        if repeatMode == .one { return true }
        await skipNext()
        youTubeAutoplayID = activeYouTubeTrack.flatMap { $0.id == trackID ? nil : $0.id }
        return false
    }

    public func skipNext() async {
        guard !queue.isEmpty else { return }
        if isShuffled, queue.count > 1 {
            let candidates = queue.indices.filter { $0 != queueIndex }
            queueIndex = candidates.randomElement() ?? 0
        } else {
            let next = queueIndex + 1
            if next < queue.count {
                queueIndex = next
            } else if repeatMode == .all {
                queueIndex = 0
            } else {
                if appleMusicTrack != nil { stopAppleMusic() } else { player.stop() }
                return
            }
        }
        await startPlayback(of: queue[queueIndex])
    }

    public func skipPrevious() async {
        guard !queue.isEmpty else { return }
        if (appleMusicTrack != nil ? appleMusicTime : player.currentTime) > 3.0 {
            if appleMusicTrack != nil { seekAppleMusic(to: 0) } else { player.seek(to: 0) }
            return
        }
        let prev = queueIndex - 1
        if prev >= 0 {
            queueIndex = prev
            await startPlayback(of: queue[queueIndex])
        } else {
            if appleMusicTrack != nil { seekAppleMusic(to: 0) } else { player.seek(to: 0) }
        }
    }

    private func advanceAfterFinish() async {
        // A late "finished" from a file that another source has already replaced moves nothing.
        guard spotify.request == nil, activeYouTubeTrack == nil, appleMusicTrack == nil else { return }
        if repeatMode == .one, let current = player.currentTrack {
            await startPlayback(of: current)
            return
        }
        await skipNext()
    }

    /// Counts each start, so a slow one that fails can tell whether a newer one took its place.
    @ObservationIgnored private var playAttempt = 0

    @discardableResult
    private func startPlayback(of track: MusicTrack) async -> Bool {
        playAttempt += 1
        let attempt = playAttempt
        activeYouTubeTrack = nil
        youTubeAutoplayID = nil
        stopAppleMusic()
        if track.source != .spotify { stopSpotify() }
        switch track.source {
        case .upload:
            do {
                let playableURL = try await vault.preparePlayableFile(for: track)
                let art = await artwork(for: track)
                // Something chosen while this was being got ready keeps playing.
                guard !closed, !Task.isCancelled, attempt == playAttempt else { return false }
                player.playLocalFile(url: playableURL, track: track, artwork: art)
            } catch {
                if attempt == playAttempt { notice = error.localizedDescription }
                return false
            }
        case .openSubsonic:
            if await vault.hasKeptAudio(for: track.id) {
                do {
                    let file = try await vault.preparePlayableFile(for: track)
                    guard !closed, !Task.isCancelled, attempt == playAttempt else { return false }
                    player.playLocalFile(url: file, track: track, artwork: nil)
                    return true
                } catch {
                    // A kept copy that won't open is streamed instead.
                }
            }
            guard let serverID = track.serverID,
                  let server = catalog.servers.first(where: { $0.id == serverID }) else {
                notice = "The OpenSubsonic server for this track was removed."
                return false
            }
            do {
                let streamURL = try subsonic.streamURL(for: track, server: server)
                player.playStream(url: streamURL, track: track, artwork: nil)
                if let art = try? await subsonic.coverArtwork(for: track, server: server) {
                    guard !closed, !Task.isCancelled else { return false }
                    player.setArtwork(art, for: track.id)
                }
            } catch {
                notice = error.localizedDescription
                return false
            }
        case .appleMusic:
            player.stop()
            do {
                var following = repeatMode == .one || queue.isEmpty ? [] : Array(
                    queue.dropFirst(queueIndex + 1).prefix { $0.source == .appleMusic }.prefix(99))
                if isShuffled { following.shuffle() }
                appleQueuedIDs = Set(following.map(\.id) + [track.id])
                try await providers.playAppleMusicTrack(id: track.sourceID, then: following.map(\.sourceID))
                guard !closed, !Task.isCancelled, attempt == playAttempt else { return false }
                appleMusicTrack = track
                appleMusicTime = 0
                appleMusicIsPlaying = true
                publishAppleMusic()
                trackAppleMusicListening()
            } catch {
                notice = error.localizedDescription
                return false
            }
        case .spotify:
            player.pause()
            let following = queue.dropFirst(queueIndex + 1).prefix { $0.source == .spotify }
            let uris = [track.sourceID] + following.prefix(99).map(\.sourceID)
            startSpotify(SpotifyPlaybackRequest(title: track.title, subtitle: track.subtitle, source: .tracks(uris)))
        case .youTubeMusic:
            player.pause()
            activeYouTubeTrack = track
        }
        return true
    }

    // MARK: OpenSubsonic Servers

    public func addOpenSubsonicServer(name: String, baseURL: String, username: String, password: String) async {
        let server = OpenSubsonicServer(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await subsonic.ping(server: server, password: password)
            try subsonic.savePassword(password, for: server.id)
            var updated = server
            updated.lastSyncedAt = Date()
            updated.updatedAt = Date()
            catalog.servers.append(updated)
            let fetched = try await subsonic.fetchLibrary(server: updated, password: password)
            mergeRemoteTracks(fetched, source: .openSubsonic, serverID: updated.id)
            _ = try? await saveCatalog()
        } catch {
            notice = error.localizedDescription
        }
    }

    public func syncOpenSubsonicServer(_ server: OpenSubsonicServer) async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await updateOpenSubsonicServer(server)
        } catch {
            notice = error.localizedDescription
        }
    }

    func refreshOpenSubsonicServers() async -> RefreshOutcome {
        guard !catalog.servers.isEmpty, !isSyncing else { return .done }
        isSyncing = true
        defer { isSyncing = false }
        var outcome = RefreshOutcome.done
        for server in catalog.servers {
            do {
                try Task.checkCancellation()
                try await updateOpenSubsonicServer(server)
            } catch is CancellationError {
                return outcome
            } catch let error as URLError where error.code == .notConnectedToInternet {
                return .offline
            } catch {
                if outcome == .done {
                    outcome = .failed("Couldn’t refresh \(server.name). \(error.localizedDescription)")
                }
            }
        }
        return outcome
    }

    private func updateOpenSubsonicServer(_ server: OpenSubsonicServer) async throws {
        let fetched = try await subsonic.fetchLibrary(server: server)
        try Task.checkCancellation()
        guard let index = catalog.servers.firstIndex(where: { $0.id == server.id }) else { return }
        mergeRemoteTracks(fetched, source: .openSubsonic, serverID: server.id)
        catalog.servers[index].lastSyncedAt = Date()
        catalog.servers[index].updatedAt = Date()
        try await saveCatalog()
    }

    public func removeOpenSubsonicServer(_ server: OpenSubsonicServer) async {
        let now = Date()
        subsonic.deletePassword(for: server.id)
        catalog.servers.removeAll { $0.id == server.id }
        catalog.removedServerDates[server.id] = now
        for track in catalog.tracks where track.serverID == server.id {
            catalog.removedTrackDates[track.id] = now
            await vault.removeKeptAudio(for: track.id)
            keptTrackIDs.remove(track.id)
        }
        catalog.tracks.removeAll { $0.serverID == server.id }
        _ = try? await saveCatalog()
    }

    /// Asks each connected server's own search and adds what it finds to the library, so it can be played and kept.
    public func searchServers(_ query: String) async throws -> [MusicTrack] {
        var found: [MusicTrack] = []
        var failure: Error?
        for server in catalog.servers {
            do {
                let hits = try await subsonic.searchTracks(server: server, query: query)
                guard !closed, !Task.isCancelled, catalog.servers.contains(where: { $0.id == server.id }) else { continue }
                mergeRemoteTracks(hits, source: .openSubsonic, serverID: server.id)
                let ids = Set(hits.map(\.sourceID))
                found += catalog.tracks.filter { $0.serverID == server.id && ids.contains($0.sourceID) }
            } catch {
                failure = error
            }
        }
        if let failure, found.isEmpty { throw failure }
        if !found.isEmpty { _ = try? await saveCatalog() }
        return found
    }

    // MARK: Downloads

    /// Seals server songs on this iPhone. Ones already kept are skipped, so calling it again is the retry.
    public func dismissLowDataDownload() { lowDataDownload = nil }

    /// In Low Data Mode nothing comes down until the person says so (`anyway`).
    public func keep(_ tracks: [MusicTrack], anyway: Bool = false) async {
        lowDataDownload = nil
        guard downloadProgress == nil else { return }
        let wanted = tracks.filter { $0.source == .openSubsonic && !keptTrackIDs.contains($0.id) }
        failedDownloads = []
        guard !wanted.isEmpty else { return }
        if !anyway, await isLowDataMode() {
            lowDataDownload = wanted
            return
        }
        guard downloadProgress == nil, !closed else { return }
        defer { downloadProgress = nil }
        for (done, track) in wanted.enumerated() {
            guard !closed, !Task.isCancelled else { return }
            downloadProgress = (done, wanted.count)
            guard let server = catalog.servers.first(where: { $0.id == track.serverID }) else { continue }
            do {
                let data = try await subsonic.download(track, server: server)
                // Removed while it was coming down: keep nothing.
                guard !closed, catalog.servers.contains(where: { $0.id == server.id }) else { continue }
                try await vault.keepAudio(data, for: track)
                keptTrackIDs.insert(track.id)
            } catch {
                failedDownloads.append(track.id)
                notice = error.localizedDescription
            }
        }
    }

    /// Every song of this one's album on the same server.
    public func albumTracks(of track: MusicTrack) -> [MusicTrack] {
        guard !track.album.isEmpty else { return [track] }
        return catalog.tracks.filter { $0.source == track.source && $0.serverID == track.serverID && $0.album == track.album }
    }

    /// A server or song removed on another device takes its kept copy here with it. Only ones marked removed:
    /// a catalog that failed to open must not cost every download.
    func dropRemovedDownloads() async {
        for id in keptTrackIDs where catalog.removedTrackDates[id] != nil && !catalog.tracks.contains(where: { $0.id == id }) {
            await vault.removeKeptAudio(for: id)
            keptTrackIDs.remove(id)
        }
    }

    public func removeDownloads(_ tracks: [MusicTrack]) async {
        for track in tracks where keptTrackIDs.contains(track.id) {
            await vault.removeKeptAudio(for: track.id)
            keptTrackIDs.remove(track.id)
        }
    }

    // MARK: Connected Streaming Accounts

    public func connectAppleMusic() async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let epoch = connectionEpoch[.appleMusic]
            let fetched = try await providers.requestAppleMusicAccessAndFetch()
            guard !closed, epoch == connectionEpoch[.appleMusic] else { return }
            providers.setAppleMusicDisconnected(false)
            mergeRemoteTracks(fetched, source: .appleMusic)
            _ = try? await saveCatalog()
        } catch {
            notice = error.localizedDescription
        }
    }

    /// Forgets the songs Totality kept from Apple Music. The permission itself is iPhone Settings'.
    public func disconnectAppleMusic() async {
        connectionEpoch[.appleMusic, default: 0] += 1
        stopAppleMusic()
        providers.setAppleMusicDisconnected(true)
        queue.removeAll { $0.source == .appleMusic }
        queueIndex = min(queueIndex, max(0, queue.count - 1))
        dropTracks { $0.source == .appleMusic }
        _ = try? await saveCatalog()
        notice = "Totality forgot your Apple Music songs. The permission itself is in iPhone Settings."
    }

    public func syncSpotify() async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let epoch = connectionEpoch[.spotify]
            let fetched = try await providers.fetchSpotifySavedTracks()
            guard !closed, epoch == connectionEpoch[.spotify] else { return }
            mergeRemoteTracks(fetched, source: .spotify)
            _ = try? await saveCatalog()
        } catch {
            notice = error.localizedDescription
        }
    }

    public func disconnectSpotify() async {
        // Pause first and wait: once the sign-in is gone, Spotify can't be told to stop.
        // Always, even when nothing's playing now: a Stop's pause may still be on its way.
        connectionEpoch[.spotify, default: 0] += 1
        spotifySample = nil
        await spotify.stopAndWait()
        providers.disconnectSpotify()
        let now = Date()
        for track in catalog.tracks where track.source == .spotify {
            catalog.removedTrackDates[track.id] = now
        }
        catalog.tracks.removeAll { $0.source == .spotify }
        _ = try? await saveCatalog()
    }

    public func syncYouTubeMusic() async {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let epoch = connectionEpoch[.youTubeMusic]
            let fetched = try await providers.fetchYouTubeLikedTracks()
            guard !closed, epoch == connectionEpoch[.youTubeMusic] else { return }
            mergeRemoteTracks(fetched, source: .youTubeMusic)
            _ = try? await saveCatalog()
        } catch {
            notice = error.localizedDescription
        }
    }

    public func disconnectYouTubeMusic() async {
        connectionEpoch[.youTubeMusic, default: 0] += 1
        providers.disconnectYouTubeMusic()
        let now = Date()
        for track in catalog.tracks where track.source == .youTubeMusic {
            catalog.removedTrackDates[track.id] = now
        }
        catalog.tracks.removeAll { $0.source == .youTubeMusic }
        _ = try? await saveCatalog()
    }

    /// Removes tracks and marks each removed, so a save's merge with the stored catalog keeps them gone.
    @discardableResult
    private func dropTracks(where broken: (MusicTrack) -> Bool) -> Bool {
        let now = Date()
        let gone = catalog.tracks.filter(broken)
        for track in gone { catalog.removedTrackDates[track.id] = now }
        catalog.tracks.removeAll(where: broken)
        return !gone.isEmpty
    }

    private func mergeRemoteTracks(_ fetched: [MusicTrack], source: MusicSourceKind, serverID: UUID? = nil) {
        // Drop entries a provider sent with no name, which can't be played (an empty Spotify row), first, so a
        // corrected copy of the same song can come in below.
        dropTracks { $0.source == source && (!Self.hasVisibleName($0) || Self.isBrokenSpotifyEntry($0)) }
        var existingKeys = Dictionary(
            catalog.tracks
                .filter { $0.source == source && (serverID == nil || $0.serverID == serverID) }
                .map { ("\($0.source.rawValue):\($0.sourceID)", $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        for item in fetched where Self.hasVisibleName(item) && !Self.isBrokenSpotifyEntry(item) {
            let key = "\(item.source.rawValue):\(item.sourceID)"
            if existingKeys[key] == nil {
                catalog.tracks.append(item)
                existingKeys[key] = item.id
            }
        }
    }

    // MARK: Spotify & now playing

    private func publishAppleMusic() {
        guard let track = appleMusicTrack, let playing = nowPlaying else { return }
        player.publishExternal(NowPlayingSummary(
            module: .player, title: track.title, subtitle: track.subtitle, badge: .appleMusic,
            isPlaying: playing.isPlaying, progress: playing.progress, handlesSystemControls: false
        ))
    }

    private func stopAppleMusic() {
        guard appleMusicTrack != nil else { return }
        providers.pauseAppleMusic()
        appleMusicListeningTask?.cancel()
        appleMusicListeningTask = nil
        appleMusicTrack = nil
        appleMusicIsPlaying = false
        player.publishExternal(nil)
    }

    func seekAppleMusic(to progress: Double) {
        guard let track = appleMusicTrack, track.duration > 0 else { return }
        appleMusicTime = progress * track.duration
        providers.seekAppleMusic(to: appleMusicTime)
    }

    private func startSpotify(_ request: SpotifyPlaybackRequest) {
        // Spotify takes over from Music's own player, so its Now Playing card and lock-screen entry go.
        if player.currentTrack != nil { player.stop() }
        spotifySample = nil
        spotify.play(request)
        spotifyStartID = request.id
    }

    private func stopSpotify() {
        guard spotify.request != nil else { return }
        spotifySample = nil
        spotify.stop()
    }

    private func publishSpotify() {
        guard let request = spotify.request else {
            player.publishExternal(nil)
            return
        }
        player.publishExternal(NowPlayingSummary(
            module: .player,
            title: spotify.track?.title ?? request.title,
            subtitle: spotify.track?.subtitle ?? request.subtitle,
            badge: .spotify,
            isPlaying: spotify.isPlaying,
            progress: spotify.progress,
            canSkipForward: spotify.canNext,
            canSkipBackward: spotify.canPrevious,
            handlesSystemControls: false
        ))
    }

    /// Sends app-wide transport controls to Spotify while it's playing, and skips to the queue otherwise.
    private func route(_ action: AudioTransportCoordinator.Action) -> Bool {
        if spotify.request != nil {
            switch action {
            case .togglePlayPause: spotify.togglePlay()
            case .skipForward: spotify.next()
            case .skipBackward: spotify.previous()
            case .stop: stopSpotify()
            }
            return true
        }
        if appleMusicTrack != nil {
            switch action {
            case .togglePlayPause: togglePlayback()
            case .skipForward: Task { await skipNext() }
            case .skipBackward: Task { await skipPrevious() }
            case .stop: stopAppleMusic()
            }
            return true
        }
        switch action {
        case .skipForward: Task { await skipNext() }
        case .skipBackward: Task { await skipPrevious() }
        case .togglePlayPause, .stop: return false
        }
        return true
    }

    /// Whatever Music is playing, from any source, for its cards, bar and Home tile.
    public var nowPlaying: MusicNowPlaying? {
        if let request = spotify.request {
            return MusicNowPlaying(
                title: spotify.track?.title ?? request.title,
                subtitle: spotify.track?.subtitle ?? (request.subtitle == "Spotify playlist" ? "" : request.subtitle),
                sourceName: MusicSourceKind.spotify.displayName,
                systemImage: MusicSourceKind.spotify.systemImage,
                isPlaying: spotify.isPlaying,
                progress: spotify.progress,
                currentTime: spotify.position,
                duration: spotify.duration,
                artworkURL: spotify.track?.artwork ?? request.artwork,
                isSpotify: true
            )
        }
        guard let track = appleMusicTrack ?? player.currentTrack else { return nil }
        let apple = track.source == .appleMusic
        return MusicNowPlaying(
            title: track.title,
            subtitle: track.subtitle == track.source.displayName ? "" : track.subtitle,
            sourceName: track.source.displayName,
            systemImage: track.source.systemImage,
            isPlaying: apple ? appleMusicIsPlaying : player.isPlaying,
            progress: apple && track.duration > 0 ? min(1, appleMusicTime / track.duration) : player.progress,
            currentTime: apple ? appleMusicTime : player.currentTime,
            duration: apple ? track.duration : player.duration,
            artworkURL: nil,
            isSpotify: false
        )
    }

    /// Explicitly resumes playback without ever pausing if something is already playing.
    public func resumePlayback() {
        if spotify.request != nil {
            if !spotify.isPlaying { spotify.togglePlay() }
        } else if appleMusicTrack != nil {
            guard !appleMusicIsPlaying else { return }
            Task {
                do {
                    try await providers.resumeAppleMusic()
                    if appleMusicTrack != nil { trackAppleMusicListening() }
                } catch { notice = error.localizedDescription }
            }
        } else if let track = player.currentTrack, !player.canResume {
            Task { await play(track, in: queue) }
        } else if !player.isPlaying {
            player.togglePause()
        }
    }

    public func togglePlayback() {
        if spotify.request != nil {
            spotify.togglePlay()
        } else if appleMusicTrack != nil {
            if appleMusicIsPlaying {
                providers.pauseAppleMusic()
            } else {
                Task {
                    do {
                        try await providers.resumeAppleMusic()
                        if appleMusicTrack != nil { trackAppleMusicListening() }
                    } catch { notice = error.localizedDescription }
                }
            }
        } else if let track = player.currentTrack, !player.canResume {
            // It never started, so pressing play tries again from the beginning.
            Task { await play(track, in: queue) }
        } else {
            player.togglePause()
        }
    }

    public func skipForward() async {
        if spotify.request != nil { spotify.next() } else { await skipNext() }
    }

    public func skipBackward() async {
        if spotify.request != nil { spotify.previous() } else { await skipPrevious() }
    }

}

/// Registry entry for Music so Universal Search & ModuleRegistry work without cross-module imports.
public struct MusicModule: ContentHandler, ModuleSearcher {
    public let module: ModuleID = .player
    public let kinds: Set<ContentKind> = [.musicCatalog]
    private let vault: MusicVault
    public init(vault: MusicVault) {
        self.vault = vault
    }

    public func search(_ query: String) async throws -> [SearchHit] {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return [] }
        try Task.checkCancellation()
        let catalog = try await vault.loadCatalog()
        let playlists = try catalog.playlists.compactMap { playlist -> SearchHit? in
            try Task.checkCancellation()
            guard terms.allSatisfy({ SearchText.find($0, in: playlist.name) != nil }) else { return nil }
            return SearchHit(module: .player, itemID: "playlist:\(playlist.id.uuidString)",
                             title: playlist.name, detail: "Playlist", date: playlist.updatedAt)
        }
        return try playlists + catalog.tracks.compactMap { track in
            try Task.checkCancellation()
            let text = "\(track.title) \(track.artist) \(track.album) \(track.source.displayName)"
            guard terms.allSatisfy({ SearchText.find($0, in: text) != nil }) else { return nil }
            return SearchHit(
                module: .player,
                itemID: track.id.uuidString,
                title: track.title,
                detail: track.subtitleAndSource,
                date: track.addedAt
            )
        }
    }

}
