import Foundation
import Testing
import TotalityCore
@testable import TotalityMusic

private final class ServiceKeyStore: KeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]

    func load(_ name: String) throws -> Data? { lock.withLock { items[name] } }
    func save(_ data: Data, as name: String) throws { lock.withLock { items[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { items.removeValue(forKey: name) } }
}

private func reply(_ url: URL, _ json: Any, status: Int = 200, type: String = "application/json") -> (Data, URLResponse) {
    let data = (json as? Data) ?? (try! JSONSerialization.data(withJSONObject: json))
    return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": type])!)
}

private func value(_ name: String, in url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}

private func songs(_ range: Range<Int>) -> [String: Any] {
    ["subsonic-response": ["status": "ok", "searchResult3": ["song": range.map {
        ["id": "s\($0)", "title": "Song \($0)", "album": $0 < 2 ? "Kept" : "Other", "duration": 1, "suffix": "mp3"] as [String: Any]
    }]]]
}

@MainActor
@Suite("Music services")
struct MusicServiceTests {
    private func googleStore(expired: Bool) throws -> ServiceKeyStore {
        let store = ServiceKeyStore()
        let bundle = OAuthTokenBundle(accessToken: "old", refreshToken: "refresh",
                                      expiresAt: Date().addingTimeInterval(expired ? -30 * 86_400 : 3600))
        try store.save(JSONEncoder().encode(bundle), as: "ytmusic.oauth")
        return store
    }

    @Test func youTubeRenewsAfterAMonthAndReadsEveryPage() async throws {
        let store = try googleStore(expired: true)
        let providers = MusicProviderManager(googleClientID: "g", ytMusicStore: store, googleRequest: { request in
            let url = request.url!
            if url.host == "oauth2.googleapis.com" { return reply(url, ["access_token": "new", "expires_in": 3600]) }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer new")
            let page = value("pageToken", in: url).flatMap(Int.init) ?? 0
            var json: [String: Any] = ["items": (0..<50).map {
                ["id": "v\(page)-\($0)", "snippet": ["title": "T", "channelTitle": "C"]] as [String: Any]
            }]
            if page < 39 { json["nextPageToken"] = String(page + 1) }
            return reply(url, json)
        })
        let tracks = try await providers.fetchYouTubeLikedTracks()
        #expect(tracks.count == 2000)
        #expect(Set(tracks.map(\.sourceID)).count == 2000)
        #expect(providers.loadToken(from: store, name: "ytmusic.oauth")?.refreshToken == "refresh")
    }

    @Test func revokedGoogleSignInIsForgotten() async throws {
        let store = try googleStore(expired: true)
        let providers = MusicProviderManager(googleClientID: "g", ytMusicStore: store, googleRequest: { request in
            reply(request.url!, ["error": "invalid_grant"], status: 400)
        })
        await #expect(throws: MusicProviderError.self) { _ = try await providers.fetchYouTubeLikedTracks() }
        #expect(providers.loadToken(from: store, name: "ytmusic.oauth") == nil)
    }

    @Test func aFailedMiddlePageTakesNothing() async throws {
        let store = try googleStore(expired: false)
        let providers = MusicProviderManager(googleClientID: "g", ytMusicStore: store, googleRequest: { request in
            let url = request.url!
            if value("pageToken", in: url) != nil { return reply(url, [:], status: 500) }
            return reply(url, ["items": [["id": "a", "snippet": ["title": "T"]]], "nextPageToken": "2"])
        })
        await #expect(throws: MusicProviderError.self) { _ = try await providers.fetchYouTubeLikedTracks() }
    }

    @Test func appleStylePagingReadsToTheShortPage() async throws {
        let all = try await MusicProviderManager.allPages(size: 100) { @Sendable offset in
            Array((0..<2000).dropFirst(offset).prefix(100))
        }
        #expect(all == Array(0..<2000))
    }

    @Test func serverLibraryLoadsWholeAndAKeptAlbumPlaysOffline() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("music-keep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = MusicVault(store: try FileBlobStore(directory: dir.appendingPathComponent("Vault")),
                               rootKey: try ContentRootKey.generate(), cacheDirectory: dir.appendingPathComponent("Cache"))
        let audio = Data(repeating: 7, count: 4096)
        let client = OpenSubsonicClient(keyStore: ServiceKeyStore()) { url in
            if url.lastPathComponent == "download.view" { return reply(url, audio, type: "audio/mpeg") }
            if url.lastPathComponent == "search3.view" {
                let offset = value("songOffset", in: url).flatMap(Int.init) ?? 0
                return reply(url, songs(offset..<min(offset + 500, 2000)))
            }
            return reply(url, ["subsonic-response": ["status": "ok"]])
        }
        let model = MusicModel(vault: vault, subsonic: client)
        model.isLowDataMode = { false }
        await model.load()
        await model.addOpenSubsonicServer(name: "Home", baseURL: "https://music.example", username: "u", password: "p")
        #expect(model.catalog.tracks.count == 2000)

        let first = try #require(model.catalog.tracks.first { $0.sourceID == "s0" })
        await model.keep(model.albumTracks(of: first))
        #expect(model.keptTrackIDs.count == 2)
        let file = try await vault.preparePlayableFile(for: first)
        #expect(try Data(contentsOf: file) == audio)
        #expect(try await vault.sealedObjectIDs().contains(first.id) == false)

        await model.removeDownloads(model.albumTracks(of: first))
        #expect(model.keptTrackIDs.isEmpty)
        #expect(await vault.hasKeptAudio(for: first.id) == false)
    }

    private func serverClient() -> OpenSubsonicClient {
        OpenSubsonicClient(keyStore: ServiceKeyStore()) { url in
            if url.lastPathComponent == "download.view" { return reply(url, Data(repeating: 7, count: 64), type: "audio/mpeg") }
            if url.lastPathComponent == "search3.view" {
                return reply(url, value("songOffset", in: url).flatMap(Int.init) ?? 0 == 0 ? songs(0..<2) : songs(0..<0))
            }
            return reply(url, ["subsonic-response": ["status": "ok"]])
        }
    }

    private func keptSongs(lowData: Bool) async throws -> (MusicModel, MusicMemoryStore) {
        let store = MusicMemoryStore()
        let model = MusicModel(vault: MusicVault(store: store, rootKey: try ContentRootKey.generate()), subsonic: serverClient())
        model.isLowDataMode = { lowData }
        await model.load()
        await model.addOpenSubsonicServer(name: "Home", baseURL: "https://music.example", username: "u", password: "p")
        await model.keep(model.catalog.tracks)
        return (model, store)
    }

    @Test func lowDataModeAsksBeforeDownloading() async throws {
        let (model, _) = try await keptSongs(lowData: true)
        #expect(model.keptTrackIDs.isEmpty)
        let waiting = try #require(model.lowDataDownload)
        #expect(waiting.count == 2)
        await model.keep(waiting, anyway: true)
        #expect(model.keptTrackIDs.count == 2)
        #expect(model.lowDataDownload == nil)
    }

    @Test func removingAServerDeletesItsKeptSongs() async throws {
        let (model, store) = try await keptSongs(lowData: false)
        #expect(model.keptTrackIDs.count == 2)
        await model.removeOpenSubsonicServer(try #require(model.catalog.servers.first))
        #expect(model.keptTrackIDs.isEmpty)
        #expect(try store.names().allSatisfy { !$0.hasSuffix(".kept-audio") })
    }

    @Test func signingOutDeletesKeptSongsAndNothingElse() async throws {
        let (_, store) = try await keptSongs(lowData: false)
        let others = try store.names().filter { !$0.hasSuffix(".kept-audio") }.sorted()
        #expect(try store.names().count == others.count + 2)
        MusicVault.removeAllKeptAudio(in: store)
        #expect(try store.names().sorted() == others)
    }

    @Test func playNextAndAddToQueueKeepOrderAndALateVideoEndMovesNothing() async throws {
        let vault = MusicVault(store: MusicMemoryStore(), rootKey: try ContentRootKey.generate())
        let model = MusicModel(vault: vault)
        await model.load()
        let videos = ["a", "b", "c"].map { MusicTrack(title: $0, source: .youTubeMusic, sourceID: $0) }
        await model.play(videos[0], in: [videos[0]])
        model.enqueue(videos[2])
        model.playNext(videos[1])
        #expect(model.queue.map(\.title) == ["a", "b", "c"])

        _ = await model.youTubeEnded(trackID: videos[0].id)
        #expect(model.activeYouTubeTrack?.id == videos[1].id)
        // The first video's callback arriving late.
        _ = await model.youTubeEnded(trackID: videos[0].id)
        #expect(model.queueIndex == 1)
        model.activeYouTubeTrack = nil
        _ = await model.youTubeEnded(trackID: videos[1].id)
        #expect(model.activeYouTubeTrack == nil)
        #expect(model.queueIndex == 1)
    }
}
