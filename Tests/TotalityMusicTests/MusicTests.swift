import CryptoKit
import Foundation
import Testing
import TotalityCore
@testable import TotalityMusic

final class MusicMemoryStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]

    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { blobs.removeValue(forKey: name) } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
    func exists(_ name: String) throws -> Bool { lock.withLock { blobs[name] != nil } }
}

private final class MusicMemoryKeyStore: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    func load(_ name: String) throws -> Data? { lock.withLock { items[name] } }
    func save(_ data: Data, as name: String) throws { lock.withLock { items[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { items.removeValue(forKey: name) } }
}

@MainActor
@Suite("Totality Music")
struct MusicTests {
    private func makeWAVData(seconds: Double = 0.25) -> Data {
        let sampleRate: UInt32 = 22_050
        let sampleCount = Int(Double(sampleRate) * seconds)
        let dataBytes = UInt32(sampleCount * 2)
        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        var chunkSize = UInt32(36 + dataBytes).littleEndian
        data.append(Data(bytes: &chunkSize, count: 4))
        data.append(contentsOf: "WAVEfmt ".utf8)
        var fmtSize = UInt32(16).littleEndian
        data.append(Data(bytes: &fmtSize, count: 4))
        var audioFormat = UInt16(1).littleEndian
        var channels = UInt16(1).littleEndian
        var rate = sampleRate.littleEndian
        var byteRate = (sampleRate * 2).littleEndian
        var blockAlign = UInt16(2).littleEndian
        var bits = UInt16(16).littleEndian
        data.append(Data(bytes: &audioFormat, count: 2))
        data.append(Data(bytes: &channels, count: 2))
        data.append(Data(bytes: &rate, count: 4))
        data.append(Data(bytes: &byteRate, count: 4))
        data.append(Data(bytes: &blockAlign, count: 2))
        data.append(Data(bytes: &bits, count: 2))
        data.append(contentsOf: "data".utf8)
        var dataLen = dataBytes.littleEndian
        data.append(Data(bytes: &dataLen, count: 4))
        data.append(Data(count: Int(dataBytes)))
        return data
    }

    @Test func importsEncryptsPlaysBackAndDeletesUploadedAudioAndPlaylists() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("music-vault-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let sourceFile = dir.appendingPathComponent("Midnight_Demo.wav")
        let wavBytes = makeWAVData()
        try wavBytes.write(to: sourceFile)

        let store = try FileBlobStore(directory: dir.appendingPathComponent("Vault", isDirectory: true))
        let key = try ContentRootKey.generate()
        let vault = MusicVault(store: store, rootKey: key, cacheDirectory: dir.appendingPathComponent("Cache", isDirectory: true))
        let model = MusicModel(vault: vault)
        await model.load()

        #expect(model.catalog.tracks.isEmpty)
        await model.importFiles([sourceFile])
        #expect(model.catalog.tracks.count == 1)
        let uploaded = try #require(model.catalog.tracks.first)
        #expect(uploaded.title == "Midnight_Demo")
        #expect(uploaded.source == .upload)
        #expect(uploaded.source.privacyBadge == "End-to-end encrypted")

        // Verify stored blob is encrypted ciphertext, not plaintext WAV header.
        let sealedNames = try store.names().filter { $0.hasSuffix(MusicVault.audioSuffix) }
        #expect(sealedNames.count == 1)
        let sealedBytes = try #require(try store.read(sealedNames[0]))
        #expect(!sealedBytes.starts(with: Data("RIFF".utf8)))

        // Verify decryption produces exact original bytes.
        let decryptedURL = try await vault.preparePlayableFile(for: uploaded)
        let decryptedBytes = try Data(contentsOf: decryptedURL)
        #expect(decryptedBytes == wavBytes)

        // Create mixed-source playlist and search through MusicModule.
        let spotifyTrack = MusicTrack(title: "Morning Rain", artist: "K. Tanaka", source: .spotify, sourceID: "spotify:track:123")
        var updated = model.catalog
        updated.tracks.append(spotifyTrack)
        _ = try await vault.saveCatalog(updated)
        await model.reload()

        await model.createPlaylist(name: "Late Night Mix", initialTrack: uploaded)
        let playlist = try #require(model.catalog.playlists.first)
        await model.add(spotifyTrack, to: playlist.id)
        let inPlaylist = model.tracks(in: try #require(model.catalog.playlists.first))
        #expect(inPlaylist.count == 2)

        let module = MusicModule(vault: vault)
        #expect(try await module.search("mix late").map(\.itemID) == ["playlist:\(playlist.id.uuidString)"])
        let hits = try await module.search("midnight")
        #expect(hits.count == 1)
        #expect(hits.first?.module == .player)

        // Delete removes blobs cleanly.
        await model.deleteTrack(uploaded)
        #expect((try store.names().filter { $0.hasSuffix(MusicVault.audioSuffix) }).isEmpty)
    }

    @Test func twoUserIsolationUser2CannotDecryptUser1MusicOrReadTokens() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("music-twouser-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let sourceFile = dir.appendingPathComponent("SecretTrack.wav")
        try makeWAVData().write(to: sourceFile)

        let user1Store = try FileBlobStore(directory: dir.appendingPathComponent("U1", isDirectory: true))
        let user1Key = try ContentRootKey.generate()
        let user1Vault = MusicVault(store: user1Store, rootKey: user1Key)
        let meta = await ImportedAudioInfo.extract(from: sourceFile, fallbackFilename: sourceFile.lastPathComponent)
        let track = try await user1Vault.importAudioFile(from: sourceFile, metadata: meta)

        // User 2 opens User 1's store with User 2's different ContentRootKey.
        let user2Key = try ContentRootKey.generate()
        let user2Vault = MusicVault(store: user1Store, rootKey: user2Key)
        let user2Catalog = try await user2Vault.loadCatalog()
        #expect(user2Catalog.tracks.isEmpty)
        await #expect(throws: Error.self) {
            _ = try await user2Vault.preparePlayableFile(for: track)
        }

        // Keychain accounts cornered by AccountKeyStore isolate User 1 & User 2 OpenSubsonic/Spotify tokens.
        let sharedKeyStore = MusicMemoryKeyStore()
        let u1AccountKeys = AccountKeyStore(sharedKeyStore, account: "user1")
        let u2AccountKeys = AccountKeyStore(sharedKeyStore, account: "user2")
        let serverID = UUID()
        let client1 = OpenSubsonicClient(keyStore: u1AccountKeys)
        let client2 = OpenSubsonicClient(keyStore: u2AccountKeys)
        try client1.savePassword("subsonic-secret-u1", for: serverID)
        #expect(try client1.loadPassword(for: serverID) == "subsonic-secret-u1")
        #expect(try client2.loadPassword(for: serverID) == nil)
    }

    @Test func audioFocusCoordinatorSwitchesCleanlyBetweenReaderAndMusic() async {
        let coordinator = AudioTransportCoordinator()
        var readerPaused = false
        var musicPaused = false
        coordinator.registerPauseHandler(for: .reader) { readerPaused = true }
        coordinator.registerPauseHandler(for: .player) { musicPaused = true }

        coordinator.claimFocus(for: .reader, summary: NowPlayingSummary(module: .reader, title: "Book", badge: .readerListen, isPlaying: true))
        #expect(coordinator.activeModule == .reader)
        #expect(!musicPaused)

        coordinator.claimFocus(for: .player, summary: NowPlayingSummary(module: .player, title: "Song", badge: .uploaded, isPlaying: true))
        #expect(readerPaused)
        #expect(coordinator.activeModule == .player)

        coordinator.claimFocus(for: .reader)
        #expect(musicPaused)
    }

    @Test func connectedSpotifyHasStatusBeforeTracksSync() async throws {
        let keyStore = MusicMemoryKeyStore()
        let provider = MusicProviderManager(spotifyClientID: "fixture", spotifyStore: keyStore)
        let token = OAuthTokenBundle(accessToken: "fixture-token", expiresAt: Date().addingTimeInterval(600),
                                     scopes: "user-library-read")
        try provider.saveToken(token, to: keyStore, name: "spotify.oauth")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = MusicVault(store: MusicMemoryStore(), rootKey: try .generate(), cacheDirectory: directory)
        let model = MusicModel(vault: vault, providers: provider)
        await model.load()
        #expect(model.catalog.tracks.isEmpty)
        #expect(model.connectedLibraryStatus?.contains("Spotify") == true)
        #expect(model.glance?.lines == [model.connectedLibraryStatus ?? ""])
    }

    @Test func spotifyPlaylistsAndPlaybackUseTheEmbeddedDevice() async throws {
        let keyStore = MusicMemoryKeyStore()
        let provider = MusicProviderManager(spotifyClientID: "fixture", spotifyStore: keyStore) { request in
            let url = try #require(request.url)
            #expect(url.host == "api.spotify.com")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
            let json: String
            switch url.path {
            case "/v1/me/playlists" where request.httpMethod == "POST":
                let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
                #expect(body?["public"] as? Bool == false)
                #expect(body?["name"] as? String == "New Playlist")
                json = #"{"id":"Created","name":"New Playlist"}"#
            case "/v1/me/playlists":
                if url.query == "offset=1" {
                    json = #"{"items":[{"id":"Second","name":"Second"}],"next":null}"#
                } else {
                    json = #"{"items":[{"id":"First","name":"First"}],"next":"https://api.spotify.com/v1/me/playlists?offset=1"}"#
                }
            case "/v1/playlists/Created/items":
                #expect(request.httpMethod == "POST")
                let body = try JSONDecoder().decode([String: [String]].self, from: try #require(request.httpBody))
                #expect(body["uris"] == ["spotify:track:found"])
                json = #"{"snapshot_id":"new"}"#
            case "/v1/playlists/First/items":
                json = #"{"items":[{"item":{"uri":"spotify:track:one","name":"One"}},{"track":{"uri":"spotify:track:two","name":"Two"}}],"next":null}"#
            case "/v1/search":
                #expect(url.absoluteString.contains("%2B"))
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ==
                        [URLQueryItem(name: "q", value: "AC+DC"), URLQueryItem(name: "type", value: "track"),
                         URLQueryItem(name: "limit", value: "10")])
                json = #"{"tracks":{"items":[{"uri":"spotify:track:found","name":"Found"}]}}"#
            case "/v1/me/player/devices":
                json = #"{"devices":[{"id":"speaker","name":"Kitchen","type":"Speaker","is_active":true},{"id":"phone","name":"iPhone","type":"Smartphone","is_active":false}]}"#
            case "/v1/me/player/play":
                #expect(request.httpMethod == "PUT")
                #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ==
                        [URLQueryItem(name: "device_id", value: "phone")])
                let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
                if let context = body?["context_uri"] as? String {
                    #expect(context == "spotify:playlist:First")
                } else {
                    #expect(body?["uris"] as? [String] == ["spotify:track:one", "spotify:track:two"])
                }
                json = "{}"
            default:
                Issue.record("Unexpected Spotify endpoint")
                json = "{}"
            }
            return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let token = OAuthTokenBundle(accessToken: "fixture-token", expiresAt: Date().addingTimeInterval(600),
                                     scopes: "user-read-playback-state user-modify-playback-state playlist-modify-private")
        try provider.saveToken(token, to: keyStore, name: "spotify.oauth")

        let playlists = try await provider.fetchSpotifyPlaylists()
        #expect(playlists.map(\.id) == ["First", "Second"])
        let first = try #require(playlists.first)
        let tracks = try await provider.fetchSpotifyPlaylistTracks(first)
        #expect(tracks.map(\.title) == ["One", "Two"])
        let phone = try #require(try await provider.spotifyDevices().first)
        #expect(phone.id == "phone")
        try await provider.spotifyPlay(.tracks(tracks.map(\.sourceID)), on: phone.id)
        try await provider.spotifyPlay(.playlist(first), on: phone.id)
        let matches = try await provider.searchSpotifyTracks("AC+DC")
        #expect(matches.map(\.sourceID) == ["spotify:track:found"])
        let created = try await provider.createSpotifyPlaylist(name: " New Playlist ")
        #expect(created.id == "Created")
        try await provider.addSpotifyTrack(try #require(matches.first), to: created)
    }

    @Test func legacyOpenSubsonicTrackLooksUpAndDecodesCoverArt() async throws {
        let server = OpenSubsonicServer(name: "Test", baseURL: "https://music.example.invalid", username: "demo")
        let fixture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+yuzsAAAAASUVORK5CYII=")!
        let client = OpenSubsonicClient(keyStore: MusicMemoryKeyStore()) { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let requested = query.first { $0.name == "id" }?.value
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.lastPathComponent == "getSong.view" {
                #expect(requested == "song-id")
                return (Data(#"{"subsonic-response":{"status":"ok","song":{"coverArt":"cover-id"}}}"#.utf8), response)
            }
            #expect(url.lastPathComponent == "getCoverArt.view")
            #expect(requested == "cover-id")
            #expect(query.first { $0.name == "size" }?.value == "500")
            return (fixture, response)
        }
        try client.savePassword("synthetic", for: server.id)
        let track = MusicTrack(title: "Legacy", source: .openSubsonic, sourceID: "song-id", serverID: server.id)
        let artwork = try #require(try await client.coverArtwork(for: track, server: server))
        #expect(artwork.starts(with: [0xff, 0xd8, 0xff]))
    }

    @Test func openSubsonicAndProviderOAuthURLGenerationAndHonestStatuses() async throws {
        let keyStore = MusicMemoryKeyStore()
        let server = OpenSubsonicServer(name: "Navidrome", baseURL: "https://music.usetotality.invalid", username: "mckay")
        let client = OpenSubsonicClient(keyStore: keyStore) { url in
            let payload: [String: Any] = [
                "subsonic-response": [
                    "status": "ok",
                    "randomSongs": [
                        "song": [
                            [
                                "id": "s-99",
                                "title": "Alpine Ridge",
                                "artist": "Totality Band",
                                "album": "Demos",
                                "duration": 212,
                                "suffix": "flac",
                                "size": 24_000_000,
                            ],
                        ],
                    ],
                ],
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (data, response)
        }

        let songs = try await client.fetchTracks(server: server, password: "demo-password")
        #expect(songs.count == 1)
        #expect(songs[0].title == "Alpine Ridge")
        #expect(songs[0].source == .openSubsonic)
        #expect(songs[0].source.privacyBadge == "Direct to your server")

        try client.savePassword("demo-password", for: server.id)
        let stream = try client.streamURL(for: songs[0], server: server)
        #expect(stream.absoluteString.contains("stream.view"))
        #expect(stream.absoluteString.contains("u=mckay"))
        #expect(!stream.absoluteString.contains("demo-password"))

        let providers = MusicProviderManager(spotifyClientID: "sp-client", googleClientID: "g-client", spotifyStore: keyStore, ytMusicStore: keyStore)
        let pkce = MusicProviderManager.PKCEChallenge()
        let spURL = try providers.spotifyAuthURL(pkce: pkce)
        let ytURL = try providers.youTubeAuthURL(pkce: pkce)
        #expect(spURL.absoluteString.contains("accounts.spotify.com"))
        #expect(ytURL.absoluteString.contains("youtube.readonly"))
        let statuses = providers.connectionStatuses(appleAuthorized: false)
        #expect(statuses.count == 3)
        #expect(statuses.allSatisfy { !$0.isConnected })

        let savedOnly = MusicProviderManager(
            spotifyClientID: nil,
            googleClientID: "973899545310-example.apps.googleusercontent.com",
            spotifyStore: keyStore,
            ytMusicStore: keyStore
        )
        #expect(savedOnly.spotifyClientID == nil)
        try savedOnly.saveSpotifyClientID("  sp-saved-123  ")
        #expect(savedOnly.spotifyClientID == "sp-saved-123")
        #expect(savedOnly.youTubeCallbackScheme == "com.googleusercontent.apps.973899545310-example")
        #expect(savedOnly.resolvedYouTubeRedirectURI == "com.googleusercontent.apps.973899545310-example:/oauth2redirect")
        let ytGoogleURL = try savedOnly.youTubeAuthURL(pkce: pkce)
        #expect(ytGoogleURL.absoluteString.contains("oauth2redirect"))
        try savedOnly.saveSpotifyClientID("")
        #expect(savedOnly.spotifyClientID == nil)
    }
}


extension MusicTests {
    @Test func askUndoRestoresEmptyQueueAndLeavesOlderDuplicateInPlace() async throws {
        let vault = MusicVault(store: MusicMemoryStore(), rootKey: try .generate())
        let music = MusicModel(vault: vault)
        let first = MusicTrack(title: "Oslo", source: .youTubeMusic, sourceID: "oslo")
        let next = MusicTrack(title: "Bergen", source: .youTubeMusic, sourceID: "bergen")
        _ = try await vault.saveCatalog(MusicCatalog(tracks: [first, next]))
        await music.load()
        let empty = try #require(music.playNextForAsk(next.id))
        #expect(music.unqueueForAsk(next.id, info: empty))
        #expect(music.queue.isEmpty)
        music.playNext(first)
        music.playNext(next)
        music.playNext(first)
        let original = music.queue
        let info = try #require(music.playNextForAsk(next.id))
        #expect(music.unqueueForAsk(next.id, info: info))
        #expect(music.queue == original)
        #expect(!music.unqueueForAsk(next.id, info: info))
    }

    @Test func catalogReloadUpdatesTilesAndPlaylistsWithoutInterruptingPlayback() async throws {
        let vault = MusicVault(store: MusicMemoryStore(), rootKey: try .generate())
        let music = MusicModel(vault: vault)
        let playing = MusicTrack(title: "Oslo", source: .youTubeMusic, sourceID: "oslo")
        let added = MusicTrack(title: "Bergen", source: .youTubeMusic, sourceID: "bergen")
        _ = try await vault.saveCatalog(MusicCatalog(tracks: [playing]))
        await music.load()
        await music.play(playing)
        music.enqueue(playing)
        let queue = music.queue

        var synced = music.catalog
        synced.tracks = [added]
        synced.removedTrackDates[playing.id] = Date().addingTimeInterval(1)
        synced.playlists = [MusicPlaylist(name: "Norway", trackIDs: [added.id])]
        _ = try await vault.saveCatalog(synced)
        await music.reload()
        #expect(music.catalog.tracks.map(\.id) == [added.id])
        #expect(music.catalog.playlists.first?.trackIDs == [added.id])
        #expect(music.queue == queue && music.activeYouTubeTrack?.id == playing.id)
        #expect(music.glance?.lines.first?.contains("Bergen") == true)
    }

    @Test func homeSearchMatchesAccentsAndWordsAcrossFieldsInAnyOrder() async throws {
        let vault = MusicVault(store: MusicMemoryStore(), rootKey: try .generate())
        let song = MusicTrack(title: "Águas de Março", artist: "Elis Regina", album: "Elis & Tom", source: .spotify, sourceID: "track")
        _ = try await vault.saveCatalog(MusicCatalog(tracks: [song]))
        let module = MusicModule(vault: vault)
        #expect(try await module.search("REGINA marco aguas").map(\.itemID) == [song.id.uuidString])
        #expect(try await module.search("marco spotify tom").count == 1)
        #expect(try await module.search("marco coltrane").isEmpty)
        #expect(try await module.search("  ").isEmpty)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await module.search("marco")
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }

    @Test func explicitTrackRequestWaitsForLoadAndChecksTheLatestCatalogOnce() async throws {
        let vault = MusicVault(store: MusicMemoryStore(), rootKey: try .generate())
        let music = MusicModel(vault: vault)
        let track = MusicTrack(title: "Oslo", source: .youTubeMusic, sourceID: "track")
        music.requestedItemID = track.id.uuidString
        await music.playRequestedTrack()
        #expect(music.requestedItemID == track.id.uuidString)
        await music.load()
        #expect(music.activeYouTubeTrack == nil)
        await music.playRequestedTrack()
        #expect(music.requestedItemID == nil && music.notice != nil)

        _ = try await vault.saveCatalog(MusicCatalog(tracks: [track]))
        music.requestedItemID = track.id.uuidString
        await music.playRequestedTrack()
        #expect(music.activeYouTubeTrack?.id == track.id && music.requestedItemID == nil)

        let unsupported = MusicTrack(title: "Flight", source: .openSubsonic, sourceID: "removed-server-track", serverID: UUID())
        _ = try await vault.saveCatalog(MusicCatalog(tracks: [track, unsupported]))
        music.requestedItemID = unsupported.id.uuidString
        await music.playRequestedTrack()
        #expect(music.requestedItemID == nil && music.notice?.contains("removed") == true)
    }

    @Test func spotifyShareUsesOnlyTheConfirmedCatalogTrack() throws {
        let pendingTrack = SpotifyPlaybackRequest(title: "First song", subtitle: "Starting", source: .tracks(["spotify:track:111AAA"]))
        let playlist = SpotifyPlaylist(id: "111AAA", name: "My private playlist")
        let request = SpotifyPlaybackRequest(title: playlist.name, subtitle: "Spotify playlist", source: .playlist(playlist))
        #expect(pendingTrack.shareItem(currentTrack: nil) == nil)
        #expect(request.shareItem(currentTrack: nil) == nil)
        for uri in ["111AAA", "spotify:playlist:111AAA", "spotify:album:111AAA", "spotify:local:Track", "spotify::track:111AAA"] {
            let reported = SpotifyCurrentTrack(uri: uri, title: playlist.name, artists: "", album: "", artwork: nil)
            #expect(request.shareItem(currentTrack: reported) == nil)
        }

        let current = SpotifyCurrentTrack(uri: "spotify:track:6L89mwZXSOwYl76YXfX13s", title: "Motion Sickness",
                                          artists: "Phoebe Bridgers", album: "Stranger in the Alps", artwork: nil)
        let share = try #require(request.shareItem(currentTrack: current))
        let chat = share.chatRequest()
        #expect(chat.link?.absoluteString == "https://open.spotify.com/track/6L89mwZXSOwYl76YXfX13s")
        #expect(chat.messageText == "Motion Sickness — Phoebe Bridgers\nhttps://open.spotify.com/track/6L89mwZXSOwYl76YXfX13s")
        #expect(chat.ref.module == .player && chat.ref.kind == .audio)

        let post = share.socialDraft()
        #expect(post.title == "Motion Sickness — Phoebe Bridgers")
        #expect(post.body == "https://open.spotify.com/track/6L89mwZXSOwYl76YXfX13s")
        #expect(post.source.module == .player)
    }

    @Test func youtubeShareRequiresPublicMetadataForThatVideo() throws {
        let track = MusicTrack(title: "Saved title", source: .youTubeMusic, sourceID: "dQw4w9WgXcQ")
        func metadata(_ privacy: String, videoID: String = "dQw4w9WgXcQ") -> Data {
            Data("""
                {"items":[{"id":"\(videoID)","status":{"privacyStatus":"\(privacy)"},
                "snippet":{"title":"Never Gonna Give You Up","channelTitle":"Rick Astley"}}]}
                """.utf8)
        }
        let share = try #require(MusicProviderManager.publicYouTubeShareItem(for: track, from: metadata("public")))
        #expect(share.url.absoluteString == "https://music.youtube.com/watch?v=dQw4w9WgXcQ")
        #expect(share.headline == "Never Gonna Give You Up — Rick Astley")
        for privacy in ["private", "unlisted", ""] {
            #expect(MusicProviderManager.publicYouTubeShareItem(for: track, from: metadata(privacy)) == nil)
        }
        #expect(MusicProviderManager.publicYouTubeShareItem(for: track, from: metadata("public", videoID: "abcdefghijk")) == nil)
        #expect(MusicProviderManager.publicYouTubeShareItem(for: track, from: Data(#"{"items":[]}"#.utf8)) == nil)
        let upload = MusicTrack(title: track.title, source: .upload, sourceID: track.sourceID)
        #expect(MusicProviderManager.publicYouTubeShareItem(for: upload, from: metadata("public")) == nil)
    }

    @Test func appleMusicLibraryIDsNeedAProviderLinkToASpecificSong() {
        #expect(MusicProviderManager.appleCatalogSongID(playingID: "1523890123", providerURL: nil) == "1523890123")
        #expect(MusicProviderManager.appleCatalogSongID(playingID: "i.local", providerURL: nil) == nil)
        let album = "https://music.apple.com/us/album/stranger-in-the-alps/1523890110"
        #expect(MusicProviderManager.appleCatalogSongID(playingID: "i.local", providerURL: URL(string: album)) == nil)
        #expect(MusicProviderManager.appleCatalogSongID(playingID: "i.local", providerURL: URL(string: "https://music.apple.com/us/album/song/1523890110")) == nil)
        #expect(MusicProviderManager.appleCatalogSongID(playingID: "i.library", providerURL: URL(string: album + "?i=1523890123")) == "1523890123")
        let playlist = URL(string: "https://music.apple.com/us/playlist/my-library/pl.example?i=1523890123")
        #expect(MusicProviderManager.appleCatalogSongID(playingID: "i.local", providerURL: playlist) == nil)
    }
}

@Test @MainActor func albumsAndLikedComeFromTheLibraryAndATabLeavesConnections() throws {
    let model = MusicModel(vault: MusicVault(store: MusicMemoryStore(), rootKey: try ContentRootKey.generate(), cacheDirectory: nil))
    model.catalog.tracks = [
        MusicTrack(title: "One", artist: "A", album: "First", source: .upload, sourceID: "1", isLiked: true),
        MusicTrack(title: "Two", artist: "A", album: "First", source: .spotify, sourceID: "2"),
        MusicTrack(title: "Three", artist: "B", source: .upload, sourceID: "3"),
    ]
    #expect(model.albums.map(\.name) == ["First"])
    #expect(model.albums.first?.tracks.count == 2)
    #expect(model.likedTracks.map(\.title) == ["One"])
    #expect(MusicFilterTab.allCases.map(\.rawValue) == ["Library", "Playlists", "Liked", "Albums"])
    model.showingConnections = true
    model.selectTab(.liked)
    #expect(!model.showingConnections)
}

@Test func aRowSaysWhichServiceASongIsFrom() {
    func detail(_ source: MusicSourceKind, _ artist: String = "The Pines") -> String {
        MusicTrack(title: "Slow Water", artist: artist, source: source, sourceID: "1").rowDetail
    }
    #expect(detail(.appleMusic) == "The Pines · Apple Music")
    #expect(detail(.upload) == "The Pines · your file")
    #expect(detail(.openSubsonic) == "The Pines · your server")
    #expect(detail(.spotify, "") == "Spotify")
}

@Test @MainActor func disconnectingAppleMusicForgetsOnlyItsSongs() async throws {
    let model = MusicModel(vault: MusicVault(store: MusicMemoryStore(), rootKey: try ContentRootKey.generate(), cacheDirectory: nil),
                           providers: MusicProviderManager(spotifyStore: MusicMemoryKeyStore()))
    model.catalog.tracks = [
        MusicTrack(title: "One", source: .appleMusic, sourceID: "1"),
        MusicTrack(title: "Two", source: .upload, sourceID: "2"),
    ]
    await model.disconnectAppleMusic()
    #expect(model.catalog.tracks.map(\.title) == ["Two"])
    #expect(model.connections.first { $0.provider == .appleMusic }?.isConnected == false)
    #expect(model.notice?.contains("iPhone Settings") == true)
}
