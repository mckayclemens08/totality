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
    @State private var loadingSpotifyPlaylists = false
    @State private var showingNowPlaying = false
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

                if let track = model.player.currentTrack {
                    miniPlayer(track: track, theme: theme)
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
            .sheet(isPresented: $showingNowPlaying) {
                NowPlayingSheet(model: model) { showingNowPlaying = false }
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
            .sheet(item: Bindable(model).spotifyPlayback) { playback in
                SpotifyPlaybackSheet(playback: playback, providers: model.providers) { playing, position in
                    model.spotifyPlaybackChanged(playing, position: position, requestID: playback.id)
                }
            }
            .sheet(item: Bindable(model).activeYouTubeTrack) { track in
                YouTubeTrackPlayerSheet(track: track) { position, rate in
                    model.youTubePlaybackSample(position: position, rate: rate, trackID: track.id)
                } onClose: {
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
            .alert("New Spotify Playlist", isPresented: $showingNewSpotifyPlaylist) {
                TextField("Playlist name", text: $newSpotifyPlaylistName)
                Button("Cancel", role: .cancel) { newSpotifyPlaylistName = "" }
                Button("Create Private Playlist") {
                    let name = newSpotifyPlaylistName
                    newSpotifyPlaylistName = ""
                    Task { await createSpotifyPlaylist(name) }
                }
                .disabled(newSpotifyPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .alert("New Playlist", isPresented: $showingNewPlaylist) {
                TextField("Playlist name", text: $newPlaylistName)
                Button("Cancel", role: .cancel) { newPlaylistName = "" }
                Button("Create") {
                    let name = newPlaylistName
                    newPlaylistName = ""
                    Task { await model.createPlaylist(name: name) }
                }
            }
            .alert("Music", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
                Button("OK", role: .cancel) { model.notice = nil }
            } message: {
                Text(model.notice ?? "")
            }
        }
        .edgeSwipeBack(onClose)
        .task { await model.load() }
        .task(id: spotifyConnected) {
            if spotifyConnected {
                await loadSpotifyPlaylists()
            } else {
                spotifyPlaylists = []
                spotifyPlaylistIssue = nil
            }
        }
        .onChange(of: model.requestedItemID) { _, requested in
            guard let requested, let uuid = UUID(uuidString: requested),
                  let track = model.catalog.tracks.first(where: { $0.id == uuid }) else { return }
            model.requestedItemID = nil
            Task { await model.play(track) }
        }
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
            AskTotalityButton(context: AIAskContext(id: "music.home", module: .player, title: "Music"))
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
                spotifyCount: spotifyPlaylists.count,
                spotifyDetail: spotifyOverviewDetail,
                openPlayer: { showingNowPlaying = true },
                openPlaylists: { model.selectTab(.playlists) },
                openSpotify: { model.selectTab(spotifyConnected ? .playlists : .connections) }
            )
        }

        TextField("Search songs, artists, or albums", text: Bindable(model).searchQuery)
            .font(Typeface.body)
            .foregroundStyle(theme.textPrimary.color)
            .raisedField(.line)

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
        if tracks.isEmpty {
            EmptyCard(
                model.catalog.tracks.isEmpty ? "Your library is empty" : "No matching tracks",
                systemImage: "music.note.list",
                detail: "Upload audio files (FLAC, MP3, M4A, WAV — end-to-end encrypted), add an OpenSubsonic server, or connect Apple Music, Spotify, or YouTube Music."
            ) {
                HeaderPill("Upload files", systemImage: "square.and.arrow.up", isProminent: true) {
                    showingImporter = true
                }
                HeaderPill("Connections") {
                    model.selectTab(.connections)
                }
            }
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
                HeaderPill("Search Spotify", systemImage: "magnifyingglass") {
                    submittedSpotifySearch = query
                    spotifySearchAttempt += 1
                }
                .disabled(loadingSpotifySearch && submittedSpotifySearch == query)
                if submittedSpotifySearch == query {
                    if loadingSpotifySearch {
                        ProgressView()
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
                            Button("Add to Spotify Playlist", systemImage: "text.badge.plus") { spotifyTrackToAdd = track }
                        }
                    }
                }
            }
            .task(id: spotifySearchAttempt) {
                guard let submittedSpotifySearch, submittedSpotifySearch == query else { return }
                await loadSpotifySearch(query)
            }
            .onChange(of: query) {
                submittedSpotifySearch = nil
                spotifySearchResults = []
                spotifySearchError = nil
                loadingSpotifySearch = false
            }
        }
    }

    private func loadSpotifySearch(_ query: String) async {
        loadingSpotifySearch = true
        spotifySearchError = nil
        spotifySearchResults = []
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
                    id: track.id.uuidString,
                    module: .player,
                    title: track.title,
                    detail: "\(track.subtitle) · \(track.source.displayName)",
                    body: "Format: \(track.formatLabel), Privacy: \(track.source.privacyBadge), Duration: \(track.formattedDuration)"
                ))
                Button("Play Next", systemImage: "text.insert") { model.playNext(track) }
                Button("Add to Queue", systemImage: "text.append") { model.enqueue(track) }
                Button("Add to Playlist", systemImage: "music.note.list") { pendingTrackForPlaylist = track }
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
        if model.connections.contains(where: { $0.provider == .spotify && $0.isConnected }) {
            spotifyPlaylistsContent(theme: theme)
        }
        HStack {
            Text("Mixed-source playlists")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: 0)
            HeaderPill("New Playlist", systemImage: "plus", isProminent: true) {
                showingNewPlaylist = true
            }
        }

        if model.catalog.playlists.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("No playlists yet")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Text("Create a playlist to combine encrypted files you uploaded with tracks from OpenSubsonic, Apple Music, Spotify, and YouTube Music.")
                    .font(Typeface.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .itemCard()
        } else {
            ForEach(model.catalog.playlists) { playlist in
                let tracks = model.tracks(in: playlist)
                Button {
                    selectedPlaylist = playlist
                } label: {
                    HStack(spacing: Space.s3) {
                        Image(systemName: "music.note.list")
                            .font(Typeface.title)
                            .foregroundStyle(theme.accent.color)
                        VStack(alignment: .leading, spacing: Space.s1 / 2) {
                            Text(playlist.name)
                                .font(Typeface.headline)
                                .foregroundStyle(theme.textPrimary.color)
                            Text(tracks.count == 1 ? "1 track" : "\(tracks.count) tracks")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .itemCard()
                }
                .buttonStyle(SoftPress())
            }
        }
    }

    private func spotifyPlaylistsContent(theme: Theme) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack {
                Text("Spotify playlists").font(Typeface.headline)
                Spacer(minLength: 0)
                Button {
                    showingNewSpotifyPlaylist = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Create a private Spotify playlist")
                .disabled(creatingSpotifyPlaylist)
                Button {
                    Task { await loadSpotifyPlaylists() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh Spotify playlists")
                .disabled(loadingSpotifyPlaylists)
            }
            if loadingSpotifyPlaylists {
                ProgressView()
            } else if let spotifyPlaylistIssue {
                Text(spotifyPlaylistIssue).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            } else if spotifyPlaylists.isEmpty {
                Text("No Spotify playlists found.").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            ForEach(spotifyPlaylists) { playlist in
                Button { selectedSpotifyPlaylist = playlist } label: {
                    Label(playlist.name, systemImage: "music.note.list")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                }
                .buttonStyle(SoftPress())
            }
        }
    }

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

    private func loadSpotifyPlaylists() async {
        guard !loadingSpotifyPlaylists else { return }
        loadingSpotifyPlaylists = true
        defer { loadingSpotifyPlaylists = false }
        do {
            spotifyPlaylists = try await model.providers.fetchSpotifyPlaylists()
            spotifyPlaylistIssue = nil
        } catch is CancellationError {
            return
        } catch {
            spotifyPlaylistIssue = error.localizedDescription
        }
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
            HeaderPill("Choose Audio Files", systemImage: "folder.badge.plus", isProminent: true) {
                showingImporter = true
            }
        }
        .itemCard()

        HStack {
            Text("OpenSubsonic & Navidrome")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: 0)
            HeaderPill("Add Server", systemImage: "plus") {
                showingAddServer = true
            }
        }

        if model.catalog.servers.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("No Open-Source Music Servers")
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

    private func miniPlayer(track: MusicTrack, theme: Theme) -> some View {
        Button {
            showingNowPlaying = true
        } label: {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(theme.accent.color)
                        .frame(width: max(0, proxy.size.width * model.player.progress), height: 2)
                }
                .frame(height: 2)

                HStack(spacing: Space.s3) {
                    ZStack {
                        theme.highlight.color
                        if let art = miniArtwork {
                            Image(decorative: art, scale: 1)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: track.source.systemImage)
                                .foregroundStyle(theme.accent.color)
                        }
                    }
                    .frame(width: 38, height: 38)
                    .clipShape(.rect(cornerRadius: Space.s2))
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                        Text("\(track.subtitle) · \(track.source.privacyBadge)")
                            .font(Typeface.micro)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button {
                        model.player.togglePause()
                    } label: {
                        Image(systemName: model.player.isPlaying ? "pause.fill" : "play.fill")
                            .font(Typeface.headline)
                            .foregroundStyle(theme.textPrimary.color)
                            .frame(width: Space.s6, height: Space.s6)
                    }
                    .buttonStyle(SoftPress())

                    Button {
                        Task { await model.skipNext() }
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textPrimary.color)
                            .frame(width: Space.s6, height: Space.s6)
                    }
                    .buttonStyle(SoftPress())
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

                    HeaderPill("Save & Connect Spotify", isProminent: true, expands: true) {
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
        let theme = Theme.current
        NavigationStack {
            Form {
                Section("OpenSubsonic / Navidrome Server") {
                    TextField("Server Name (e.g. Home Navidrome)", text: $name)
                    TextField("https://music.example.com", text: $url)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("Username", text: $username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    SecureField("Password (sealed in Keychain)", text: $password)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Backdrop())
            .navigationTitle("Add Server")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") {
                        Task {
                            await model.addOpenSubsonicServer(name: name, baseURL: url, username: username, password: password)
                            onDone()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                }
            }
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
                if let issue { Text(issue).foregroundStyle(.secondary) }
                ForEach(playlists) { playlist in
                    Button(playlist.name) { Task { await add(to: playlist) } }
                        .disabled(adding)
                }
                if !loading && issue == nil && playlists.isEmpty { Text("No Spotify playlists found.") }
            }
            .navigationTitle("Add to Spotify Playlist")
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
                Button("Play Playlist", systemImage: "play.fill", action: onPlay)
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
                                Text(track.subtitle).font(Typeface.caption).foregroundStyle(.secondary)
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

private struct NowPlayingSheet: View {
    @Bindable var model: MusicModel
    let onClose: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: Space.s4) {
                Spacer(minLength: 0)
                if let track = model.player.currentTrack {
                    RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
                        .fill(theme.highlight.color)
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
                                        .clipShape(.rect(cornerRadius: Radius.lg))
                                }
                            } else {
                                Image(systemName: track.source.systemImage)
                                    .font(Typeface.heroNumber)
                                    .foregroundStyle(theme.accent.color)
                            }
                        }
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))

                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(track.title)
                            .font(Typeface.title)
                            .foregroundStyle(theme.textPrimary.color)
                        Text(track.subtitle)
                            .font(Typeface.body)
                            .foregroundStyle(theme.textSecondary.color)
                        Text("\(track.formatLabel) · \(track.source.privacyBadge)")
                            .font(Typeface.caption.weight(.medium))
                            .foregroundStyle(theme.success.color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { model.player.progress },
                            set: { model.player.seek(to: $0) }
                        ),
                        in: 0...1
                    )
                    .tint(theme.accent.color)

                    HStack {
                        Text(MusicTrack.playbackTimeText(model.player.currentTime))
                        Spacer()
                        let remaining = MusicTrack.playbackTimeText(max(0, model.player.duration - model.player.currentTime))
                        Text("−\(remaining)")
                            .accessibilityLabel("\(remaining) remaining")
                    }
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .monospacedDigit()

                    HStack(spacing: Space.s5) {
                        Button {
                            model.isShuffled.toggle()
                        } label: {
                            Image(systemName: "shuffle")
                                .foregroundStyle(model.isShuffled ? theme.accent.color : theme.textSecondary.color)
                        }
                        .buttonStyle(SoftPress())

                        Button {
                            Task { await model.skipPrevious() }
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(Typeface.title)
                                .foregroundStyle(theme.textPrimary.color)
                        }
                        .buttonStyle(SoftPress())

                        Button {
                            model.player.togglePause()
                        } label: {
                            Image(systemName: model.player.isPlaying ? "pause.fill" : "play.fill")
                                .font(Typeface.title)
                                .foregroundStyle(theme.accentOn.color)
                                .frame(width: Space.s8, height: Space.s8)
                                .background(theme.accent.color, in: Circle())
                        }
                        .buttonStyle(SoftPress())

                        Button {
                            Task { await model.skipNext() }
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(Typeface.title)
                                .foregroundStyle(theme.textPrimary.color)
                        }
                        .buttonStyle(SoftPress())

                        Button {
                            model.repeatMode = switch model.repeatMode {
                            case .off: .all
                            case .all: .one
                            case .one: .off
                            }
                        } label: {
                            Image(systemName: model.repeatMode == .one ? "repeat.1" : "repeat")
                                .foregroundStyle(model.repeatMode == .off ? theme.textSecondary.color : theme.accent.color)
                        }
                        .buttonStyle(SoftPress())
                    }

                    HStack(spacing: Space.s3) {
                        Menu {
                            ForEach(MusicAudioPlayer.speeds, id: \.self) { rate in
                                Button("\(rate.formatted(.number.precision(.fractionLength(0...2))))×") {
                                    model.player.setSpeed(rate)
                                }
                            }
                        } label: {
                            HeaderPill("Speed: \(model.player.speed.formatted(.number.precision(.fractionLength(0...2))))×") {}
                        }
                        AskTotalityButton(context: AIAskContext(
                            id: track.id.uuidString,
                            module: .player,
                            title: track.title,
                            detail: track.subtitle
                        ))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Space.s5)
            .background(Backdrop())
            .navigationTitle("Now Playing")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onClose)
                }
            }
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
        let theme = Theme.current
        NavigationStack {
            List {
                Section("New Playlist") {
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
                    Section("Existing Playlists") {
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
            .navigationTitle("Add to Playlist")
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
    let track: MusicTrack
    let onPlaybackSample: (TimeInterval?, Double) -> Void
    let onClose: () -> Void

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: Space.s3) {
                YouTubeEmbedWebView(videoID: track.sourceID, onPlaybackSample: onPlaybackSample)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        }
    }
}

@MainActor
private final class YouTubeListeningObserver {
    var task: Task<Void, Never>?

    func observe(_ view: WKWebView, sample: @escaping (TimeInterval?, Double) -> Void) {
        task?.cancel()
        // Read the existing embed's media clock without changing its controls or making a request.
        let script = """
            (() => {
                if (location.origin !== 'https://www.youtube-nocookie.com') return null;
                const video = document.querySelector('video');
                if (!video || video.paused || video.ended || video.seeking) return null;
                return [video.currentTime, video.playbackRate];
            })()
            """
        task = Task { @MainActor [weak view] in
            while !Task.isCancelled, let view {
                let result = try? await view.evaluateJavaScript(script, in: nil, contentWorld: .defaultClient)
                guard !Task.isCancelled else { return }
                if let media = result as? [Double], media.count == 2, media[0].isFinite, media[0] >= 0 {
                    sample(media[0], media[1])
                } else {
                    sample(nil, 1)
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}

#if os(iOS)
private struct YouTubeEmbedWebView: UIViewRepresentable {
    let videoID: String
    let onPlaybackSample: (TimeInterval?, Double) -> Void

    func makeCoordinator() -> YouTubeListeningObserver { YouTubeListeningObserver() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: config)
        context.coordinator.observe(view, sample: onPlaybackSample)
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
    let onPlaybackSample: (TimeInterval?, Double) -> Void

    func makeCoordinator() -> YouTubeListeningObserver { YouTubeListeningObserver() }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero)
        context.coordinator.observe(view, sample: onPlaybackSample)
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
