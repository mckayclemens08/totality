import AuthenticationServices
import Foundation
import SwiftUI
import TotalityCore
import TotalityUI
import UniformTypeIdentifiers

/// Every place music comes from: your files, the three services and your own servers.
struct MusicConnectionsSheet: View {
    let model: MusicModel
    let onClose: () -> Void
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var showingFiles = false
    @State private var showingImporter = false
    @State private var showingAddServer = false
    @State private var showingSpotifySetup = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metric.tileGap) {
                    if model.isImporting || model.isSyncing {
                        ProgressView(model.isImporting ? "Adding your music…" : "Syncing library…").itemCard()
                    }
                    GlassGroup {
                        filesRow
                        ForEach(model.connections, id: \.provider) { status in
                            Divider()
                            serviceRow(status)
                        }
                        ForEach(model.catalog.servers) { server in
                            Divider()
                            serverRow(server)
                        }
                        Divider()
                        Button { showingAddServer = true } label: {
                            row("Your music server", detail: nil, icon: "iphone", color: CoverTone.all[5].color, trailing: "Add")
                        }
                        .buttonStyle(SoftPress())
                    }
                    Text("Your sign-ins stay on this iPhone.")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                .padding(Space.s4)
                // The sample's rows are made up, so they do nothing to the real sign-ins.
                .allowsHitTesting(!model.isSample)
                .fitsSheet()
            }
            .sheetHeader("Connections", onClose: onClose)
            .navigationDestination(isPresented: $showingFiles) { files }
        }
        .underGrabber()
        .picksFiles(isPresented: $showingImporter, types: MusicHomeView.supportedAudioTypes, multiple: true) { urls in
            Task { await model.importFiles(urls) }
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
        .alert("Music", isPresented: Binding(
            get: { model.notice != nil && !showingAddServer && !showingSpotifySetup },
            set: { if !$0 { model.notice = nil } }
        )) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
    }

    private func row(_ name: String, detail: String?, icon: String, color: Color, trailing: String? = nil) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            TileIconSquare(icon, color: color)
            VStack(alignment: .leading, spacing: Space.hairline * 2) {
                Text(name)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                if let detail {
                    Text(detail)
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: Space.s2)
            if let trailing {
                Text(trailing)
                    .font(Typeface.tileRow)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .frame(minHeight: Metric.headerButton)
        .padding(.vertical, Space.s2)
        .contentShape(Rectangle())
    }

    private func songs(_ count: Int) -> String {
        count == 1 ? "1 song" : "\(count.formatted()) songs"
    }

    private var uploads: [MusicTrack] { model.catalog.tracks.filter { $0.source == .upload } }

    private var filesRow: some View {
        let counts = model.fileCounts
        return Button { showingFiles = true } label: {
            row(
                "Your files", detail: "\(songs(counts.songs)) · \(counts.synced.formatted()) synced",
                icon: "folder", color: CoverTone.all[4].color
            )
        }
        .buttonStyle(SoftPress())
    }

    private var files: some View {
        let theme = Theme.current
        return ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                HeaderPill("Choose files", systemImage: "folder.badge.plus", isProminent: true, expands: true) {
                    showingImporter = true
                }
                VStack(alignment: .leading, spacing: Space.s3) {
                    Toggle(
                        "Sync all my files",
                        isOn: Binding(
                            get: { model.catalog.syncAllUploads },
                            set: { on in Task { await model.setSyncAllUploads(on) } }
                        )
                    )
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    Text("Encrypted on this iPhone before they’re saved. Synced files can be up to 2 GB each.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .itemCard()
                if !uploads.isEmpty {
                    MusicRowCard(items: uploads) { track in
                        HStack(spacing: Space.s3) {
                            VStack(alignment: .leading, spacing: Space.hairline * 2) {
                                Text(track.title)
                                    .font(Typeface.callout)
                                    .foregroundStyle(theme.textPrimary.color)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(max(0, track.byteCount)), countStyle: .file))
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                            Spacer(minLength: 0)
                            Toggle(
                                isOn: Binding(
                                    get: { track.syncAudio },
                                    set: { on in Task { await model.setSyncAudio(track, on: on) } }
                                )
                            ) {
                                Text("Sync \(track.title) to other devices")
                            }
                            .toggleStyle(GlassToggleStyle(showsLabel: false))
                        }
                        .padding(Space.s4)
                    }
                }
            }
            .padding(Space.s4)
        }
        .pushedHeader("Your files")
    }

    @ViewBuilder
    private func serviceRow(_ status: StreamingConnectionStatus) -> some View {
        let count = model.songCount(from: status.provider)
        let detail: String? = switch (status.provider, status.isConnected) {
        case (.spotify, _): "Plays in the Spotify app"
        case (.youTubeMusic, _): "Plays in its own window"
        case (_, true): songs(count)
        default: nil
        }
        let icon = status.provider == .youTubeMusic ? "play.fill" : "music.note"
        let color = status.provider == .spotify ? CoverTone.all[2].color : Theme.current.clay.color
        if status.isConnected {
            Menu {
                switch status.provider {
                case .appleMusic:
                    Button("Refresh library", systemImage: "arrow.clockwise") { Task { await model.connectAppleMusic() } }
                    Button("Disconnect", systemImage: "link.badge.minus", role: .destructive) {
                        Task { await model.disconnectAppleMusic() }
                    }
                case .spotify:
                    Button("Sync library", systemImage: "arrow.clockwise") { Task { await model.syncSpotify() } }
                    Button("Reconnect", systemImage: "link") { startSpotifyOAuth() }
                    Button("Disconnect", systemImage: "link.badge.minus", role: .destructive) {
                        Task { await model.disconnectSpotify() }
                    }
                case .youTubeMusic:
                    Button("Sync library", systemImage: "arrow.clockwise") { Task { await model.syncYouTubeMusic() } }
                    Button("Reconnect", systemImage: "link") { startYouTubeOAuth() }
                    Button("Disconnect", systemImage: "link.badge.minus", role: .destructive) {
                        Task { await model.disconnectYouTubeMusic() }
                    }
                default: EmptyView()
                }
            } label: {
                row(status.provider.displayName, detail: detail, icon: icon, color: color)
            }
            .accessibilityHint("Manage \(status.provider.displayName)")
        } else {
            Button {
                switch status.provider {
                case .appleMusic: Task { await model.connectAppleMusic() }
                case .spotify: startSpotifyOAuth()
                case .youTubeMusic: startYouTubeOAuth()
                default: break
                }
            } label: {
                row(status.provider.displayName, detail: detail, icon: icon, color: color, trailing: "Connect")
            }
            .buttonStyle(SoftPress())
            if status.provider == .appleMusic, model.appleMusicRefused {
                Text("Apple Music is off for Totality. Your own files still play.")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
                SystemSettingsPill()
            }
        }
    }

    private func serverRow(_ server: OpenSubsonicServer) -> some View {
        Menu {
            Button("Sync", systemImage: "arrow.clockwise") { Task { await model.syncOpenSubsonicServer(server) } }
            Button("Remove", systemImage: "trash", role: .destructive) {
                Task { await model.removeOpenSubsonicServer(server) }
            }
        } label: {
            row(server.name, detail: "\(server.baseURL) · \(server.username)", icon: "server.rack", color: CoverTone.all[5].color)
        }
        .accessibilityHint("Manage \(server.name)")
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
}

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
                    Text("Spotify needs a free Client ID of your own, so your music goes straight between this iPhone and Spotify.")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("1. At developer.spotify.com/dashboard, make an app with this Redirect URI")
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        HStack(spacing: Space.s2) {
                            Text(MusicProviderManager.spotifyRedirectURI)
                                .font(Typeface.caption.monospaced())
                                .foregroundStyle(theme.textPrimary.color)
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                            HeaderPill(copiedRedirect ? "Copied" : "Copy") {
                                copiedRedirect = Clipboard.copy(MusicProviderManager.spotifyRedirectURI)
                            }
                        }
                    }
                    .itemCard()

                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("2. Paste its Client ID")
                            .font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        TextField("Client ID", text: $clientID, prompt: .prompt("Client ID"))
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .raisedField(.line)
                    }
                    .itemCard()

                    HeaderPill("Connect Spotify", isProminent: true, expands: true) {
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
            .sheetHeader("Connect Spotify", close: "Cancel", onClose: { onFinish(false) })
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
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("Works with Navidrome, Jellyfin and other OpenSubsonic servers")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                    GlassGroup {
                        VStack(alignment: .leading, spacing: Space.s3) {
                            TextField("Name", text: $name, prompt: .prompt("Name"))
                                .raisedField()
                            TextField("https://music.example.com", text: $url, prompt: .prompt("https://music.example.com"))
                                #if os(iOS)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                #endif
                                .autocorrectionDisabled()
                                .raisedField()
                            TextField("Username", text: $username, prompt: .prompt("Username"))
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                #endif
                                .autocorrectionDisabled()
                                .raisedField()
                            SecureField("Password", text: $password, prompt: .prompt("Password"))
                                .raisedField()
                        }
                        .padding(.vertical, Space.s2)
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
            }
            .sheetHeader("Add server", close: "Cancel", onClose: onDone) {
                HeaderPill("Connect", isProminent: true, action: connect)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
            }
        }
    }

    private func connect() {
        Task {
            await model.addOpenSubsonicServer(name: name, baseURL: url, username: username, password: password)
            onDone()
        }
    }
}
