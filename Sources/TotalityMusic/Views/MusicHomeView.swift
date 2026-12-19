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

    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var refresher = Refresher()
    @State private var showingImporter = false
    @State private var showingAddServer = false
    @State private var showingSpotifySetup = false
    @State private var showingNewPlaylist = false
    @State private var showingNewSpotifyPlaylist = false
    @State private var newSpotifyPlaylistName = ""
    @State private var creatingSpotifyPlaylist = false
    @State private var spotifyTrackToAdd: MusicTrack?
    @State private var newPlaylistName = ""
    @State private var pendingTrackForPlaylist: MusicTrack?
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
    @State private var showingSpotifyPlayer = false
    @State private var pendingPlayerTrack: (track: MusicTrack, queue: [MusicTrack])?
    @State private var pendingTrackShare: (() -> Void)?
    @State private var miniArtwork: CGImage?
    @State private var oauthPKCE: MusicProviderManager.PKCEChallenge?

    public init(model: MusicModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: 0) {
                header
                tabBar(theme: theme)
                RefreshStatusLine(refresher)

                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        switch model.activeTab {
                        case .library:
                            libraryContent(theme: theme)
                        case .playlists:
                            playlistsContent(theme: theme)
                        case .uploads:
                            uploadsAndServersContent(theme: theme)
                        case .connections:
                            connectionsContent(theme: theme)
                        }
                    }
                    .padding(Space.s4)
                }
                .pullsToRefresh(with: refresher)

                if let playing = model.nowPlaying {
                    miniPlayer(playing, theme: theme)
                }
            }
            .background(Backdrop())
            .navigationBarBackButtonHidden(true)
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: Self.supportedAudioTypes,
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    Task { await model.importFiles(urls) }
                }
            }
            .sheet(isPresented: $showingAddServer) {
                AddOpenSubsonicSheet(model: model) { showingAddServer = false }
            }
            .sheet(isPresented: $showingSpotifySetup) {
                SpotifySetupSheet(model: model) { shouldLaunch in
                    showingSpotifySetup = false
                    if shouldLaunch { startSpotifyOAuth() }
                }
            }
            .sheet(isPresented: $showingNowPlaying, onDismiss: {
                finishTrackShare()
                if let selection = pendingPlayerTrack {
                    pendingPlayerTrack = nil
                    Task { await model.play(selection.track, in: selection.queue) }
                }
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
            }
            .sheet(item: $selectedPlaylist) { playlist in
                PlaylistDetailSheet(model: model, playlist: playlist) {
                    selectedPlaylist = nil
                }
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
                } onClose: {
                    model.activeYouTubeTrack = nil
                } onShareHandoff: { handoff in
                    pendingTrackShare = handoff
                    model.activeYouTubeTrack = nil
                }
            }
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
            .alert("Music", isPresented: Binding(
                get: { !showingNowPlaying && model.notice != nil },
                set: { if !$0 && !showingNowPlaying { model.notice = nil } }
            )) {
                Button("OK", role: .cancel) { model.notice = nil }
            } message: {
                Text(model.notice ?? "")
            }
        }
        .edgeSwipeBack(onClose)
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

    private func finishTrackShare() {
        let handoff = pendingTrackShare
        pendingTrackShare = nil
        handoff?()
    }

    private static var supportedAudioTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        for ext in ["flac", "alac", "m4a", "opus", "ogg"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        return types
    }

    private var header: some View {
        ModuleHeader("Music", onBack: onClose) {
            AskTotalityButton(context: AIAskContext(module: .player))
            HeaderButton("Add audio files", systemImage: "plus") {
                showingImporter = true
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    private func tabBar(theme: Theme) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                ForEach(MusicFilterTab.allCases) { tab in
                    let isSelected = model.activeTab == tab
                    HeaderPill(tab.rawValue, isProminent: isSelected) {
                        model.selectTab(tab)
                    }
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
        }
        .scrollClipDisabled()
    }

    // MARK: Library Tab

    private var spotifyConnected: Bool {
        model.connections.contains { $0.provider == .spotify && $0.isConnected }
    }

    @ViewBuilder
    private func libraryContent(theme: Theme) -> some View {
        if model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           model.selectedSourceFilter == nil {
            MusicOverview(
                model: model,
                artwork: miniArtwork,
                service: serviceTile,
                openPlayer: {
                    if model.nowPlaying?.isSpotify == true { showingSpotifyPlayer = true } else { showingNowPlaying = true }
                },
                openPlaylists: { model.selectTab(.playlists) },
                openService: {
                    let connected = connectedServices
                    model.selectTab(connected == [.spotify] ? .playlists : .connections)
                }
            )
        }

        // The shared search box, whose placeholder meets AA (the bare field's was too faint).
        SearchBox("Search songs, artists, or albums", text: Bindable(model).searchQuery)

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s2) {
                HeaderPill("All", isProminent: model.selectedSourceFilter == nil) {
                    model.selectedSourceFilter = nil
                }
                ForEach(MusicSourceKind.allCases, id: \.self) { kind in
                    HeaderPill(kind.displayName, systemImage: kind.systemImage, isProminent: model.selectedSourceFilter == kind) {
                        model.selectedSourceFilter = (model.selectedSourceFilter == kind) ? nil : kind
                    }
                }
            }
        }
        // The pills' glass shadow would be clipped, drawing a hard edge (2026-12-02).
        .scrollClipDisabled()

        if model.selectedSourceFilter == nil || model.selectedSourceFilter == .spotify,
           model.connections.contains(where: { $0.provider == .spotify && $0.isConnected }) {
            spotifySearchContent(theme: theme)
        }

        if model.isImporting || model.isSyncing {
            HStack(spacing: Space.s3) {
                ProgressView()
                Text(model.isImporting ? "Encrypting and importing audio…" : "Syncing library…")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .itemCard()
        }

        let tracks = model.filteredTracks
        let searchingSpotify = spotifyConnected && !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (model.selectedSourceFilter == nil || model.selectedSourceFilter == .spotify)
        if tracks.isEmpty {
            if !searchingSpotify { libraryEmptyState(theme: theme) }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(tracks) { track in
                    if track.id != tracks.first?.id {
                        Rectangle()
                            .fill(theme.textPrimary.color.opacity(0.08))
                            .frame(height: Space.hairline)
                            .padding(.leading, Space.s8)
                            .accessibilityHidden(true)
                    }
                    trackRow(track, theme: theme)
                }
            }
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
    }

    private func libraryEmptyState(theme: Theme) -> some View {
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
        let detail: String
        if let source, !connected {
            heading = "Connect \(source.displayName)"
            detail = "Set up this source in Connections to see what’s available."
        } else if searching && hasSourceTracks {
            heading = "No matching tracks"
            detail = "Try a different song, artist, or album."
        } else if spotifyConnected && source == .spotify {
            heading = model.isSyncing ? "Syncing library…" : "Spotify connected"
            detail = "Browse your Spotify playlists or search for tracks on Spotify."
        } else if source == nil, let status = model.connectedLibraryStatus {
            heading = status
            detail = "Available tracks appear here after syncing."
        } else if let source {
            heading = "No tracks in \(source.displayName)"
            detail = source == .upload ? "Files you import will appear here." : "Tracks available from this source will appear here."
        } else {
            heading = "Your Music library is empty"
            detail = "Import audio files or connect a music source to get started."
        }
        return VStack(alignment: .leading, spacing: Space.s2) {
            Label(heading, systemImage: source?.systemImage ?? "music.note.list")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text(detail)
                .font(Typeface.body)
                .foregroundStyle(theme.textSecondary.color)
            if searching && hasSourceTracks {
                HeaderPill("Clear search") { model.searchQuery = "" }
            } else if spotifyConnected && source == .spotify {
                HeaderPill("Spotify playlists") { model.selectTab(.playlists) }
            } else if source == .upload || source == nil {
                HeaderPill("Upload files", systemImage: "square.and.arrow.up", isProminent: true) { showingImporter = true }
                if source == nil {
                    HeaderPill("Connections") { model.selectTab(.connections) }
                }
            } else {
                HeaderPill("Connections", isProminent: !connected) { model.selectTab(.connections) }
            }
        }
        .itemCard()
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
                    .padding(.horizontal, Space.s1)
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
                    ForEach(spotifySearchResults) { track in
                        Button {
                            Task { await model.play(track, in: spotifySearchResults) }
                        } label: {
                            HStack(spacing: Space.s2) {
                                Image(systemName: "play.circle")
                                    .foregroundStyle(theme.accent.color)
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(track.title).font(Typeface.headline)
                                    Text(track.subtitle).font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .itemCard()
                        }
                        .buttonStyle(SoftPress())
                        .contextMenu {
                            Button("Add to Spotify playlist", systemImage: "text.badge.plus") { spotifyTrackToAdd = track }
                        }
                    }
                }
            }
            .task(id: query) {
                // A short pause, so each letter typed doesn't send its own search.
                try? await Task.sleep(for: .milliseconds(350))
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

    private func trackRow(_ track: MusicTrack, theme: Theme) -> some View {
        let isActive = model.player.currentTrack?.id == track.id
        return HStack(spacing: Space.s3) {
            Button {
                Task {
                    if isActive {
                        model.player.togglePause()
                    } else {
                        await model.play(track)
                    }
                }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                        .fill(isActive ? theme.accent.color : theme.highlight.color)
                        .frame(width: Space.s7, height: Space.s7)
                    Image(systemName: (isActive && model.player.isPlaying) ? "pause.fill" : track.source.systemImage)
                        .font(Typeface.callout.weight(.semibold))
                        .foregroundStyle(isActive ? theme.accentOn.color : theme.accent.color)
                }
            }
            .buttonStyle(SoftPress())

            Button {
                Task { await model.play(track) }
            } label: {
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(track.title)
                        .font(Typeface.headline)
                        .foregroundStyle(isActive ? theme.accent.color : theme.textPrimary.color)
                        .lineLimit(1)
                    Text("\(track.subtitle) · \(track.formatLabel)")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                    Text(track.source.privacyBadge)
                        .font(Typeface.micro)
                        .foregroundStyle(track.source == .upload ? theme.success.color : theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                Text(track.formattedDuration)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .monospacedDigit()
            }
            .buttonStyle(.plain)

            Menu {
                AskTotalityMenuButton(context: AIAskContext(
                    id: track.id.uuidString, module: .player
                ))
                Button("Play next", systemImage: "text.insert") { model.playNext(track) }
                Button("Add to queue", systemImage: "text.append") { model.enqueue(track) }
                Button("Add to playlist", systemImage: "music.note.list") { pendingTrackForPlaylist = track }
                Button(track.isLiked ? "Unlike" : "Favorite", systemImage: track.isLiked ? "heart.slash" : "heart") {
                    Task { await model.toggleLike(track) }
                }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) {
                    Task { await model.deleteTrack(track) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: Space.s6, height: Space.s6)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
    }

    // MARK: Playlists Tab

    @ViewBuilder
    private func playlistsContent(theme: Theme) -> some View {
        if spotifyConnected {
            spotifyPlaylistsContent(theme: theme)
        }
        VStack(alignment: .leading, spacing: Space.s2) {
            sectionHeader("Your playlists", theme: theme) {
                HeaderButton("New playlist", systemImage: "plus") { showingNewPlaylist = true }
            }
            if model.catalog.playlists.isEmpty {
                EmptyCard(
                    "No playlists yet",
                    systemImage: "music.note.list",
                    detail: "Mix files you uploaded with tracks from OpenSubsonic, Apple Music, Spotify and YouTube Music."
                )
            } else {
                GlassGroup {
                    ForEach(model.catalog.playlists) { playlist in
                        let count = model.tracks(in: playlist).count
                        playlistRow(
                            playlist.name, detail: count == 1 ? "1 track" : "\(count) tracks", artwork: nil, theme: theme
                        ) {
                            selectedPlaylist = playlist
                        }
                    }
                }
            }
        }
    }

    private func spotifyPlaylistsContent(theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            sectionHeader("Spotify", theme: theme) {
                HeaderButton("Refresh Spotify playlists", systemImage: "arrow.clockwise") {
                    Task { await loadSpotifyPlaylists() }
                }
                .disabled(loadingSpotifyPlaylists)
                HeaderButton("Create a private Spotify playlist", systemImage: "plus") {
                    showingNewSpotifyPlaylist = true
                }
                .disabled(creatingSpotifyPlaylist)
            }
            if loadingSpotifyPlaylists && spotifyPlaylists.isEmpty {
                GlassGroup {
                    ProgressView("Loading playlists…")
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textSecondary.color)
                        .tint(theme.textSecondary.color)
                        .padding(.vertical, Space.s2)
                }
            } else if let spotifyPlaylistIssue {
                StateBanner("Couldn’t load playlists", systemImage: "exclamationmark.triangle", detail: spotifyPlaylistIssue) {
                    Task { await loadSpotifyPlaylists() }
                }
            } else if spotifyPlaylists.isEmpty {
                EmptyCard("No Spotify playlists", systemImage: "music.note.list", detail: "Playlists you make or follow on Spotify show up here.")
            }
            if !spotifyPlaylists.isEmpty {
                GlassGroup {
                    ForEach(spotifyPlaylists) { playlist in
                        playlistRow(playlist.name, detail: nil, artwork: playlist.artwork, theme: theme) {
                            selectedSpotifyPlaylist = playlist
                        }
                    }
                }
            }
        }
    }

    private func sectionHeader<Actions: View>(
        _ title: String, theme: Theme, @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(spacing: Space.s2) {
            Text(title.uppercased())
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .foregroundStyle(theme.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            actions()
        }
        .padding(.leading, Space.s1)
    }

    private func playlistRow(
        _ name: String, detail: String?, artwork: URL?, theme: Theme, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Space.s3) {
                ZStack {
                    theme.textPrimary.color.opacity(Glass.chip)
                    if let artwork {
                        AsyncImage(url: artwork) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Image(systemName: "music.note.list").foregroundStyle(theme.textSecondary.color)
                        }
                    } else {
                        Image(systemName: "music.note.list").foregroundStyle(theme.textSecondary.color)
                    }
                }
                .font(Typeface.callout)
                .frame(width: Metric.headerButton, height: Metric.headerButton)
                .clipShape(.rect(cornerRadius: Radius.sm, style: .continuous))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(name)
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    if let detail {
                        Text(detail)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
    }

    /// The streaming services that are connected, in the order the tile prefers them.
    private var connectedServices: [MusicSourceKind] {
        [.spotify, .appleMusic, .youTubeMusic].filter { kind in
            model.connections.contains { $0.provider == kind && $0.isConnected }
        }
    }

    private var serviceTile: MusicServiceTile {
        let connected = connectedServices
        switch connected.count {
        case 0:
            return MusicServiceTile(title: "Services", value: "0", detail: "Connect a service")
        case 1 where connected[0] == .spotify:
            return MusicServiceTile(title: "Spotify", value: spotifyPlaylists.count.formatted(), detail: spotifyOverviewDetail)
        case 1:
            let kind = connected[0]
            let songs = model.catalog.tracks.filter { $0.source == kind }.count
            return MusicServiceTile(title: kind.displayName, value: songs.formatted(), detail: songs == 1 ? "song" : "songs")
        default:
            return MusicServiceTile(
                title: "Services", value: connected.count.formatted(),
                detail: connected.map(\.displayName).formatted(.list(type: .and))
            )
        }
    }

    private var loadingSpotifyPlaylists: Bool { spotifyPlaylistLoad != nil }

    private var spotifyOverviewDetail: String {
        if !spotifyConnected { return "Connect Spotify" }
        if loadingSpotifyPlaylists { return "Loading playlists…" }
        if spotifyPlaylistIssue != nil { return "Couldn’t load playlists" }
        return spotifyPlaylists.count == 1 ? "linked playlist" : "linked playlists"
    }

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
    private func uploadsAndServersContent(theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Upload your own audio")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("Files are encrypted client-side in 1 MiB chunks (`ContentCipher` / `ChunkedCipher`) before storage and stripped of outside metadata.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            HeaderPill("Choose audio files", systemImage: "folder.badge.plus", isProminent: true) {
                showingImporter = true
            }
        }
        .itemCard()

        HStack {
            Text("OpenSubsonic & Navidrome")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: 0)
            HeaderPill("Add server", systemImage: "plus") {
                showingAddServer = true
            }
        }

        if model.catalog.servers.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("No open-source music servers")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Text("Connect Navidrome, Gonic, Airsonic, or Jellyfin Subsonic servers directly from your device.")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .itemCard()
        } else {
            ForEach(model.catalog.servers) { server in
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack {
                        VStack(alignment: .leading, spacing: Space.s1 / 2) {
                            Text(server.name)
                                .font(Typeface.headline)
                                .foregroundStyle(theme.textPrimary.color)
                            Text("\(server.baseURL) · \(server.username)")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer(minLength: 0)
                        HeaderPill("Sync") {
                            Task { await model.syncOpenSubsonicServer(server) }
                        }
                        HeaderPill("Remove") {
                            Task { await model.removeOpenSubsonicServer(server) }
                        }
                    }
                    Text("Direct to your server · Password stored only in Keychain")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.success.color)
                }
                .itemCard()
            }
        }
    }

    // MARK: Connections Tab

    private func connectionsContent(theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            VStack(spacing: 0) {
                ForEach(model.connections, id: \.provider) { status in
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Space.s2) {
                            connectionLabel(status, theme: theme)
                            Spacer(minLength: Space.s2)
                            connectionAction(status)
                        }
                        VStack(alignment: .leading, spacing: Space.s2) {
                            connectionLabel(status, theme: theme)
                            connectionAction(status)
                        }
                    }
                    .padding(.vertical, Space.s2)
                    if status.provider != model.connections.last?.provider {
                        Divider()
                    }
                }
            }
            .padding(.horizontal, Space.s3)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))

            Text("Account tokens stay in this device’s Keychain.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func connectionLabel(_ status: StreamingConnectionStatus, theme: Theme) -> some View {
        HStack(spacing: Space.s2) {
            Image(systemName: status.provider.systemImage)
                .font(Typeface.callout.weight(.semibold))
                .foregroundStyle(theme.accent.color)
                .frame(width: Space.s6, height: Space.s6)
                .background(theme.highlight.color, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.provider.displayName)
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                Text(status.isConnected ? "Connected" : "Not connected")
                    .font(Typeface.caption)
                    .foregroundStyle(status.isConnected ? theme.success.color : theme.textSecondary.color)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func connectionAction(_ status: StreamingConnectionStatus) -> some View {
        if status.isConnected {
            Menu {
                switch status.provider {
                case .appleMusic:
                    Button("Refresh library", systemImage: "arrow.clockwise") {
                        Task { await model.connectAppleMusic() }
                    }
                case .spotify:
                    Button("Sync library", systemImage: "arrow.clockwise") { Task { await model.syncSpotify() } }
                    Button("Reconnect", systemImage: "link") { startSpotifyOAuth() }
                    Button("Disconnect", systemImage: "link.badge.minus", role: .destructive) {
                        Task { await model.disconnectSpotify() }
                    }
                case .youTubeMusic:
                    Button("Sync library", systemImage: "arrow.clockwise") { Task { await model.syncYouTubeMusic() } }
                    Button("Disconnect", systemImage: "link.badge.minus", role: .destructive) {
                        Task { await model.disconnectYouTubeMusic() }
                    }
                default: EmptyView()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(Typeface.headline)
                    .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
            }
            .accessibilityLabel("Manage \(status.provider.displayName)")
        } else {
            Button("Connect") {
                switch status.provider {
                case .appleMusic: Task { await model.connectAppleMusic() }
                case .spotify: startSpotifyOAuth()
                case .youTubeMusic: startYouTubeOAuth()
                default: break
                }
            }
            .font(Typeface.callout.weight(.semibold))
            .padding(.horizontal, Space.s2)
            .frame(minHeight: Metric.headerButton)
            .accessibilityLabel("Connect \(status.provider.displayName)")
        }
    }

    private func startSpotifyOAuth() {
        guard model.providers.spotifyClientID != nil else {
            showingSpotifySetup = true
            return
        }
        startOAuth(callbackScheme: MusicProviderManager.callbackScheme, makeURL: model.providers.spotifyAuthURL) { code, verifier in
            _ = try await model.providers.exchangeSpotifyCode(code, verifier: verifier)
            await model.syncSpotify()
        }
    }

    private func startYouTubeOAuth() {
        startOAuth(callbackScheme: model.providers.youTubeCallbackScheme, makeURL: model.providers.youTubeAuthURL) { code, verifier in
            _ = try await model.providers.exchangeYouTubeCode(code, verifier: verifier)
            await model.syncYouTubeMusic()
        }
    }

    private func startOAuth(
        callbackScheme: String,
        makeURL: (MusicProviderManager.PKCEChallenge) throws -> URL,
        onExchange: @escaping @MainActor (String, String) async throws -> Void
    ) {
        let pkce = MusicProviderManager.PKCEChallenge()
        oauthPKCE = pkce
        do {
            let authURL = try makeURL(pkce)
            Task { @MainActor in
                do {
                    let callbackURL = try await webAuthenticationSession.authenticate(
                        using: authURL,
                        callbackURLScheme: callbackScheme
                    )
                    guard let code = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?
                        .queryItems?.first(where: { $0.name == "code" })?.value else { return }
                    try await onExchange(code, pkce.verifier)
                } catch {
                    model.notice = error.localizedDescription
                }
            }
        } catch {
            model.notice = error.localizedDescription
        }
    }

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
                    ZStack {
                        theme.highlight.color
                        if let url = playing.artworkURL {
                            AsyncImage(url: url) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                Image(systemName: playing.systemImage)
                                    .foregroundStyle(theme.accent.color)
                            }
                        } else if !playing.isSpotify, let art = miniArtwork {
                            Image(decorative: art, scale: 1)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: playing.systemImage)
                                .foregroundStyle(theme.accent.color)
                        }
                    }
                    .frame(width: Metric.headerButton - Space.s1, height: Metric.headerButton - Space.s1)
                    .clipShape(.rect(cornerRadius: Space.s2))
                    .accessibilityHidden(true)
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
            miniArtwork = model.player.artworkData.flatMap { data in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 120
                ]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
        }
    }
}

// MARK: - Supporting Sheets

private struct SpotifySetupSheet: View {
    @Bindable var model: MusicModel
    let onFinish: (Bool) -> Void
    @State private var clientID = ""
    @State private var copiedRedirect = false

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text("Spotify requires a free Developer App Client ID so playback & library tokens stay directly between your iPhone and Spotify.")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("1. In developer.spotify.com/dashboard, add Redirect URI:")
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        HStack {
                            Text(MusicProviderManager.spotifyRedirectURI)
                                .font(Typeface.caption.monospaced())
                                .foregroundStyle(theme.textPrimary.color)
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                            HeaderPill(copiedRedirect ? "Copied" : "Copy") {
                                #if canImport(UIKit)
                                UIPasteboard.general.string = MusicProviderManager.spotifyRedirectURI
                                #elseif canImport(AppKit)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(MusicProviderManager.spotifyRedirectURI, forType: .string)
                                #endif
                                copiedRedirect = true
                            }
                        }
                    }
                    .itemCard()

                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("2. Paste your Spotify Client ID (saved in Keychain):")
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        TextField("e.g. 1a2b3c4d5e6f...", text: $clientID)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .raisedField(.line)
                    }
                    .itemCard()

                    HeaderPill("Save & connect Spotify", isProminent: true, expands: true) {
                        do {
                            try model.providers.saveSpotifyClientID(clientID)
                            onFinish(true)
                        } catch {
                            model.notice = error.localizedDescription
                            onFinish(false)
                        }
                    }
                    .disabled(clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle("Connect Spotify")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onFinish(false) }
                }
            }
        }
    }
}

private struct AddOpenSubsonicSheet: View {
    @Bindable var model: MusicModel
    let onDone: () -> Void

    @State private var name = ""
    @State private var url = "https://"
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        VStack(spacing: Space.s2) {
            ModuleHeader("Add server", onBack: nil) {
                HeaderPill("Connect", isProminent: true, action: connect)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
            }
            .overlay(alignment: .leading) {
                HeaderButton("Cancel", systemImage: "xmark", action: onDone)
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("OpenSubsonic / Navidrome server")
                        .font(Typeface.tileLabel)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .accessibilityAddTraits(.isHeader)
                    GlassGroup {
                        VStack(alignment: .leading, spacing: Space.s3) {
                            TextField("Server name (e.g. Home Navidrome)", text: $name)
                                .raisedField()
                            TextField("https://music.example.com", text: $url)
                                #if os(iOS)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                #endif
                                .autocorrectionDisabled()
                                .raisedField()
                            TextField("Username", text: $username)
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                #endif
                                .autocorrectionDisabled()
                                .raisedField()
                            SecureField("Password (sealed in Keychain)", text: $password)
                                .raisedField()
                        }
                        .padding(.vertical, Space.s2)
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
            }
        }
        .background(Backdrop())
    }

    private func connect() {
        Task {
            await model.addOpenSubsonicServer(name: name, baseURL: url, username: username, password: password)
            onDone()
        }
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

    var body: some View {
        NavigationStack {
            List {
                if loading || adding { ProgressView() }
                if let issue { Text(issue).foregroundStyle(Theme.current.textSecondary.color) }
                ForEach(playlists) { playlist in
                    Button(playlist.name) { Task { await add(to: playlist) } }
                        .disabled(adding)
                }
                if !loading && issue == nil && playlists.isEmpty { Text("No Spotify playlists found.") }
            }
            .navigationTitle("Add to Spotify playlist")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            defer { loading = false }
            do {
                playlists = try await providers.fetchSpotifyPlaylists()
            } catch is CancellationError {
                return
            } catch {
                issue = error.localizedDescription
            }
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
            List {
                Button("Play playlist", systemImage: "play.fill", action: onPlay)
                if loading {
                    ProgressView()
                } else if let issue {
                    Text(issue)
                    Button("Try again") { Task { await load() } }
                } else if tracks.isEmpty {
                    Text("Spotify returned no playable tracks for this playlist.")
                } else {
                    ForEach(tracks) { track in
                        Button {
                            onTrack(track, tracks)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(track.title)
                                Text(track.subtitle).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                            }
                        }
                    }
                }
            }
            .navigationTitle(playlist.name)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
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

private struct PlaylistDetailSheet: View {
    @Bindable var model: MusicModel
    let playlist: MusicPlaylist
    let onClose: () -> Void

    var body: some View {
        let theme = Theme.current
        let tracks = model.tracks(in: playlist)
        NavigationStack {
            List {
                ForEach(tracks) { track in
                    Button {
                        Task { await model.play(track, in: tracks) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(Typeface.headline)
                                .foregroundStyle(theme.textPrimary.color)
                            Text("\(track.subtitle) · \(track.source.displayName)")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Backdrop())
            .navigationTitle(playlist.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Delete", role: .destructive) {
                        Task {
                            await model.deletePlaylist(playlist)
                            onClose()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onClose)
                }
            }
        }
    }
}

private struct PlaylistPickerSheet: View {
    @Bindable var model: MusicModel
    let track: MusicTrack
    let onDone: () -> Void
    @State private var customName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("New playlist") {
                    HStack {
                        TextField("Playlist name", text: $customName)
                        Button("Add") {
                            Task {
                                await model.createPlaylist(name: customName, initialTrack: track)
                                onDone()
                            }
                        }
                        .disabled(customName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if !model.catalog.playlists.isEmpty {
                    Section("Existing playlists") {
                        ForEach(model.catalog.playlists) { playlist in
                            Button(playlist.name) {
                                Task {
                                    await model.add(track, to: playlist.id)
                                    onDone()
                                }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Backdrop())
            .navigationTitle("Add to playlist")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone) }
            }
        }
    }
}

/// TOS-compliant embedded YouTube Music player using Google's official iframe embed (`youtube-nocookie.com`).
private struct YouTubeTrackPlayerSheet: View {
    let model: MusicModel
    let track: MusicTrack
    let onPlaybackSample: (TimeInterval?, Double) -> Void
    let onClose: () -> Void
    let onShareHandoff: (@escaping () -> Void) -> Void
    @State private var sharingItem: MusicShareItem?
    @State private var publicTrack: MusicShareItem?
    @State private var isCurrentVideo = false

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: Space.s3) {
                YouTubeEmbedWebView(videoID: track.sourceID) { position, rate, isCurrent in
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
            .navigationTitle(track.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: onClose) }
            }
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

    func observe(_ view: WKWebView, videoID: String, sample: @escaping (TimeInterval?, Double, Bool) -> Void) {
        task?.cancel()
        // Read the existing embed's media clock without changing its controls or making a request.
        let script = """
            (() => {
                if (location.origin !== 'https://www.youtube-nocookie.com') return null;
                const video = document.querySelector('video');
                if (!video || video.ended) return null;
                const id = document.getElementById('movie_player')?.getVideoData?.()?.video_id ?? '';
                return { id, time: video.currentTime, rate: video.playbackRate, playing: !video.paused && !video.seeking };
            })()
            """
        task = Task { @MainActor [weak view] in
            var confirmedPlayback = false
            while !Task.isCancelled, let view {
                let result = try? await view.evaluateJavaScript(script, in: nil, contentWorld: .page)
                guard !Task.isCancelled else { return }
                let media = result as? [String: Any]
                let playing = media?["playing"] as? Bool == true
                let matches = media?["id"] as? String == videoID
                confirmedPlayback = matches && (playing || confirmedPlayback)
                let time = (media?["time"] as? Double).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                sample(playing ? time : nil, media?["rate"] as? Double ?? 1, confirmedPlayback)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

#if os(iOS)
private struct YouTubeEmbedWebView: UIViewRepresentable {
    let videoID: String
    let onPlaybackSample: (TimeInterval?, Double, Bool) -> Void

    func makeCoordinator() -> YouTubeListeningObserver { YouTubeListeningObserver() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: config)
        context.coordinator.observe(view, videoID: videoID, sample: onPlaybackSample)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        if let url = URL(string: "https://www.youtube-nocookie.com/embed/\(videoID)?playsinline=1") {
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
    let onPlaybackSample: (TimeInterval?, Double, Bool) -> Void

    func makeCoordinator() -> YouTubeListeningObserver { YouTubeListeningObserver() }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero)
        context.coordinator.observe(view, videoID: videoID, sample: onPlaybackSample)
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
