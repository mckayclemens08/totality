import Foundation
import Testing
import TotalityCore
@testable import TotalityMusic

private final class SpotifyAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var full = false
    var refuses: Bool {
        get { lock.withLock { full } }
        set { lock.withLock { full = newValue } }
    }
}

/// Spotify's limit of five people is said only when Spotify itself refuses (EXT-03).
@MainActor
@Suite struct SpotifyRefusalTests {
    @Test func aRefusalIsSaidInFullKeepsTheLibraryAndARetryWorks() async throws {
        let answer = SpotifyAnswer()
        let keyStore = MusicMemoryKeyStore()
        let provider = MusicProviderManager(spotifyClientID: "fixture", spotifyStore: keyStore) { request in
            let url = request.url!
            if answer.refuses {
                return (Data("User not registered in the Developer Dashboard".utf8),
                        HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            let json = #"{"items":[{"track":{"uri":"spotify:track:oneoneoneone","name":"One"}}],"next":null}"#
            return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        try provider.saveToken(OAuthTokenBundle(accessToken: "fixture-token", expiresAt: Date().addingTimeInterval(600),
                                                scopes: "user-library-read"), to: keyStore, name: "spotify.oauth")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = MusicModel(vault: MusicVault(store: MusicMemoryStore(), rootKey: try .generate(), cacheDirectory: directory),
                               providers: provider)
        await model.load()
        await model.syncSpotify()
        #expect(model.songCount(from: .spotify) == 1)
        #expect(model.notice == nil)

        answer.refuses = true
        await model.syncSpotify()
        let said = try #require(model.notice)
        #expect(said.contains("five people") && said.contains("Apple Music") && said.contains("your own files"))
        #expect(said.contains("isn’t something you can fix"))
        #expect(!said.contains("Premium") && !said.contains("$"))
        #expect(model.songCount(from: .spotify) == 1, "a refusal empties nothing")

        answer.refuses = false
        model.notice = nil
        await model.syncSpotify()
        #expect(model.songCount(from: .spotify) == 1 && model.notice == nil)
    }
}
