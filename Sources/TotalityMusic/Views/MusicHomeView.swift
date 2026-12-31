import AuthenticationServices
import ImageIO
import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers
import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Full Music screen (`ModuleID.player`): encrypted uploads, OpenSubsonic servers, mixed-source
/// playlists, Apple Music / Spotify / YouTube Music connections, mini-player, and Now Playing sheet.
public struct MusicHomeView: View {
    @Bindable private var model: MusicModel
    private let onClose: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @State private var refresher = Refresher()
    @State private var showingImporter = false
    @State private var showingNewPlaylist = false
    @State private var showingNewSpotifyPlaylist = false
    @State private var newSpotifyPlaylistName = ""
    @State private var creatingSpotifyPlaylist = false
    @State private var spotifyTrackToAdd: MusicTrack?
    @State private var newPlaylistName = ""
    @State private var pendingTrackForPlaylist: MusicTrack?
    @State private var trackToDelete: MusicTrack?
    @State private var selectedPlaylist: MusicPlaylist?
    @State private var submittedSpotifySearch: String?
    @State private var spotifySearchAttempt = 0
    @State private var spotifySearchResults: [MusicTrack] = []
    @State private var spotifySearchError: String?
    @State private var loadingSpotifySearch = false
    @State private var selectedSpotifyPlaylist: SpotifyPlaylist?
    @State private var spotifyPlaylistToPlay: SpotifyPlaylist?
    @State private var spotifyPlaylistTrackToPlay: (track: MusicTrack, queue: [MusicTrack])?
    @State private var spotifyPlaylists: [SpotifyPlaylist] = []
    @State private var spotifyPlaylistIssue: String?
    @State private var spotifyPlaylistLoad: Task<RefreshOutcome, Never>?
    @State private var showingNowPlaying = false
    @State private var selectedAlbum: String?
    @State private var showingQueue = false
    @State private var showingSpotifyPlayer = false
    @State private var pendingPlayerTrack: (track: MusicTrack, queue: [MusicTrack])?
    @State private var pendingTrackShare: (() -> Void)?
    @State private var miniArtwork: CGImage?
    @State private var showingSearch = false
    @State private var editingPlaylist = false
    @State private var sharingItem: MusicShareItem?
    @FocusState private var searchFocused: Bool
    @Environment(\.isOffline) private var isOffline

    public init(model: MusicModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: 0) {
                pageTop
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Metric.tileGap) {
                        pageContent(theme: theme)
                    }
                    .padding(Space.s4)
                }
                .pullsToRefresh(with: refresher)

                if let problem = model.player.errorMessage, model.nowPlaying?.isSpotify != true {
                    StateBanner(problem, systemImage: "exclamationmark.triangle")
                        .padding(.horizontal, Space.s4)
                }
                if let playing = model.nowPlaying {
                    miniPlayer(playing, theme: theme)
                }
            }
            .clearsBottomBar()
            .background(Backdrop())
            .navigationBarBackButtonHidden(true)
            .sheet(isPresented: $showingQueue, onDismiss: {
                playPendingSelection()
            }) {
                MusicQueueSheet(model: model, onClose: { showingQueue = false }, onPlay: { track in
                    pendingPlayerTrack = (track, model.queue)
                    showingQueue = false
                })
            }
            .sheet(isPresented: Bindable(model).showingConnections) {
                MusicConnectionsSheet(model: model) { model.showingConnections = false }
            }
            .trackSharePreview($sharingItem, model: model) { $0() }
            .picksFiles(isPresented: $showingImporter, types: Self.supportedAudioTypes, multiple: true) { urls in
                Task { await model.importFiles(urls) }
            }
            .coversScreen(isPresented: $showingNowPlaying, onDismiss: {
                finishTrackShare()
                playPendingSelection()
            }) {
                NowPlayingSheet(model: model, onClose: { showingNowPlaying = false }, onShareHandoff: { handoff in
                    pendingTrackShare = handoff
                    showingNowPlaying = false
                }) { track in
                    let queue = model.queue
                    switch track.source {
                    case .spotify, .youTubeMusic:
                        // These providers present their own player sheets from Music.
                        pendingPlayerTrack = (track, queue)
                        showingNowPlaying = false
                    default:
                        Task { await model.play(track, in: queue) }
                    }
                }
                .edgeSwipeBack { showingNowPlaying = false }
            }
            .sheet(item: $selectedSpotifyPlaylist, onDismiss: {
                if let playlist = spotifyPlaylistToPlay {
                    spotifyPlaylistToPlay = nil
                    model.playSpotifyPlaylist(playlist)
                } else if let selection = spotifyPlaylistTrackToPlay {
                    spotifyPlaylistTrackToPlay = nil
                    Task { await model.play(selection.track, in: selection.queue) }
                }
            }) { playlist in
                SpotifyPlaylistSheet(model: model, playlist: playlist) {
                    spotifyPlaylistToPlay = playlist
                    selectedSpotifyPlaylist = nil
                } onTrack: { track, queue in
                    spotifyPlaylistTrackToPlay = (track, queue)
                    selectedSpotifyPlaylist = nil
                }
            }
            .sheet(isPresented: $showingSpotifyPlayer, onDismiss: finishTrackShare) {
                SpotifyPlayerSheet(model: model, onClose: { showingSpotifyPlayer = false }) { handoff in
                    pendingTrackShare = handoff
                    showingSpotifyPlayer = false
                }
            }
            .onChange(of: model.spotifyStartID) { _, started in
                if started != nil { showingSpotifyPlayer = true }
            }
            .sheet(item: Bindable(model).activeYouTubeTrack, onDismiss: finishTrackShare) { track in
                YouTubeTrackPlayerSheet(model: model, track: track) { position, rate in
                    model.youTubePlaybackSample(position: position, rate: rate, trackID: track.id)
                } onEnded: {
                    await model.youTubeEnded(trackID: track.id)
                } onClose: {
                    model.activeYouTubeTrack = nil
                } onShareHandoff: { handoff in
                    pendingTrackShare = handoff
                    model.activeYouTubeTrack = nil
                }
            }
            .confirmsPermanentDelete(
                $trackToDelete, title: { "Delete “\($0.title)” permanently?" },
                detail: { _ in "It leaves your library and playlists on every device. This can’t be undone." }
            ) { track in Task { await model.deleteTrack(track) } }
            .sheet(item: $pendingTrackForPlaylist) { track in
                PlaylistPickerSheet(model: model, track: track) {
                    pendingTrackForPlaylist = nil
                }
            }
            .sheet(item: $spotifyTrackToAdd) { track in
                SpotifyAddToPlaylistSheet(providers: model.providers, track: track)
            }
            .alert("New Spotify playlist", isPresented: $showingNewSpotifyPlaylist) {
                TextField("Playlist name", text: $newSpotifyPlaylistName)
                Button("Cancel", role: .cancel) { newSpotifyPlaylistName = "" }
                Button("Create private playlist") {
                    let name = newSpotifyPlaylistName
                    newSpotifyPlaylistName = ""
                    Task { await createSpotifyPlaylist(name) }
                }
                .disabled(newSpotifyPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("New playlist", isPresented: $showingNewPlaylist) {
                TextField("Playlist name", text: $newPlaylistName)
                Button("Cancel", role: .cancel) { newPlaylistName = "" }
                Button("Create") {
                    let name = newPlaylistName
                    newPlaylistName = ""
                    Task { await model.createPlaylist(name: name) }
                }
            }
            .alert("Low Data Mode is on", isPresented: Binding(
                get: { model.lowDataDownload != nil },
                set: { if !$0 { model.dismissLowDataDownload() } }
            ), presenting: model.lowDataDownload) { waiting in
                Button("Download") { Task { await model.keep(waiting, anyway: true) } }
                Button("Cancel", role: .cancel) { model.dismissLowDataDownload() }
            }
            .alert("Music", isPresented: Binding(
                get: { !showingNowPlaying && !model.showingConnections && model.notice != nil },
                set: { if !$0 && !showingNowPlaying { model.notice = nil } }
            )) {
                Button("OK", role: .cancel) { model.notice = nil }
            } message: {
                Text(model.notice ?? "")
            }
        }
        .edgeSwipeBack(backAction)
        #if DEBUG
        .onChange(of: model.debugRoute, initial: true) { _, route in openSample(route) }
        #endif
        .onHomeShortcut(.liked, ready: model.phase == .ready) {
            model.searchQuery = ""
            showingSearch = false
            selectedPlaylist = nil
            model.selectTab(.liked)
        }
        .onHomeShortcut(.upNext, ready: model.phase == .ready) { showingQueue = true }
        .onChange(of: model.phase, initial: true) { _, phase in
            if phase == .ready { openRequestedPlayerIfNeeded() }
        }
        .onChange(of: model.requestedPlayerTrackID) { _, _ in
            if model.phase == .ready { openRequestedPlayerIfNeeded() }
        }
        .onChange(of: model.requestedNowPlaying) { _, _ in
            if model.phase == .ready { openRequestedPlayerIfNeeded() }
        }
        .task(id: ObjectIdentifier(model)) {
            refresher.add("music") {
                await model.reload()
                let spotify = spotifyConnected ? await loadSpotifyPlaylists() : .done
                let servers = await model.refreshOpenSubsonicServers()
                if spotify == .offline || servers == .offline { return .offline }
                return spotify == .done ? servers : spotify
            }
            await model.load()
        }
        .onDisappear {
            refresher.remove("music")
            spotifyPlaylistLoad?.cancel()
        }
        .task(id: spotifyConnected) {
            if spotifyConnected {
                await loadSpotifyPlaylists()
            } else {
                spotifyPlaylistLoad?.cancel()
                spotifyPlaylists = []
                spotifyPlaylistIssue = nil
            }
        }
        .task(id: scenePhase == .active && model.phase == .ready ? model.requestedItemID : nil) {
            guard scenePhase == .active else { return }
            if model.phase == .ready, let request = model.requestedItemID, request.hasPrefix("playlist:") {
                let id = UUID(uuidString: String(request.dropFirst("playlist:".count)))
                if !model.catalog.playlists.contains(where: { $0.id == id }) {
                    await model.reload()
                }
                guard !Task.isCancelled, model.requestedItemID == request else { return }
                selectedPlaylist = model.catalog.playlists.first { $0.id == id }
                model.requestedItemID = nil
                if selectedPlaylist == nil { model.notice = "This playlist is no longer available." }
            } else {
                await model.playRequestedTrack()
            }
        }
    }

    #if DEBUG
    private func openSample(_ route: String?) {
        switch route {
        case "player": showingNowPlaying = true
        case "mqueue": showingQueue = true
        case "playlists": model.selectTab(.playlists)
        case "liked": model.selectTab(.liked)
        case "playlist": selectedPlaylist = model.catalog.playlists.first
        case "music-search":
            model.searchQuery = "pines"
            showingSearch = true
        case "connections": model.showingConnections = true
        default: break
        }
    }
    #endif

    private func playPendingSelection() {
        guard let selection = pendingPlayerTrack else { return }
        pendingPlayerTrack = nil
        Task { await model.play(selection.track, in: selection.queue) }
    }

    /// Consumes a one-shot open request from the Music Home tile (HOME-06).
    private func openRequestedPlayerIfNeeded() {
        guard let request = model.takeRequestedPlayer() else { return }
        if let trackID = request.trackID,
           let track = model.catalog.tracks.first(where: { $0.id == trackID }) {
            Task {
                await model.play(track, in: model.catalog.tracks)
                switch track.source {
                case .spotify: showingSpotifyPlayer = true
                case .youTubeMusic: break // YouTube opens its sheet via activeYouTubeTrack.
                default: showingNowPlaying = true
                }
            }
        } else if request.nowPlaying, let playing = model.nowPlaying {
            if playing.isSpotify { showingSpotifyPlayer = true } else { showingNowPlaying = true }
        }
    }

    private func finishTrackShare() {
        let handoff = pendingTrackShare
        pendingTrackShare = nil
        handoff?()
    }

    static var supportedAudioTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        for ext in ["flac", "alac", "m4a", "opus", "ogg"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        return types
    }

    // MARK: Pages

    private enum Page: Equatable {
        case front, search, playlist(MusicPlaylist), playlists, liked, albums, album(MusicAlbum)
    }

    private var page: Page {
        if showingSearch || searching { return .search }
        if let selectedPlaylist {
            // Renames and reorders are read from the model; the value here is only the one that was tapped.
            return .playlist(model.catalog.playlists.first { $0.id == selectedPlaylist.id } ?? selectedPlaylist)
        }
        switch model.activeTab {
        case .library: return .front
        case .playlists: return .playlists
        case .liked: return .liked
        case .albums:
            if let album = model.albums.first(where: { $0.id == selectedAlbum }) { return .album(album) }
            return .albums
        }
    }

    private var backAction: (() -> Void)? {
        switch page {
        case .front: onClose
        case .search: {
            showingSearch = false
            model.searchQuery = ""
        }
        case .playlist: { selectedPlaylist = nil }
        case .album: { selectedAlbum = nil }
        case .playlists, .liked, .albums: { model.selectTab(.library) }
        }
    }

    private var isFirstRun: Bool {
        model.phase == .ready && model.catalog.tracks.isEmpty && model.catalog.playlists.isEmpty
            && model.catalog.servers.isEmpty && model.selectedSourceFilter == nil
            && !model.connections.contains(where: \.isConnected)
    }

    @ViewBuilder
    private var pageTop: some View {
        let back: () -> Void = { backAction?() }
        Group {
            switch page {
            case .front:
                HStack(spacing: Space.s2) {
                    ScreenTitle("Music")
                    addMenu
                    moreMenu
                }
            case .search:
                PageBar(onBack: back) { PageBarTitle("Search music") } trailing: {}
            case .playlist(let playlist):
                PlaylistBar(model: model, playlist: playlist, editing: $editingPlaylist, onBack: back) {
                    selectedPlaylist = nil
                }
            case .playlists:
                ModuleHeader("Playlists", backTitle: "Back to Library", onBack: back) { playlistAddMenu }
            case .liked:
                ModuleHeader("Liked", backTitle: "Back to Library", onBack: back) { EmptyView() }
            case .albums:
                ModuleHeader("Albums", backTitle: "Back to Library", onBack: back) { EmptyView() }
            case .album(let album):
                PageBar(onBack: back) { PageBarTitle(album.name, detail: album.artist) } trailing: {}
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)

        if isOffline {
            OfflineLine()
        } else if refresher.problem != nil || model.sampleRefreshFailed {
            FailedRefreshCard(hasSaved: !model.catalog.tracks.isEmpty, refresher: refresher)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
        }

        if page == .search {
            SearchBox("Songs, artists, albums", text: Bindable(model).searchQuery)
                .focused($searchFocused)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                .onAppear { if !searching { searchFocused = true } }
        } else if page == .front, !isFirstRun {
            SearchBoxButton("Songs, artists, albums") { showingSearch = true }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s3)
            pills
        }
    }

    private var addMenu: some View {
        HeaderMenu("Add", systemImage: "plus") {
            Button("Add audio files", systemImage: "square.and.arrow.up") { showingImporter = true }
            Button("New playlist", systemImage: "music.note.list") { showingNewPlaylist = true }
            Button("Connect a service", systemImage: "link") { model.showingConnections = true }
        }
    }

    private var moreMenu: some View {
        HeaderMenu("More", systemImage: "ellipsis") {
            Button("Up next", systemImage: "list.bullet") { showingQueue = true }
            Button("Refresh library", systemImage: "arrow.clockwise") { Task { await refresher.refresh(.pulled) } }
            Button("Connections", systemImage: "link") { model.showingConnections = true }
            Picker("Show", selection: Bindable(model).selectedSourceFilter) {
                Text("All sources").tag(MusicSourceKind?.none)
                ForEach(MusicSourceKind.allCases, id: \.self) { Text($0.displayName).tag(Optional($0)) }
            }
            .pickerStyle(.menu)
            AskTotalityMenuButton(context: AIAskContext(module: .player))
        }
    }

    private var playlistAddMenu: some View {
        HeaderMenu("Add a playlist", systemImage: "plus") {
            Button("New playlist", systemImage: "music.note.list") { showingNewPlaylist = true }
            if spotifyConnected {
                Button("New private Spotify playlist", systemImage: "plus") { showingNewSpotifyPlaylist = true }
                    .disabled(creatingSpotifyPlaylist)
                Button("Refresh Spotify playlists", systemImage: "arrow.clockwise") {
                    Task { await loadSpotifyPlaylists() }
                }
                .disabled(loadingSpotifyPlaylists)
            }
        }
    }

    private var pills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                HeaderPill("Library", isProminent: true) {}
                    .accessibilityAddTraits(.isSelected)
                HeaderPill("Playlists") { model.selectTab(.playlists) }
                HeaderPill("Liked", systemImage: "heart") { model.selectTab(.liked) }
                HeaderPill("Albums") {
                    selectedAlbum = nil
                    model.selectTab(.albums)
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
        }
        .scrollClipDisabled()
        .padding(.top, Space.s1)
    }

    private var searching: Bool {
        !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder
    private var sourceFilterChip: some View {
        if let source = model.selectedSourceFilter {
            HeaderPill("Only \(source.displayName)", systemImage: "xmark") { model.selectedSourceFilter = nil }
                .accessibilityHint("Shows every source")
        }
    }

    @ViewBuilder
    private func pageContent(theme: Theme) -> some View {
        switch page {
        case .front:
            sourceFilterChip
            if model.phase == .loading && model.catalog.tracks.isEmpty {
                LoadingCard("Music", status: "Loading")
            } else if isFirstRun {
                EmptyCard("Add your music", systemImage: "music.note") {
                    HeaderPill("Add files or a service", isProminent: true) { model.showingConnections = true }
                }
            } else {
                libraryContent(theme: theme)
                MusicWeekTile(history: model.player.listeningHistory)
            }
        case .search:
            sourceFilterChip
            libraryContent(theme: theme)
        case .playlist(let playlist):
            playlistContent(playlist)
        case .playlists:
            playlistsContent(theme: theme)
        case .liked:
            sourceFilterChip
            likedContent()
        case .albums:
            albumsContent()
        case .album(let album):
            trackList(album.tracks, queue: album.tracks)
        }
    }

    @ViewBuilder
    private func likedContent() -> some View {
        let liked = model.likedTracks.filter { model.selectedSourceFilter == nil || $0.source == model.selectedSourceFilter }
        if liked.isEmpty {
            EmptyCard("No liked songs yet", systemImage: "heart")
        } else {
            trackList(liked, queue: liked)
        }
    }

    @ViewBuilder
    private func albumsContent() -> some View {
        let albums = model.albums
        if albums.isEmpty {
            EmptyCard("No albums yet", systemImage: "square.stack")
        } else {
            MusicRowCard(items: albums) { album in
                MusicRow(title: album.name, detail: album.artist, action: { selectedAlbum = album.id }) {
                    TrackArtwork(model: model, track: album.tracks.first, name: album.name)
                } trailing: {}
            }
        }
    }

    private func trackList(_ tracks: [MusicTrack], queue: [MusicTrack]? = nil) -> some View {
        MusicRowCard(items: tracks) { trackRow($0, queue: queue) }
    }

    // MARK: Library

    private var spotifyConnected: Bool {
        // The sample's services are made up: nothing is asked of them, so none of them can fail.
        !model.isSample && model.connections.contains { $0.provider == .spotify && $0.isConnected }
    }

    @ViewBuilder
    private func libraryContent(theme: Theme) -> some View {
        Color.clear.frame(height: 0)
            .accessibilityHidden(true)
            .task(id: model.searchQuery) {
                let query = model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty, !model.catalog.servers.isEmpty else { return }
                try? await Task.sleep(for: Motion.askingPause)
                guard !Task.isCancelled else { return }
                // Offline, the library's own matches still show.
                _ = try? await model.searchServers(query)
            }

        if model.selectedSourceFilter == nil || model.selectedSourceFilter == .spotify,
           model.connections.contains(where: { $0.provider == .spotify && $0.isConnected }) {
            spotifySearchContent(theme: theme)
        }

        if let download = model.downloadProgress {
            HStack(spacing: Space.s3) {
                ProgressView()
                Text("Downloading \(download.done + 1) of \(download.total)")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .itemCard()
        }

        if model.isImporting || model.isSyncing {
            HStack(spacing: Space.s3) {
                ProgressView()
                Text(model.isImporting ? "Adding your music…" : "Syncing library…")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .itemCard()
        }

        let tracks = model.filteredTracks
        let searchingSpotify = spotifyConnected && searching
            && (model.selectedSourceFilter == nil || model.selectedSourceFilter == .spotify)
        if tracks.isEmpty {
            if !searchingSpotify { libraryEmptyState() }
        } else {
            trackList(tracks)
        }
    }

    private func libraryEmptyState() -> some View {
        let source = model.selectedSourceFilter
        let searching = !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasSourceTracks = model.catalog.tracks.contains { source == nil || $0.source == source }
        let connected = switch source {
        case .appleMusic: model.connections.contains { $0.provider == .appleMusic && $0.isConnected }
        case .spotify: model.connections.contains { $0.provider == .spotify && $0.isConnected }
        case .youTubeMusic: model.connections.contains { $0.provider == .youTubeMusic && $0.isConnected }
        case .openSubsonic: !model.catalog.servers.isEmpty
        default: true
        }
        let heading: String
        if let source, !connected {
            heading = "Connect \(source.displayName)"
        } else if searching && hasSourceTracks {
            heading = "No matching tracks"
        } else if spotifyConnected && source == .spotify {
            heading = model.isSyncing ? "Syncing library…" : "Spotify connected"
        } else if source == nil, let status = model.connectedLibraryStatus {
            heading = status
        } else if let source {
            heading = "No tracks in \(source.displayName)"
        } else {
            heading = "Your Music library is empty"
        }
        return EmptyCard(heading, systemImage: source?.systemImage ?? "music.note.list") {
            if searching && hasSourceTracks {
                HeaderPill("Clear search") { model.searchQuery = "" }
            } else if spotifyConnected && source == .spotify {
                HeaderPill("Spotify playlists") { model.selectTab(.playlists) }
            } else if source == .upload || source == nil {
                HeaderPill("Upload files", systemImage: "square.and.arrow.up", isProminent: true) { showingImporter = true }
                if source == nil {
                    HeaderPill("Connections") { model.showingConnections = true }
                }
            } else {
                HeaderPill("Connections", isProminent: !connected) { model.showingConnections = true }
            }
        }
    }

    @ViewBuilder
    private func spotifySearchContent(theme: Theme) -> some View {
        let query = model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("ON SPOTIFY")
                    .font(Typeface.micro)
                    .tracking(0.6)
                    .foregroundStyle(theme.textSecondary.color)
                if submittedSpotifySearch != query || loadingSpotifySearch {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if submittedSpotifySearch == query {
                    if loadingSpotifySearch {
                        EmptyView()
                    } else if let spotifySearchError {
                        Text(spotifySearchError).foregroundStyle(theme.textSecondary.color)
                    } else if spotifySearchResults.isEmpty {
                        Text("No Spotify tracks found.").foregroundStyle(theme.textSecondary.color)
                    }
                    if !spotifySearchResults.isEmpty {
                        MusicRowCard(items: spotifySearchResults) { track in
                            MusicRow(title: track.title, detail: track.rowDetail, action: {
                                Task { await model.play(track, in: spotifySearchResults) }
                            }) {
                                TrackArtwork(model: model, track: track)
                            } trailing: {
                                MusicRowMenu(name: track.title) {
                                    Button("Play next", systemImage: "forward.end") { model.playNext(track) }
                                    Button("Add to up next", systemImage: "list.bullet") { model.enqueue(track) }
                                    Button("Add to Spotify playlist", systemImage: "text.badge.plus") { spotifyTrackToAdd = track }
                                    Button("Share", systemImage: "square.and.arrow.up") { share(track) }
                                }
                            }
                        }
                    }
                }
            }
            .task(id: query) {
                // A short pause, so each letter typed doesn't send its own search.
                try? await Task.sleep(for: Motion.askingPause)
                guard !Task.isCancelled else { return }
                submittedSpotifySearch = query
                await loadSpotifySearch(query)
            }
        }
    }

    private func loadSpotifySearch(_ query: String) async {
        loadingSpotifySearch = true
        spotifySearchError = nil
        spotifySearchResults = []
        defer { if submittedSpotifySearch == query { loadingSpotifySearch = false } }
        do {
            let results = try await model.providers.searchSpotifyTracks(query)
            guard !Task.isCancelled, submittedSpotifySearch == query else { return }
            spotifySearchResults = results
        } catch {
            guard !Task.isCancelled, submittedSpotifySearch == query else { return }
            spotifySearchError = error.localizedDescription
        }
        loadingSpotifySearch = false
    }

    private func share(_ track: MusicTrack) {
        Task {
            if let item = await model.shareItem(for: track) {
                sharingItem = item
            } else {
                model.notice = "There’s no link to share for this song."
            }
        }
    }

    private func trackRow(
        _ track: MusicTrack, queue: [MusicTrack]? = nil, detail: String? = nil, playlist: UUID? = nil
    ) -> some View {
        let isActive = (model.appleMusicTrack ?? model.player.currentTrack)?.id == track.id
        let isPlaying = isActive && model.nowPlaying?.isPlaying == true
        return MusicRow(
            title: track.title, detail: detail ?? track.rowDetail,
            isDownloaded: model.keptTrackIDs.contains(track.id),
            action: {
                if isActive {
                    model.togglePlayback()
                } else {
                    Task { await model.play(track, in: queue) }
                }
            }
        ) {
            TrackArtwork(model: model, track: track)
                .overlay {
                    if isActive {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(Typeface.callout)
                            .foregroundStyle(Theme.current.accentOn.color)
                            .fixedIcon()
                            .padding(Space.s1)
                            .background(Theme.current.accent.color, in: Circle())
                    }
                }
        } trailing: {
            MusicRowMenu(name: track.title) {
                Button("Play next", systemImage: "forward.end") { model.playNext(track) }
                Button("Add to up next", systemImage: "list.bullet") { model.enqueue(track) }
                Button(track.isLiked ? "Unlike" : "Like", systemImage: track.isLiked ? "heart.slash" : "heart") {
                    Task { await model.toggleLike(track) }
                }
                Button("Add to a playlist", systemImage: "plus") { pendingTrackForPlaylist = track }
                if track.source == .upload {
                    Button(
                        track.syncAudio ? "Stop syncing to my devices" : "Sync to my devices",
                        systemImage: "arrow.triangle.2.circlepath"
                    ) { Task { await model.setSyncAudio(track, on: !track.syncAudio) } }
                }
                if track.source == .openSubsonic { downloadButtons(track) }
                if track.canShare {
                    Button("Share", systemImage: "square.and.arrow.up") { share(track) }
                }
                if let playlist {
                    Button("Remove from playlist", systemImage: "minus.circle") {
                        Task { await model.removeFromPlaylist(track.id, playlist: playlist) }
                    }
                }
                AskTotalityMenuButton(context: AIAskContext(id: track.id.uuidString, module: .player))
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) { trackToDelete = track }
            }
        }
    }

    @ViewBuilder
    private func downloadButtons(_ track: MusicTrack) -> some View {
        if model.keptTrackIDs.contains(track.id) {
            Button("Remove download", systemImage: "xmark.circle") { Task { await model.removeDownloads([track]) } }
        } else {
            Button(
                model.failedDownloads.contains(track.id) ? "Retry download" : "Keep on this iPhone",
                systemImage: "arrow.down.circle"
            ) { Task { await model.keep([track]) } }
        }
        if !track.album.isEmpty {
            Button("Download album", systemImage: "square.and.arrow.down.on.square") {
                Task { await model.keep(model.albumTracks(of: track)) }
            }
            if model.albumTracks(of: track).contains(where: { model.keptTrackIDs.contains($0.id) }) {
                Button("Remove album download", systemImage: "xmark.circle") {
                    Task { await model.removeDownloads(model.albumTracks(of: track)) }
                }
            }
        }
    }

    // MARK: Playlists

    @ViewBuilder
    private func playlistContent(_ playlist: MusicPlaylist) -> some View {
        let tracks = model.tracks(in: playlist)
        if tracks.isEmpty {
            EmptyCard("No tracks yet", systemImage: "music.note.list")
        } else if editingPlaylist {
            PlaylistEditList(model: model, playlist: playlist, tracks: tracks)
        } else {
            SideBySide(spacing: Space.s2) {
                HeaderPill("Play", systemImage: "play.fill", isProminent: true, expands: true) {
                    model.isShuffled = false
                    Task { await model.play(tracks[0], in: tracks) }
                }
                HeaderPill("Shuffle", systemImage: "shuffle", expands: true) {
                    model.isShuffled = true
                    if let first = tracks.randomElement() { Task { await model.play(first, in: tracks) } }
                }
            }
            MusicRowCard(items: tracks) { trackRow($0, queue: tracks, detail: $0.artist, playlist: playlist.id) }
        }
    }

    @ViewBuilder
    private func playlistsContent(theme: Theme) -> some View {
        if model.catalog.playlists.isEmpty {
            if !spotifyConnected {
                EmptyCard("No playlists yet", systemImage: "music.note.list") {
                    HeaderPill("New playlist", systemImage: "plus") { showingNewPlaylist = true }
                }
            }
        } else {
            MusicRowCard(items: model.catalog.playlists) { playlist in
                let tracks = model.tracks(in: playlist)
                MusicRow(title: playlist.name, detail: tracks.count == 1 ? "1 song" : "\(tracks.count) songs", action: {
                    editingPlaylist = false
                    selectedPlaylist = playlist
                }) {
                    TrackArtwork(model: model, track: tracks.first, name: playlist.name)
                } trailing: {}
            }
        }
        if spotifyConnected {
            spotifyPlaylistsContent()
        }
    }

    @ViewBuilder
    private func spotifyPlaylistsContent() -> some View {
        SectionLabel("Spotify")
        if loadingSpotifyPlaylists && spotifyPlaylists.isEmpty {
            LoadingCard("Spotify", status: "Loading")
        } else if let spotifyPlaylistIssue {
            StateBanner("Couldn’t load playlists", systemImage: "exclamationmark.triangle", detail: spotifyPlaylistIssue) {
                Task { await loadSpotifyPlaylists() }
            }
        } else if spotifyPlaylists.isEmpty {
            EmptyCard("No Spotify playlists", systemImage: "music.note.list")
        }
        if !spotifyPlaylists.isEmpty {
            MusicRowCard(items: spotifyPlaylists) { playlist in
                MusicRow(title: playlist.name, action: { selectedSpotifyPlaylist = playlist }) {
                    TrackArtwork(model: model, track: nil, name: playlist.name, url: playlist.artwork)
                } trailing: {}
            }
        }
    }

    private var loadingSpotifyPlaylists: Bool { spotifyPlaylistLoad != nil }

    private func createSpotifyPlaylist(_ name: String) async {
        guard !creatingSpotifyPlaylist else { return }
        creatingSpotifyPlaylist = true
        defer { creatingSpotifyPlaylist = false }
        do {
            let playlist = try await model.providers.createSpotifyPlaylist(name: name)
            spotifyPlaylists.removeAll { $0.id == playlist.id }
            spotifyPlaylists.insert(playlist, at: 0)
            spotifyPlaylistIssue = nil
        } catch {
            model.notice = error.localizedDescription
        }
    }

    @discardableResult
    private func loadSpotifyPlaylists() async -> RefreshOutcome {
        if let spotifyPlaylistLoad { return await spotifyPlaylistLoad.value }
        let load = Task { @MainActor () -> RefreshOutcome in
            do {
                let playlists = try await model.providers.fetchSpotifyPlaylists()
                try Task.checkCancellation()
                spotifyPlaylists = playlists
                spotifyPlaylistIssue = nil
                return .done
            } catch {
                guard !Task.isCancelled else { return .done }
                spotifyPlaylistIssue = error.localizedDescription
                if (error as? URLError)?.code == .notConnectedToInternet { return .offline }
                return .failed("Couldn’t refresh Spotify playlists. Pull down to try again.")
            }
        }
        spotifyPlaylistLoad = load
        defer { spotifyPlaylistLoad = nil }
        return await load.value
    }

    // MARK: Uploads & OpenSubsonic Servers Tab

    @ViewBuilder
    // MARK: Mini Player

    private func miniPlayer(_ playing: MusicNowPlaying, theme: Theme) -> some View {
        Button {
            if playing.isSpotify { showingSpotifyPlayer = true } else { showingNowPlaying = true }
        } label: {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(theme.accent.color)
                        .frame(width: max(0, proxy.size.width * playing.progress), height: Space.hairline * 2)
                }
                .frame(height: Space.hairline * 2)

                HStack(spacing: Space.s3) {
                    Group {
                        if playing.artworkURL == nil, !playing.isSpotify, let art = miniArtwork {
                            Image(decorative: art, scale: 1)
                                .resizable()
                                .scaledToFill()
                                .frame(width: Metric.headerButton, height: Metric.headerButton)
                                .clipShape(.rect(cornerRadius: Radius.sm, style: .continuous))
                                .accessibilityHidden(true)
                        } else {
                            TrackArtwork(
                                model: model,
                                track: playing.isSpotify ? nil : model.appleMusicTrack ?? model.player.currentTrack,
                                name: playing.title, url: playing.artworkURL
                            )
                        }
                    }
                    VStack(alignment: .leading, spacing: Space.s1 / 2) {
                        Text(playing.title)
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                        Text(playing.subtitle.isEmpty ? playing.sourceName : "\(playing.subtitle) · \(playing.sourceName)")
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button(action: model.togglePlayback) {
                        Image(systemName: playing.isPlaying ? "pause.fill" : "play.fill")
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedIcon()
                            .frame(width: Space.s6, height: Space.s6)
                            .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel(playing.isPlaying ? "Pause" : "Play")

                    Button {
                        Task { await model.skipForward() }
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedIcon()
                            .frame(width: Space.s6, height: Space.s6)
                            .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("Next track")
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
            }
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s2)
        }
        .buttonStyle(.plain)
        .task(id: model.player.artworkData) {
            miniArtwork = nil
            guard let data = model.player.artworkData else { return }
            let decoded = await MusicCoverDecoder.thumbnail(data, pixels: 120)
            guard !Task.isCancelled, data == model.player.artworkData else { return }
            miniArtwork = decoded
        }
    }
}

// MARK: - Supporting Sheets

/// The scrolling content of one of Music's sheets.
private struct PageList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metric.tileGap) { content }
                .padding(Space.s4)
        }
    }
}

/// A track or playlist in one of Music's sheets.
private struct MusicSheetRow: View {
    let title: String
    var detail: String?
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        Button(action: action) {
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(title)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }
}

private struct MusicSheetNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SpotifyAddToPlaylistSheet: View {
    let providers: MusicProviderManager
    let track: MusicTrack
    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [SpotifyPlaylist] = []
    @State private var issue: String?
    @State private var loading = true
    @State private var adding = false
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            PageList {
                if loading { ProgressView().frame(maxWidth: .infinity) }
                if let issue { MusicSheetNote(issue) }
                if !playlists.isEmpty {
                    GlassGroup {
                        ForEach(playlists) { playlist in
                            MusicSheetRow(title: playlist.name) { Task { await add(to: playlist) } }
                                .disabled(adding)
                        }
                    }
                } else if !loading, issue == nil {
                    EmptyCard("No Spotify playlists", systemImage: "music.note.list")
                }
            }
            .sheetHeader("Add to playlist", onClose: { dismiss() }) {
                HeaderButton("Refresh playlists", systemImage: "arrow.clockwise") { Task { await load() } }
                HeaderButton("New private playlist", systemImage: "plus") {
                    newName = ""
                    naming = true
                }
            }
            .alert("New private playlist", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Create and add") { Task { await createAndAdd() } }
                Button("Cancel", role: .cancel) {}
            }
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        issue = nil
        defer { loading = false }
        do {
            playlists = try await providers.fetchSpotifyPlaylists()
        } catch is CancellationError {
            return
        } catch {
            issue = error.localizedDescription
        }
    }

    private func createAndAdd() async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !adding else { return }
        do {
            let playlist = try await providers.createSpotifyPlaylist(name: name)
            playlists.insert(playlist, at: 0)
            await add(to: playlist)
        } catch {
            issue = error.localizedDescription
        }
    }

    private func add(to playlist: SpotifyPlaylist) async {
        guard !adding else { return }
        adding = true
        issue = nil
        defer { adding = false }
        do {
            try await providers.addSpotifyTrack(track, to: playlist)
            dismiss()
        } catch {
            issue = error.localizedDescription
        }
    }
}

private struct SpotifyPlaylistSheet: View {
    let model: MusicModel
    let playlist: SpotifyPlaylist
    let onPlay: () -> Void
    let onTrack: (MusicTrack, [MusicTrack]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var tracks: [MusicTrack] = []
    @State private var issue: String?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            PageList {
                HeaderPill("Play", systemImage: "play.fill", isProminent: true, expands: true, action: onPlay)
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let issue {
                    MusicSheetNote(issue)
                    HeaderPill("Try again") { Task { await load() } }
                } else if tracks.isEmpty {
                    EmptyCard("No tracks to play", systemImage: "music.note.list")
                } else {
                    GlassGroup {
                        ForEach(tracks) { track in
                            MusicSheetRow(title: track.title, detail: track.subtitle) { onTrack(track, tracks) }
                        }
                    }
                }
            }
            .sheetHeader(playlist.name, onClose: { dismiss() })
        }
        .task(id: playlist.id) { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            tracks = try await model.providers.fetchSpotifyPlaylistTracks(playlist)
            issue = nil
        } catch is CancellationError {
            return
        } catch {
            issue = error.localizedDescription
        }
    }
}

private struct PlaylistBar: View {
    let model: MusicModel
    let playlist: MusicPlaylist
    @Binding var editing: Bool
    let onBack: () -> Void
    let onDeleted: () -> Void
    @State private var confirmingDelete = false
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        let count = model.tracks(in: playlist).count
        PageBar(onBack: onBack) {
            PageBarTitle(playlist.name, detail: count == 1 ? "1 song" : "\(count) songs")
        } trailing: {
            HeaderButton(editing ? "Done editing" : "Edit playlist", systemImage: editing ? "checkmark" : "square.and.pencil") {
                editing.toggle()
            }
            HeaderMenu("Playlist options", systemImage: "ellipsis") {
                Button("Rename", systemImage: "pencil") {
                    newName = playlist.name
                    renaming = true
                }
                Button("Delete playlist", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
        }
        .alert("Rename playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { Task { await model.renamePlaylist(playlist.id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmsPermanentDelete("Delete the playlist “\(playlist.name)”?", isPresented: $confirmingDelete) {
            Task {
                await model.deletePlaylist(playlist)
                onDeleted()
            }
        }
    }
}

/// Reorder and remove, inside the page's own scrolling.
private struct PlaylistEditList: View {
    let model: MusicModel
    let playlist: MusicPlaylist
    let tracks: [MusicTrack]

    var body: some View {
        List {
            ForEach(tracks) { track in
                Text(track.title)
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
            }
            .onMove { offsets, destination in
                Task { await model.movePlaylistTracks(playlist.id, from: offsets, to: destination) }
            }
            .onDelete { offsets in
                let ids = offsets.map { tracks[$0].id }
                Task { for id in ids { await model.removeFromPlaylist(id, playlist: playlist.id) } }
            }
        }
        .scrollContentBackground(.hidden)
        .frame(height: CGFloat(tracks.count) * Metric.addButton + Space.s8)
        #if os(iOS)
        .environment(\.editMode, .constant(.active))
        #endif
    }
}

private struct PlaylistPickerSheet: View {
    @Bindable var model: MusicModel
    let track: MusicTrack
    let onDone: () -> Void
    @State private var customName = ""

    var body: some View {
        NavigationStack {
            PageList {
                HStack(spacing: Space.s2) {
                    TextField("New playlist", text: $customName, prompt: .prompt("New playlist"))
                        .font(Typeface.body)
                        .raisedField()
                    HeaderPill("Add", isProminent: true) {
                        Task {
                            await model.createPlaylist(name: customName, initialTrack: track)
                            onDone()
                        }
                    }
                    .disabled(customName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if !model.catalog.playlists.isEmpty {
                    GlassGroup {
                        ForEach(model.catalog.playlists) { playlist in
                            MusicSheetRow(title: playlist.name) {
                                Task {
                                    await model.add(track, to: playlist.id)
                                    onDone()
                                }
                            }
                        }
                    }
                }
            }
            .sheetHeader("Add to playlist", close: "Cancel", onClose: onDone)
        }
    }
}

/// TOS-compliant embedded YouTube Music player using Google's official iframe embed (`youtube-nocookie.com`).
private struct YouTubeTrackPlayerSheet: View {
    let model: MusicModel
    let track: MusicTrack
    let onPlaybackSample: (TimeInterval?, Double) -> Void
    let onEnded: @MainActor () async -> Bool
    let onClose: () -> Void
    let onShareHandoff: (@escaping () -> Void) -> Void
    @State private var sharingItem: MusicShareItem?
    @State private var publicTrack: MusicShareItem?
    @State private var isCurrentVideo = false

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: Space.s3) {
                YouTubeEmbedWebView(videoID: track.sourceID, autoplay: model.youTubeAutoplayID == track.id, onEnded: onEnded) { position, rate, isCurrent in
                    if isCurrentVideo != isCurrent { isCurrentVideo = isCurrent }
                    onPlaybackSample(position, rate)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if isCurrentVideo, let publicTrack, model.activeYouTubeTrack?.id == track.id {
                    HStack(spacing: Space.s2) {
                        HeaderPill("Share", systemImage: "square.and.arrow.up") {
                            if isCurrentVideo, model.activeYouTubeTrack?.id == track.id { sharingItem = publicTrack }
                        }
                    }
                }
                Text("Streamed via YouTube embedded player under your Google account.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.bottom, Space.s3)
            }
            .background(Backdrop())
            .sheetHeader(track.title, close: "Done", onClose: onClose)
            .trackSharePreview($sharingItem, model: model, onHandoff: onShareHandoff)
            .task(id: isCurrentVideo) {
                publicTrack = nil
                guard isCurrentVideo else { return }
                let share = await model.providers.publicYouTubeShareItem(for: track)
                guard !Task.isCancelled, isCurrentVideo, model.activeYouTubeTrack?.id == track.id else { return }
                publicTrack = share
            }
        }
    }
}

@MainActor
private final class YouTubeListeningObserver {
    var task: Task<Void, Never>?

    func observe(
        _ view: WKWebView, videoID: String, onEnded: @escaping @MainActor () async -> Bool,
        sample: @escaping (TimeInterval?, Double, Bool) -> Void
    ) {
        task?.cancel()
        // Read the existing embed's media clock without changing its controls or making a request.
        let script = """
            (() => {
                if (location.origin !== 'https://www.youtube-nocookie.com') return null;
                const video = document.querySelector('video');
                if (!video) return null;
                const id = document.getElementById('movie_player')?.getVideoData?.()?.video_id ?? '';
                if (video.ended) return { id, ended: true };
                return { id, time: video.currentTime, rate: video.playbackRate, playing: !video.paused && !video.seeking };
            })()
            """
        task = Task { @MainActor [weak view] in
            var confirmedPlayback = false
            var ended = false
            while !Task.isCancelled, let view {
                let result = try? await view.evaluateJavaScript(script, in: nil, contentWorld: .page)
                guard !Task.isCancelled else { return }
                let media = result as? [String: Any]
                let playing = media?["playing"] as? Bool == true
                let matches = media?["id"] as? String == videoID
                confirmedPlayback = matches && (playing || confirmedPlayback)
                let time = (media?["time"] as? Double).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                sample(playing ? time : nil, media?["rate"] as? Double ?? 1, confirmedPlayback)
                let finished = matches && media?["ended"] as? Bool == true
                if finished, !ended, await onEnded(), !Task.isCancelled {
                    _ = try? await view.evaluateJavaScript("document.querySelector('video')?.play(); null", in: nil, contentWorld: .page)
                }
                ended = finished
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

#if os(iOS)
private struct YouTubeEmbedWebView: UIViewRepresentable {
    let videoID: String
    var autoplay = false
    let onEnded: @MainActor () async -> Bool
    let onPlaybackSample: (TimeInterval?, Double, Bool) -> Void

    func makeCoordinator() -> YouTubeListeningObserver { YouTubeListeningObserver() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        if autoplay { config.mediaTypesRequiringUserActionForPlayback = [] }
        let view = WKWebView(frame: .zero, configuration: config)
        context.coordinator.observe(view, videoID: videoID, onEnded: onEnded, sample: onPlaybackSample)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        if let url = URL(string: "https://www.youtube-nocookie.com/embed/\(videoID)?playsinline=1\(autoplay ? "&autoplay=1" : "")") {
            if view.url != url { view.load(URLRequest(url: url)) }
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: YouTubeListeningObserver) {
        coordinator.task?.cancel()
    }
}
#elseif os(macOS)
private struct YouTubeEmbedWebView: NSViewRepresentable {
    let videoID: String
    var autoplay = false
    let onEnded: @MainActor () async -> Bool
    let onPlaybackSample: (TimeInterval?, Double, Bool) -> Void

    func makeCoordinator() -> YouTubeListeningObserver { YouTubeListeningObserver() }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero)
        context.coordinator.observe(view, videoID: videoID, onEnded: onEnded, sample: onPlaybackSample)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if let url = URL(string: "https://www.youtube-nocookie.com/embed/\(videoID)") {
            if view.url != url { view.load(URLRequest(url: url)) }
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: YouTubeListeningObserver) {
        coordinator.task?.cancel()
    }
}
#endif

private extension View {
    /// The player takes the whole screen on iPhone, with no page edge above it. The Mac has no such cover.
    func coversScreen<Content: View>(
        isPresented: Binding<Bool>, onDismiss: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #else
        sheet(isPresented: isPresented, onDismiss: onDismiss, content: content)
        #endif
    }
}
