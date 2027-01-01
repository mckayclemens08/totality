import CryptoKit
import Foundation
import TotalityCore
#if canImport(MusicKit)
import MusicKit
#endif

public struct SpotifyPlaylist: Identifiable, Decodable, Sendable {
    public let id: String
    public let name: String
    var images: [Artwork]? = nil

    struct Artwork: Decodable, Sendable { let url: URL }

    var artwork: URL? {
        images?.map(\.url).first { url in
            guard url.scheme == "https", url.user == nil, url.password == nil, let host = url.host else { return false }
            return host.hasSuffix(".scdn.co") || host.hasSuffix(".spotifycdn.com")
        }
    }
}

public enum MusicProviderError: Error, LocalizedError {
    case missingClientConfiguration(String)
    case notConnected(String)
    case playbackRequiresPhysicalDevice(String)
    case apiError(String)

    public var errorDescription: String? {
        switch self {
        case .missingClientConfiguration(let msg): msg
        case .notConnected(let provider): "\(provider) isn't connected yet."
        case .playbackRequiresPhysicalDevice(let msg): msg
        case .apiError(let msg): msg
        }
    }
}

public struct OAuthTokenBundle: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var accountLabel: String
    public var scopes: String?

    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date, accountLabel: String = "", scopes: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.accountLabel = accountLabel
        self.scopes = scopes
    }

    public var isExpired: Bool { expiresAt <= Date().addingTimeInterval(60) }
}

/// Manages PKCE OAuth flows, MusicKit library sync, and token storage in the user's Keychain corner
/// for **Apple Music**, **Spotify**, and **YouTube Music**.
public struct MusicProviderManager: Sendable {
    public static let spotifyService = "app.totality.spotify"
    public static let ytMusicService = "app.totality.ytmusic"
    public static let callbackScheme = "totality"
    public static let spotifyRedirectURI = "totality://music-spotify-callback"
    public static let youtubeRedirectURI = "totality://music-youtube-callback"

    public let builtInSpotifyClientID: String?
    public let googleClientID: String?
    private let spotifyStore: (any KeyStore)?
    private let ytMusicStore: (any KeyStore)?
    private let spotifyRequest: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let googleRequest: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public var spotifyClientID: String? {
        if let builtInSpotifyClientID { return builtInSpotifyClientID }
        guard let data = try? spotifyStore?.load("spotify.client_id"),
              let saved = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !saved.isEmpty
        else { return nil }
        return saved
    }

    public func saveSpotifyClientID(_ id: String) throws {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try spotifyStore?.delete("spotify.client_id")
            return
        }
        try spotifyStore?.save(Data(trimmed.utf8), as: "spotify.client_id")
    }

    public var youTubeCallbackScheme: String {
        let suffix = ".apps.googleusercontent.com"
        if let googleClientID, googleClientID.hasSuffix(suffix) {
            return "com.googleusercontent.apps." + googleClientID.dropLast(suffix.count)
        }
        return Self.callbackScheme
    }

    public var resolvedYouTubeRedirectURI: String {
        let suffix = ".apps.googleusercontent.com"
        if let googleClientID, googleClientID.hasSuffix(suffix) {
            return youTubeCallbackScheme + ":/oauth2redirect"
        }
        return Self.youtubeRedirectURI
    }

    public init(
        spotifyClientID: String? = nil,
        googleClientID: String? = nil,
        spotifyStore: (any KeyStore)? = nil,
        ytMusicStore: (any KeyStore)? = nil,
        spotifyRequest: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
            try await URLSession.shared.data(for: $0)
        },
        googleRequest: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
            try await URLSession.shared.data(for: $0)
        }
    ) {
        let trimmedSpotify = spotifyClientID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGoogle = googleClientID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.builtInSpotifyClientID = trimmedSpotify?.isEmpty == true ? nil : trimmedSpotify
        self.googleClientID = trimmedGoogle?.isEmpty == true ? nil : trimmedGoogle
        self.spotifyStore = spotifyStore
        self.ytMusicStore = ytMusicStore
        self.spotifyRequest = spotifyRequest
        self.googleRequest = googleRequest
    }

    // MARK: Connection Inspection

    public func connectionStatuses(appleAuthorized: Bool) -> [StreamingConnectionStatus] {
        let spotifyToken = loadToken(from: spotifyStore, name: "spotify.oauth")
        let ytToken = loadToken(from: ytMusicStore, name: "ytmusic.oauth")
        return [
            StreamingConnectionStatus(
                provider: .appleMusic,
                isConnected: appleAuthorized,
                accountLabel: appleAuthorized ? "Apple Music membership" : "",
                scopesDescription: "MusicKit library & playback",
                note: "Requires a physical iPhone with Apple Music permission."
            ),
            StreamingConnectionStatus(
                provider: .spotify,
                isConnected: spotifyToken != nil,
                accountLabel: spotifyToken?.accountLabel ?? "",
                scopesDescription: "user-library-read · playlist-read-private",
                note: spotifyClientID == nil ? "Requires your free Spotify app Client ID (redirect: \(Self.spotifyRedirectURI))." : nil
            ),
            StreamingConnectionStatus(
                provider: .youTubeMusic,
                isConnected: ytToken != nil,
                accountLabel: ytToken?.accountLabel ?? "",
                scopesDescription: "youtube.readonly · embedded player",
                note: googleClientID == nil ? "Set TotalityGoogleClientID in Info.plist to enable Google sign-in." : nil
            ),
        ]
    }

    // MARK: PKCE Helper

    public struct PKCEChallenge: Sendable {
        public let verifier: String
        public let challenge: String

        public init() {
            var bytes = [UInt8](repeating: 0, count: 32)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            self.verifier = Self.base64URL(Data(bytes))
            let hash = SHA256.hash(data: Data(verifier.utf8))
            self.challenge = Self.base64URL(Data(hash))
        }

        private static func base64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
    }

    // MARK: Spotify

    public func spotifyAuthURL(pkce: PKCEChallenge) throws -> URL {
        guard let spotifyClientID else {
            throw MusicProviderError.missingClientConfiguration("Add TotalitySpotifyClientID to this build's settings to connect Spotify.")
        }
        var comps = URLComponents(string: "https://accounts.spotify.com/authorize")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: spotifyClientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.spotifyRedirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "scope", value: "user-library-read playlist-read-private playlist-read-collaborative playlist-modify-private playlist-modify-public user-modify-playback-state user-read-playback-state user-read-email user-read-private"),
        ]
        return comps.url!
    }

    public func exchangeSpotifyCode(_ code: String, verifier: String) async throws -> OAuthTokenBundle {
        guard let spotifyClientID else {
            throw MusicProviderError.missingClientConfiguration("Missing TotalitySpotifyClientID.")
        }
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "client_id", value: spotifyClientID),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: Self.spotifyRedirectURI),
            URLQueryItem(name: "code_verifier", value: verifier),
        ]
        req.httpBody = body.percentEncodedQuery?.data(using: .utf8)
        let (data, response) = try await spotifyRequest(req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            throw MusicProviderError.apiError("Spotify sign-in couldn't be completed.")
        }
        let refresh = json["refresh_token"] as? String
        let expires = (json["expires_in"] as? Double) ?? 3600
        let bundle = OAuthTokenBundle(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(expires),
            accountLabel: "Connected Spotify",
            scopes: json["scope"] as? String
        )
        try saveToken(bundle, to: spotifyStore, name: "spotify.oauth")
        return bundle
    }

    /// Every saved song, page by page. A failed page throws, so a partial library is never taken for the whole one.
    public func fetchSpotifySavedTracks() async throws -> [MusicTrack] {
        try await spotifyCollection(path: "me/tracks", query: [URLQueryItem(name: "limit", value: "50")]) { entry in
            (entry["item"] as? [String: Any] ?? entry["track"] as? [String: Any]).flatMap(spotifyTrack)
        }
    }

    func searchSpotifyTracks(_ query: String) async throws -> [MusicTrack] {
        let token = try await spotifyPlaybackToken()
        var components = URLComponents(string: "https://api.spotify.com/v1/search")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "type", value: "track"),
            URLQueryItem(name: "limit", value: "10"),
        ]
        // Spotify expects form-style query decoding, so a literal plus must stay escaped.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await spotifyRequest(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tracks = json["tracks"] as? [String: Any],
              let items = tracks["items"] as? [[String: Any]] else {
            throw MusicProviderError.apiError(Self.spotifyCapacityMessage(data) ?? "Spotify search is unavailable right now.")
        }
        return items.compactMap(spotifyTrack)
    }

    public func fetchSpotifyPlaylists() async throws -> [SpotifyPlaylist] {
        try await spotifyCollection(path: "me/playlists") { item in
            guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
            let images = (item["images"] as? [[String: Any]])?.compactMap { image -> SpotifyPlaylist.Artwork? in
                guard let value = image["url"] as? String, let url = URL(string: value) else { return nil }
                return SpotifyPlaylist.Artwork(url: url)
            }
            return SpotifyPlaylist(id: id, name: name, images: images)
        }
    }

    func createSpotifyPlaylist(name: String) async throws -> SpotifyPlaylist {
        struct NewPlaylist: Encodable {
            let name: String
            let isPublic = false
            enum CodingKeys: String, CodingKey { case name, isPublic = "public" }
        }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MusicProviderError.apiError("Enter a playlist name.") }
        let data = try await writeSpotifyPlaylist(path: "me/playlists", body: NewPlaylist(name: name))
        return try JSONDecoder().decode(SpotifyPlaylist.self, from: data)
    }

    func addSpotifyTrack(_ track: MusicTrack, to playlist: SpotifyPlaylist) async throws {
        guard validSpotifyPlaylistID(playlist.id), track.source == .spotify,
              track.sourceID.hasPrefix("spotify:track:") else {
            throw MusicProviderError.apiError("This track or playlist is unavailable.")
        }
        _ = try await writeSpotifyPlaylist(path: "playlists/\(playlist.id)/items", body: ["uris": [track.sourceID]])
    }

    private func writeSpotifyPlaylist<Body: Encodable>(path: String, body: Body) async throws -> Data {
        let token = try await spotifyPlaybackToken()
        let scopes = token.scopes?.split(separator: " ") ?? []
        guard scopes.contains("playlist-modify-private") || scopes.contains("playlist-modify-public") else {
            throw MusicProviderError.apiError("Reconnect Spotify in Music settings to allow playlist changes.")
        }
        var request = URLRequest(url: URL(string: "https://api.spotify.com/v1/")!.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await spotifyRequest(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw MusicProviderError.apiError(Self.spotifyCapacityMessage(data)
                ?? "Spotify couldn’t update this playlist. Check that you can edit it.")
        }
        return data
    }

    /// Spotify lets this app's test registration have five people; the sixth is refused as "not registered".
    nonisolated static func spotifyCapacityMessage(_ data: Data) -> String? {
        let body = String(decoding: data, as: UTF8.self).lowercased()
        guard body.contains("not registered") || body.contains("not be registered") else { return nil }
        return "Spotify refused this account: it lets only five people use Totality, and those places are taken. "
            + "Apple Music and your own files still work. This isn’t something you can fix."
    }

    private func validSpotifyPlaylistID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }

    public func fetchSpotifyPlaylistTracks(_ playlist: SpotifyPlaylist) async throws -> [MusicTrack] {
        guard validSpotifyPlaylistID(playlist.id) else { throw MusicProviderError.apiError("That Spotify playlist is unavailable.") }
        return try await spotifyCollection(path: "playlists/\(playlist.id)/items") { entry in
            (entry["item"] as? [String: Any] ?? entry["track"] as? [String: Any]).flatMap(spotifyTrack)
        }
    }

    private func spotifyTrack(_ track: [String: Any]) -> MusicTrack? {
        guard let uri = track["uri"] as? String, uri.hasPrefix("spotify:track:"),
              let name = track["name"] as? String,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              track["is_local"] as? Bool != true, track["is_playable"] as? Bool != false else { return nil }
        let artists = (track["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
        let album = (track["album"] as? [String: Any])?["name"] as? String ?? ""
        let milliseconds = (track["duration_ms"] as? Double) ?? 0
        return MusicTrack(title: name, artist: artists, album: album, duration: milliseconds / 1000,
                          formatLabel: "Spotify", source: .spotify, sourceID: uri)
    }

    private func spotifyCollection<Item>(
        path: String, query: [URLQueryItem] = [], decode: ([String: Any]) -> Item?
    ) async throws -> [Item] {
        let api = URL(string: "https://api.spotify.com/v1/")!
        var first = api.appending(path: path)
        if !query.isEmpty { first.append(queryItems: query) }
        var next: URL? = first
        var visited: Set<URL> = []
        var results: [Item] = []
        while let url = next, url.scheme == "https", url.host == api.host,
              url.port == nil, url.user == nil, url.password == nil, url.path == first.path,
              visited.insert(url).inserted {
            try Task.checkCancellation()
            let token = try await spotifyPlaybackToken()
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await spotifyRequest(request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 403 {
                if let full = Self.spotifyCapacityMessage(data) { throw MusicProviderError.apiError(full) }
                throw MusicProviderError.apiError("Spotify restricted access to this library or playlist.")
            }
            guard (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let page = json["items"] as? [[String: Any]] else {
                throw MusicProviderError.apiError("Spotify couldn't load playlists. Try again or reconnect Spotify.")
            }
            results.append(contentsOf: page.compactMap(decode))
            next = (json["next"] as? String).flatMap(URL.init(string:))
        }
        return results
    }

    private func spotifyPlaybackToken() async throws -> OAuthTokenBundle {
        guard let token = loadToken(from: spotifyStore, name: "spotify.oauth") else {
            throw MusicProviderError.notConnected("Spotify")
        }
        guard token.expiresAt.timeIntervalSinceNow <= 30 else { return token }
        guard let clientID = spotifyClientID, let refresh = token.refreshToken else {
            throw MusicProviderError.apiError("Reconnect Spotify in Music settings.")
        }
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refresh),
            URLQueryItem(name: "client_id", value: clientID),
        ]
        request.httpBody = body.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await spotifyRequest(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            throw MusicProviderError.apiError("Spotify couldn't refresh access. Try again or reconnect Spotify.")
        }
        let updated = OAuthTokenBundle(
            accessToken: access,
            refreshToken: json["refresh_token"] as? String ?? refresh,
            expiresAt: Date().addingTimeInterval(json["expires_in"] as? Double ?? 3600),
            accountLabel: token.accountLabel,
            scopes: json["scope"] as? String ?? token.scopes
        )
        guard spotifyClientID == clientID,
              loadToken(from: spotifyStore, name: "spotify.oauth")?.accessToken == token.accessToken else {
            throw MusicProviderError.apiError("The Spotify connection changed. Try again.")
        }
        try saveToken(updated, to: spotifyStore, name: "spotify.oauth")
        return updated
    }

    public func disconnectSpotify() {
        try? spotifyStore?.delete("spotify.oauth")
    }

    // MARK: YouTube Music (Google OAuth + YouTube Data API v3)

    public func youTubeAuthURL(pkce: PKCEChallenge) throws -> URL {
        guard let googleClientID else {
            throw MusicProviderError.missingClientConfiguration("Add TotalityGoogleClientID to this build's settings to connect YouTube Music.")
        }
        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: googleClientID),
            URLQueryItem(name: "redirect_uri", value: resolvedYouTubeRedirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid https://www.googleapis.com/auth/youtube.readonly"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
        ]
        return comps.url!
    }

    public func exchangeYouTubeCode(_ code: String, verifier: String) async throws -> OAuthTokenBundle {
        guard let googleClientID else {
            throw MusicProviderError.missingClientConfiguration("Missing TotalityGoogleClientID.")
        }
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "client_id", value: googleClientID),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "redirect_uri", value: resolvedYouTubeRedirectURI),
            URLQueryItem(name: "code_verifier", value: verifier),
        ]
        req.httpBody = body.percentEncodedQuery?.data(using: .utf8)
        let (data, response) = try await googleRequest(req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            throw MusicProviderError.apiError("Google sign-in for YouTube Music couldn't be completed.")
        }
        // Google leaves the refresh token out when this account has already granted one, so keep what's stored.
        let refresh = json["refresh_token"] as? String
            ?? loadToken(from: ytMusicStore, name: "ytmusic.oauth")?.refreshToken
        let expires = (json["expires_in"] as? Double) ?? 3600
        let bundle = OAuthTokenBundle(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(expires),
            accountLabel: "Connected YouTube Music"
        )
        try saveToken(bundle, to: ytMusicStore, name: "ytmusic.oauth")
        return bundle
    }

    /// The kept access token, renewed with the refresh token once it has run out. A revoked sign-in is forgotten.
    func youTubeAccessToken(renewing: Bool = false) async throws -> String {
        guard let token = loadToken(from: ytMusicStore, name: "ytmusic.oauth") else {
            throw MusicProviderError.notConnected("YouTube Music")
        }
        guard renewing || token.expiresAt.timeIntervalSinceNow <= 30 else { return token.accessToken }
        let reconnect = MusicProviderError.apiError("Reconnect YouTube Music in Music settings.")
        guard let googleClientID, let refresh = token.refreshToken else { throw reconnect }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refresh),
            URLQueryItem(name: "client_id", value: googleClientID),
        ]
        request.httpBody = body.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await googleRequest(request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        // Disconnected or reconnected while this was on its way: leave what's there alone.
        guard loadToken(from: ytMusicStore, name: "ytmusic.oauth")?.accessToken == token.accessToken else {
            throw MusicProviderError.apiError("The YouTube Music connection changed. Try again.")
        }
        if json?["error"] as? String == "invalid_grant" {
            disconnectYouTubeMusic()
            throw reconnect
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let access = json?["access_token"] as? String else {
            throw MusicProviderError.apiError("YouTube Music couldn't refresh access. Try again.")
        }
        let updated = OAuthTokenBundle(
            accessToken: access,
            refreshToken: json?["refresh_token"] as? String ?? refresh,
            expiresAt: Date().addingTimeInterval(json?["expires_in"] as? Double ?? 3600),
            accountLabel: token.accountLabel,
            scopes: token.scopes
        )
        try saveToken(updated, to: ytMusicStore, name: "ytmusic.oauth")
        return access
    }

    private func youTubeData(_ url: URL) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        let access = try await youTubeAccessToken()
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        let answer = try await googleRequest(request)
        guard (answer.1 as? HTTPURLResponse)?.statusCode == 401 else { return answer }
        let renewed = try await youTubeAccessToken(renewing: true)
        request.setValue("Bearer \(renewed)", forHTTPHeaderField: "Authorization")
        return try await googleRequest(request)
    }

    /// Every liked video, page by page.
    public func fetchYouTubeLikedTracks() async throws -> [MusicTrack] {
        var items: [[String: Any]] = []
        var pageToken: String?
        var seen: Set<String> = []
        repeat {
            try Task.checkCancellation()
            var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/videos")!
            components.queryItems = [
                URLQueryItem(name: "part", value: "snippet"),
                URLQueryItem(name: "myRating", value: "like"),
                URLQueryItem(name: "maxResults", value: "50"),
            ] + (pageToken.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            let (data, response) = try await youTubeData(components.url!)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let page = json["items"] as? [[String: Any]] else {
                throw MusicProviderError.apiError("Couldn't read YouTube liked tracks.")
            }
            items.append(contentsOf: page)
            pageToken = (json["nextPageToken"] as? String).flatMap { seen.insert($0).inserted ? $0 : nil }
        } while pageToken != nil
        return items.compactMap { item in
            guard let videoID = item["id"] as? String,
                  let snippet = item["snippet"] as? [String: Any],
                  let title = snippet["title"] as? String else { return nil }
            let channel = snippet["channelTitle"] as? String ?? "YouTube"
            return MusicTrack(
                title: title,
                artist: channel,
                album: "YouTube Music",
                duration: 0,
                formatLabel: "YouTube",
                source: .youTubeMusic,
                sourceID: videoID
            )
        }
    }

    func publicYouTubeShareItem(for track: MusicTrack) async -> MusicShareItem? {
        guard track.source == .youTubeMusic, track.sourceID.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil,
              let url = URL(string: "https://www.googleapis.com/youtube/v3/videos?part=snippet,status&id=\(track.sourceID)")
        else { return nil }
        guard let (data, response) = try? await youTubeData(url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return Self.publicYouTubeShareItem(for: track, from: data)
    }

    static func publicYouTubeShareItem(for track: MusicTrack, from data: Data) -> MusicShareItem? {
        guard track.source == .youTubeMusic, track.sourceID.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let videos = json["items"] as? [[String: Any]],
              let video = videos.first(where: { $0["id"] as? String == track.sourceID }),
              let status = video["status"] as? [String: Any], status["privacyStatus"] as? String == "public",
              let snippet = video["snippet"] as? [String: Any], let title = snippet["title"] as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: "https://music.youtube.com/watch?v=\(track.sourceID)") else { return nil }
        return MusicShareItem(id: track.id, title: title, artist: snippet["channelTitle"] as? String ?? "", source: .youTubeMusic, url: url)
    }

    public func disconnectYouTubeMusic() {
        try? ytMusicStore?.delete("ytmusic.oauth")
    }

    // MARK: Apple Music (MusicKit)

    /// iOS keeps one permission for the whole iPhone, so connecting and disconnecting are remembered here,
    /// for this account. Songs already brought in count as connected, from before this was written down.
    func appleMusicConnected(authorized: Bool, hasSongs: Bool) -> Bool {
        guard authorized, (try? spotifyStore?.load("apple.disconnected")) == nil else { return false }
        return hasSongs || (try? spotifyStore?.load("apple.connected")) != nil
    }

    func setAppleMusicDisconnected(_ on: Bool) {
        try? spotifyStore?.save(Data([1]), as: on ? "apple.disconnected" : "apple.connected")
        try? spotifyStore?.delete(on ? "apple.connected" : "apple.disconnected")
    }

    public func isAppleMusicRefused() -> Bool {
        #if canImport(MusicKit)
        return [.denied, .restricted].contains(MusicAuthorization.currentStatus)
        #else
        return false
        #endif
    }

    var isAppleMusicPlaying: Bool {
        #if canImport(MusicKit)
        ApplicationMusicPlayer.shared.state.playbackStatus == .playing
        #else
        false
        #endif
    }

    var appleMusicPosition: TimeInterval? {
        #if canImport(MusicKit)
        let time = ApplicationMusicPlayer.shared.playbackTime
        return time.isFinite && time >= 0 ? time : nil
        #else
        return nil
        #endif
    }

    #if canImport(MusicKit)
    private var currentAppleMusicSong: Song? {
        guard let entry = ApplicationMusicPlayer.shared.queue.currentEntry else { return nil }
        if case .song(let song)? = entry.item { return song }
        return entry.transientItem as? Song
    }
    #endif

    func isCurrentAppleMusicSong(_ track: MusicTrack) -> Bool {
        #if canImport(MusicKit)
        let status = ApplicationMusicPlayer.shared.state.playbackStatus
        return track.source == .appleMusic && (status == .playing || status == .paused)
            && currentAppleMusicSong?.id.rawValue == track.sourceID
        #else
        return false
        #endif
    }

    func publicAppleMusicShareItem(for track: MusicTrack) async -> MusicShareItem? {
        #if canImport(MusicKit)
        guard isCurrentAppleMusicSong(track), let playing = currentAppleMusicSong,
              let catalogID = Self.appleCatalogSongID(playingID: playing.id.rawValue, providerURL: playing.url) else { return nil }
        let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(catalogID))
        guard let response = try? await request.response(), let song = response.items.first,
              isCurrentAppleMusicSong(track), song.id.rawValue == catalogID,
              let url = URL(string: "https://music.apple.com/song/\(catalogID)") else { return nil }
        return MusicShareItem(id: track.id, title: song.title, artist: song.artistName, source: .appleMusic, url: url)
        #else
        return nil
        #endif
    }

    /// A library ID needs the playing song's own Apple link to identify its catalog counterpart.
    static func appleCatalogSongID(playingID: String, providerURL: URL?) -> String? {
        if playingID.wholeMatch(of: /[0-9]+/) != nil { return playingID }
        guard let providerURL, let parts = URLComponents(url: providerURL, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "music.apple.com", parts.user == nil, parts.password == nil else { return nil }
        let path = parts.path.split(separator: "/")
        let kind = path.first?.count == 2 ? path.dropFirst().first : path.first
        let id: String?
        if kind == "song" {
            id = path.last.map(String.init)
        } else if kind == "album" {
            let songs = parts.queryItems?.filter { $0.name == "i" } ?? []
            id = songs.count == 1 ? songs.first?.value : nil
        } else {
            return nil
        }
        guard let id, id.wholeMatch(of: /[0-9]+/) != nil else { return nil }
        return id
    }

    func pauseAppleMusic() {
        #if canImport(MusicKit)
        ApplicationMusicPlayer.shared.pause()
        #endif
    }

    func resumeAppleMusic() async throws {
        #if canImport(MusicKit)
        try await ApplicationMusicPlayer.shared.play()
        #endif
    }

    func seekAppleMusic(to time: TimeInterval) {
        #if canImport(MusicKit)
        ApplicationMusicPlayer.shared.playbackTime = time
        #endif
    }

    public func isAppleMusicAuthorized() -> Bool {
        #if canImport(MusicKit)
        return MusicAuthorization.currentStatus == .authorized
        #else
        return false
        #endif
    }

    public func requestAppleMusicAccessAndFetch() async throws -> [MusicTrack] {
        #if canImport(MusicKit)
        let status = await MusicAuthorization.request()
        guard status == .authorized else {
            throw MusicProviderError.notConnected("Apple Music permission wasn't granted")
        }
        let songs: [Song] = try await Self.allPages(size: 100) { offset in
            var request = MusicLibraryRequest<Song>()
            request.limit = 100
            request.offset = offset
            return Array(try await request.response().items)
        }
        return songs.map { song in
            MusicTrack(
                title: song.title,
                artist: song.artistName,
                album: song.albumTitle ?? "",
                duration: song.duration ?? 0,
                formatLabel: "Apple Music",
                source: .appleMusic,
                sourceID: song.id.rawValue
            )
        }
        #else
        throw MusicProviderError.playbackRequiresPhysicalDevice("MusicKit isn't supported on this platform build.")
        #endif
    }

    /// Reads offset pages until a short one. Any failed page fails the whole read.
    static func allPages<Item>(size: Int, _ page: (Int) async throws -> [Item]) async throws -> [Item] {
        var all: [Item] = []
        while true {
            try Task.checkCancellation()
            let next = try await page(all.count)
            all.append(contentsOf: next)
            if next.count < size { return all }
        }
    }

    #if canImport(MusicKit)
    private func librarySongs(_ ids: [String]) async throws -> [Song] {
        var request = MusicLibraryRequest<Song>()
        request.filter(matching: \.id, memberOf: ids.map { MusicItemID($0) })
        let found = try await request.response().items
        let byID = Dictionary(found.map { ($0.id.rawValue, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }
    #endif

    var appleMusicSongID: String? {
        #if canImport(MusicKit)
        currentAppleMusicSong?.id.rawValue
        #else
        nil
        #endif
    }

    /// Adds a song to the system queue, right after the current one or at the end.
    func queueAppleMusicTrack(id: String, next: Bool) async {
        #if canImport(MusicKit)
        guard let song = try? await librarySongs([id]).first else { return }
        try? await ApplicationMusicPlayer.shared.queue.insert(song, position: next ? .afterCurrentEntry : .tail)
        #endif
    }

    /// Plays `rawID` and hands Apple the songs that follow it, so they play on while the iPhone is locked.
    public func playAppleMusicTrack(id rawID: String, then following: [String] = []) async throws {
        #if canImport(MusicKit)
        guard MusicAuthorization.currentStatus == .authorized else {
            throw MusicProviderError.notConnected("Apple Music permission")
        }
        do {
            // These identifiers come from MusicLibraryRequest and may identify library-only songs.
            let songs = try await librarySongs([rawID] + following)
            guard songs.first?.id.rawValue == rawID else {
                throw MusicProviderError.apiError("This song is no longer in your Apple Music library.")
            }
            ApplicationMusicPlayer.shared.queue = ApplicationMusicPlayer.Queue(for: songs)
            try await ApplicationMusicPlayer.shared.play()
        } catch let error as MusicTokenRequestError {
            switch error {
            case .userNotSignedIn:
                throw MusicProviderError.apiError("Sign in to Apple Music on this device, then try again.")
            case .permissionDenied, .userTokenRevoked, .privacyAcknowledgementRequired:
                throw MusicProviderError.apiError("Review Apple Music access in Settings, then reconnect Apple Music.")
            default:
                throw error
            }
        }
        #else
        throw MusicProviderError.playbackRequiresPhysicalDevice("Apple Music playback requires MusicKit on an iPhone.")
        #endif
    }

    // MARK: Token Storage

    public func saveToken(_ bundle: OAuthTokenBundle, to store: (any KeyStore)?, name: String) throws {
        guard let store else { return }
        let data = try JSONEncoder().encode(bundle)
        try store.save(data, as: name)
    }

    public func loadToken(from store: (any KeyStore)?, name: String) -> OAuthTokenBundle? {
        guard let data = try? store?.load(name) else { return nil }
        return try? JSONDecoder().decode(OAuthTokenBundle.self, from: data)
    }
}

// MARK: - Spotify Connect: playing through the person's own Spotify app

/// One of the person's Spotify apps that Spotify can play on, from `/me/player/devices`.
struct SpotifyDevice: Equatable, Sendable {
    let id: String
    let name: String
    let type: String
    let isActive: Bool
    let isRestricted: Bool
}

/// What Spotify says is playing, from `/me/player`.
struct SpotifyPlaybackState: Equatable, Sendable {
    let track: SpotifyCurrentTrack?
    let isPlaying: Bool
    let position: TimeInterval
    let duration: TimeInterval
    let deviceID: String?
    var contextURI: String? = nil
    let canPrevious: Bool
    let canNext: Bool
    let canSeek: Bool
}

enum SpotifyCommand: Sendable {
    case resume, pause, next, previous, seek(TimeInterval)
}

extension MusicProviderManager {
    /// The scopes playing through Spotify's own app needs. Older connections lack the first two and are
    /// asked to reconnect once.
    static let connectScopes = ["user-read-playback-state", "user-modify-playback-state"]

    func spotifyConnectAccessToken() async throws -> String {
        let token = try await spotifyPlaybackToken()
        let granted = Set(token.scopes?.split(separator: " ").map(String.init) ?? [])
        guard Self.connectScopes.allSatisfy(granted.contains) else {
            throw MusicProviderError.apiError("Reconnect Spotify in Music settings so Totality can play through your Spotify app.")
        }
        return token.accessToken
    }

    private func spotifyCall(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> (Data, Int) {
        let token = try await spotifyConnectAccessToken()
        var components = URLComponents(string: "https://api.spotify.com/v1/me/player\(path)")!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else if method == "PUT" || method == "POST" {
            request.setValue("0", forHTTPHeaderField: "Content-Length")
        }
        let (data, response) = try await spotifyRequest(request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200..<300: return (data, code)
        case 401: throw MusicProviderError.apiError("Reconnect Spotify in Music settings.")
        case 403: throw MusicProviderError.apiError(Self.spotifyCapacityMessage(data) ?? Self.spotifyConnectForbidden(data))
        case 404: throw MusicProviderError.apiError("Your Spotify app isn't available. Open Spotify, then try again.")
        case 429: throw MusicProviderError.apiError("Spotify is receiving too many requests. Try again shortly.")
        default: throw MusicProviderError.apiError("Spotify couldn't do that right now.")
        }
    }

    static func spotifyConnectForbidden(_ data: Data) -> String {
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let problem = body?["error"] as? [String: Any]
        let reason = (problem?["reason"] as? String)?.uppercased()
        let message = (problem?["message"] as? String)?.lowercased() ?? ""
        if reason == "PREMIUM_REQUIRED" || message.contains("premium") {
            return "Choosing a song needs Spotify Premium. Open it in Spotify instead."
        }
        if reason == "INSUFFICIENT_SCOPE" || message.contains("scope") {
            return "Reconnect Spotify in Music settings so Totality can play through your Spotify app."
        }
        return "Spotify didn't allow that. Try again in a moment."
    }

    /// The person's Spotify apps, best first: the one playing now, then this iPhone's, then the rest.
    func spotifyDevices() async throws -> [SpotifyDevice] {
        let (data, _) = try await spotifyCall("GET", "/devices")
        let list = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["devices"] as? [[String: Any]] ?? []
        let devices = list.compactMap { entry -> SpotifyDevice? in
            guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
            return SpotifyDevice(
                id: id, name: entry["name"] as? String ?? "", type: entry["type"] as? String ?? "",
                isActive: entry["is_active"] as? Bool ?? false, isRestricted: entry["is_restricted"] as? Bool ?? false
            )
        }
        return Self.ranked(devices)
    }

    /// The phone's own app comes before a speaker or computer, so music plays where the person is.
    static func ranked(_ devices: [SpotifyDevice]) -> [SpotifyDevice] {
        devices.filter { !$0.isRestricted }.sorted { a, b in
            let score: (SpotifyDevice) -> Int = { ($0.type == "Smartphone" ? 2 : 0) + ($0.isActive ? 1 : 0) }
            return score(a) > score(b)
        }
    }

    func spotifyPlay(_ source: SpotifyPlaybackRequest.Source, on deviceID: String) async throws {
        let body: [String: Any]
        switch source {
        case .tracks(let uris):
            guard !uris.isEmpty, uris.allSatisfy({ $0.wholeMatch(of: /spotify:track:[A-Za-z0-9]+/) != nil }) else {
                throw MusicProviderError.apiError("This Spotify track is unavailable.")
            }
            body = ["uris": Array(uris.prefix(100))]
        case .playlist(let playlist):
            guard playlist.id.wholeMatch(of: /[A-Za-z0-9]+/) != nil else {
                throw MusicProviderError.apiError("This Spotify playlist is unavailable.")
            }
            body = ["context_uri": "spotify:playlist:\(playlist.id)"]
        }
        _ = try await spotifyCall("PUT", "/play", query: [URLQueryItem(name: "device_id", value: deviceID)], body: body)
    }

    func spotifyCommand(_ command: SpotifyCommand, on deviceID: String?) async throws {
        var query = deviceID.map { [URLQueryItem(name: "device_id", value: $0)] } ?? []
        switch command {
        case .resume: _ = try await spotifyCall("PUT", "/play", query: query)
        case .pause: _ = try await spotifyCall("PUT", "/pause", query: query)
        case .next: _ = try await spotifyCall("POST", "/next", query: query)
        case .previous: _ = try await spotifyCall("POST", "/previous", query: query)
        case .seek(let seconds):
            query.append(URLQueryItem(name: "position_ms", value: String(Int(max(0, seconds) * 1000))))
            _ = try await spotifyCall("PUT", "/seek", query: query)
        }
    }

    /// What's playing, or nil when nothing is.
    func spotifyState() async throws -> SpotifyPlaybackState? {
        let (data, code) = try await spotifyCall("GET", "", query: [URLQueryItem(name: "additional_types", value: "track")])
        guard code != 204, !data.isEmpty else { return nil }
        return Self.playbackState(from: data)
    }

    static func playbackState(from data: Data) -> SpotifyPlaybackState? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let item = json["item"] as? [String: Any]
        let track = item.flatMap { info -> SpotifyCurrentTrack? in
            guard let uri = info["uri"] as? String else { return nil }
            let album = info["album"] as? [String: Any]
            let images = album?["images"] as? [[String: Any]] ?? []
            let artwork = (images.first?["url"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            return SpotifyCurrentTrack(
                uri: uri,
                title: info["name"] as? String ?? "",
                artists: (info["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", "),
                album: album?["name"] as? String ?? "",
                artwork: artwork
            )
        }
        let disallows = (json["actions"] as? [String: Any])?["disallows"] as? [String: Any] ?? [:]
        return SpotifyPlaybackState(
            track: track,
            isPlaying: json["is_playing"] as? Bool ?? false,
            position: (json["progress_ms"] as? Double ?? 0) / 1000,
            duration: (item?["duration_ms"] as? Double ?? 0) / 1000,
            deviceID: (json["device"] as? [String: Any])?["id"] as? String,
            contextURI: (json["context"] as? [String: Any])?["uri"] as? String,
            canPrevious: disallows["skipping_prev"] as? Bool != true,
            canNext: disallows["skipping_next"] as? Bool != true,
            canSeek: disallows["seeking"] as? Bool != true
        )
    }
}
