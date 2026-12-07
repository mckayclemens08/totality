import CryptoKit
import Foundation
import Observation
import TotalityCore

/// Your own Bluesky account, connected only to like, reply, repost and follow on Bluesky posts (issue 303).
/// It signs in with atproto OAuth on Bluesky's own page (PKCE, pushed request, DPoP-bound tokens), so
/// Totality never sees the password. The tokens and the DPoP key are kept only in this iPhone's Keychain
/// (this-device-only), never on Totality's server. Nothing from Totality is ever posted to Bluesky: the
/// only records this writes are a like, a repost, a follow, or a reply you typed to a Bluesky post.
public struct BlueskySession: Codable, Sendable, Equatable {
    public let did: String
    public var handle: String
    let pds: URL
    let issuer: String
    let tokenEndpoint: URL
    var accessToken: String
    var refreshToken: String?
    var expires: Date
    /// The DPoP key, P-256, raw. It never leaves this iPhone.
    let dpopKey: Data
    var authNonce: String?
    var pdsNonce: String?
}

public enum BlueskyAccountError: Error, Equatable {
    case notConnected
    case failed(String)

    public var message: String {
        switch self {
        case .notConnected: "Connect Bluesky first."
        case .failed(let reason): reason
        }
    }
}

/// What the account needs from its home, so tests can stand in for the network and the Keychain.
public protocol BlueskySessionStore: Sendable {
    func load() -> BlueskySession?
    func save(_ session: BlueskySession?) throws
}

public struct KeychainBlueskySessionStore: BlueskySessionStore {
    let store: KeychainKeyStore
    let name: String

    /// One sign-in per Totality account on this iPhone, so a second person signing in never acts as the first.
    public init(totalityAccount: String) {
        store = KeychainKeyStore(service: "app.totality.bluesky")
        name = "session." + totalityAccount
    }

    public func load() -> BlueskySession? {
        guard let data = try? store.load(name) else { return nil }
        return try? JSONDecoder().decode(BlueskySession.self, from: data)
    }

    public func save(_ session: BlueskySession?) throws {
        if let session {
            try store.save(JSONEncoder().encode(session), as: name)
        } else {
            try store.delete(name)
        }
    }
}

@MainActor
@Observable
public final class BlueskyAccount {
    public typealias SignIn = @MainActor (_ page: URL, _ callbackScheme: String) async throws -> URL

    static let clientID = "https://app.usetotality.com/oauth/bluesky-client-metadata.json"
    static let callbackScheme = "com.usetotality.app"
    static let redirectURI = "com.usetotality.app:/oauth/bluesky"
    static let scope = "atproto transition:generic"
    /// Bluesky's own sign-in server, which hosts the accounts on bsky.social.
    static let entryway = URL(string: "https://bsky.social")!
    static let appView = "did:web:api.bsky.app#bsky_appview"

    private let sessionStore: any BlueskySessionStore
    private let load: BlueskyHTTP.Load
    private let now: () -> Date
    private var generation = 0
    private var requests: [UUID: Task<(Data, URLResponse), Error>] = [:]
    private var refreshTask: Task<Void, Error>?
    private var verifiedPDS = false
    private var disconnecting = false
    private var pendingDisconnect: BlueskySession?
    public private(set) var session: BlueskySession?

    public convenience init(store: any BlueskySessionStore, http: URLSession? = nil) {
        self.init(store: store, load: { try await BlueskyHTTP.load($0, using: http ?? BlueskyHTTP.session) })
    }

    init(store: any BlueskySessionStore, now: @escaping () -> Date = Date.init, load: @escaping BlueskyHTTP.Load) {
        sessionStore = store
        self.now = now
        self.load = load
        session = store.load()
    }

    public var handle: String? { session?.handle }
    var needsDisconnect: Bool { disconnecting || pendingDisconnect != nil }

    /// Stops integration work when the feature closes. A user-initiated revocation may still finish.
    func suspend() {
        if !disconnecting { invalidateRequests() }
    }

    /// Ends work tied to this generation without changing the sign-in stored on disk.
    private func invalidateRequests() {
        generation += 1
        for request in requests.values { request.cancel() }
        requests.removeAll()
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func check(_ expected: Int) throws {
        try Task.checkCancellation()
        guard generation == expected else { throw CancellationError() }
    }

    // MARK: Signing in

    public func connect(signIn: SignIn) async throws {
        guard session == nil, !needsDisconnect else {
            throw BlueskyAccountError.failed("Finish disconnecting Bluesky before connecting again.")
        }
        invalidateRequests()
        let turn = generation
        let server = try await authorizationServer(turn: turn)
        let key = P256.Signing.PrivateKey()
        let verifier = Self.randomToken()
        let state = Self.randomToken()
        var nonce: String?
        let par: [String: Any] = try await form(server.par, [
            "client_id": Self.clientID, "response_type": "code", "redirect_uri": Self.redirectURI, "scope": Self.scope,
            "state": state, "code_challenge": Self.challenge(verifier), "code_challenge_method": "S256",
        ], key: key, nonce: &nonce, turn: turn)
        guard let requestURI = par["request_uri"] as? String, !requestURI.isEmpty,
              var page = URLComponents(url: server.authorize, resolvingAgainstBaseURL: false) else {
            throw BlueskyAccountError.failed("Bluesky's sign-in didn't start. Try again.")
        }
        page.queryItems = [URLQueryItem(name: "client_id", value: Self.clientID), URLQueryItem(name: "request_uri", value: requestURI)]
        guard let pageURL = page.url else { throw BlueskyAccountError.failed("Bluesky's sign-in didn't start.") }

        let callback = try await signIn(pageURL, Self.callbackScheme)
        try check(turn)
        let code = try Self.callbackCode(callback, state: state, issuer: server.issuer)
        let token: [String: Any] = try await form(server.token, [
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirectURI,
            "code_verifier": verifier, "client_id": Self.clientID,
        ], key: key, nonce: &nonce, turn: turn)
        guard let access = Self.accessToken(token), let did = token["sub"] as? String else {
            throw BlueskyAccountError.failed("Bluesky returned invalid credentials.")
        }
        let identity = try await resolve(did, turn: turn)
        try await verifyResource(identity.pds, issuer: server.issuer, turn: turn)
        let new = BlueskySession(
            did: did, handle: identity.handle ?? did, pds: identity.pds, issuer: server.issuer, tokenEndpoint: server.token,
            accessToken: access, refreshToken: token["refresh_token"] as? String,
            expires: now().addingTimeInterval((token["expires_in"] as? Double) ?? 300), dpopKey: key.rawRepresentation,
            authNonce: nonce, pdsNonce: nil
        )
        try persist(new, turn: turn)
        verifiedPDS = true
    }

    static func callbackCode(_ callback: URL, state: String, issuer: String) throws -> String {
        let failure = BlueskyAccountError.failed("That sign-in didn't match. Try again.")
        guard var target = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let items = target.queryItems else { throw failure }
        target.percentEncodedQuery = nil
        guard target.string == redirectURI else { throw failure }
        let required = Dictionary(grouping: items, by: \.name)
        func value(_ name: String) -> String? {
            guard let items = required[name], items.count == 1, let value = items[0].value, !value.isEmpty else { return nil }
            return value
        }
        guard required["error"] == nil, value("state") == state, value("iss") == issuer,
              let code = value("code") else { throw failure }
        return code
    }

    /// Invalidate before touching the Keychain or waiting on the network.
    public func disconnect() async throws {
        guard !disconnecting else { return }
        let old = session ?? pendingDisconnect
        invalidateRequests()
        let turn = generation
        session = nil
        verifiedPDS = false
        disconnecting = true
        defer { disconnecting = false }

        let deleted: Bool
        do {
            try sessionStore.save(nil)
            deleted = true
        } catch {
            deleted = false
        }

        let revoked: Bool
        do {
            if let old {
                let server = try await authorizationServer(turn: turn)
                guard old.issuer == server.issuer else { throw BlueskyAccountError.failed("Bluesky's sign-in server didn't match.") }
                let key = try P256.Signing.PrivateKey(rawRepresentation: old.dpopKey)
                var nonce = old.authNonce
                // Revoke both handles to the grant in case a refresh rotated the refresh token during logout.
                let tokens = [old.refreshToken, old.accessToken].compactMap { $0 }
                for token in tokens {
                    _ = try await form(server.revoke, ["token": token, "client_id": Self.clientID],
                                       key: key, nonce: &nonce, turn: turn)
                }
            }
            revoked = true
        } catch {
            revoked = false
        }

        pendingDisconnect = deleted && revoked ? nil : old
        if !deleted {
            throw BlueskyAccountError.failed("This iPhone couldn't remove your Bluesky sign-in from Keychain. Try disconnecting again.")
        }
        if !revoked {
            throw BlueskyAccountError.failed("Bluesky couldn't confirm revocation. Try disconnecting again.")
        }
    }

    private func persist(_ new: BlueskySession, turn: Int) throws {
        try check(turn)
        do { try sessionStore.save(new) } catch {
            throw BlueskyAccountError.failed("This iPhone couldn't save your Bluesky sign-in to Keychain.")
        }
        session = new
    }

    private func expire(_ old: BlueskySession) throws {
        invalidateRequests()
        session = nil
        verifiedPDS = false
        do { try sessionStore.save(nil) } catch {
            pendingDisconnect = old
            throw BlueskyAccountError.failed("This iPhone couldn't remove your Bluesky sign-in from Keychain. Disconnect in Social settings.")
        }
    }

    private static func accessToken(_ token: [String: Any]) -> String? {
        guard let access = token["access_token"] as? String, !access.isEmpty,
              (token["token_type"] as? String)?.lowercased() == "dpop",
              let scope = token["scope"] as? String, scope.split(separator: " ").contains("atproto") else { return nil }
        return access
    }

    // MARK: Acting

    /// Likes a post on Bluesky and returns the like's record, needed to undo it.
    public func like(_ ref: BlueskyRef) async throws -> String {
        try await create("app.bsky.feed.like", ["subject": ["uri": ref.uri, "cid": ref.cid]])
    }

    public func repost(_ ref: BlueskyRef) async throws -> String {
        try await create("app.bsky.feed.repost", ["subject": ["uri": ref.uri, "cid": ref.cid]])
    }

    public func follow(did: String) async throws -> String {
        try await create("app.bsky.graph.follow", ["subject": did])
    }

    /// A reply you typed, with the thread root and the selected parent as separate references.
    public func reply(_ text: String, root: BlueskyPostLink, parent: BlueskyPostLink) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 300 else { throw BlueskyAccountError.failed("A reply on Bluesky can be up to 300 characters.") }
        var record: [String: Any] = [
            "text": trimmed, "reply": ["root": root.recordFields, "parent": parent.recordFields],
        ]
        if let language = Locale.current.language.languageCode?.identifier { record["langs"] = [language] }
        _ = try await create("app.bsky.feed.post", record)
    }

    /// Removes your own like, repost or follow, by the record's at-uri.
    public func undo(_ recordURI: String) async throws {
        guard let session else { throw BlueskyAccountError.notConnected }
        let parts = recordURI.replacingOccurrences(of: "at://", with: "").split(separator: "/").map(String.init)
        guard parts.count == 3, parts[0] == session.did,
              ["app.bsky.feed.like", "app.bsky.feed.repost", "app.bsky.graph.follow"].contains(parts[1]) else {
            throw BlueskyAccountError.failed("That isn't yours to undo.")
        }
        _ = try await pds("com.atproto.repo.deleteRecord", body: ["repo": session.did, "collection": parts[1], "rkey": parts[2]])
    }

    /// Your likes and reposts on these posts, so the buttons show what you already did on Bluesky.
    public func viewer(_ uris: [String]) async throws -> [String: (like: String?, repost: String?)] {
        guard !uris.isEmpty else { return [:] }
        let turn = generation
        var result: [String: (like: String?, repost: String?)] = [:]
        for chunk in stride(from: 0, to: uris.count, by: 25).map({ Array(uris[$0..<min($0 + 25, uris.count)]) }) {
            try check(turn)
            let data = try await pds("app.bsky.feed.getPosts", query: chunk.map { URLQueryItem(name: "uris", value: $0) }, appView: true)
            let posts = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["posts"] as? [[String: Any]] ?? []
            for post in posts {
                guard let uri = post["uri"] as? String else { continue }
                let viewer = post["viewer"] as? [String: Any]
                result[uri] = (viewer?["like"] as? String, viewer?["repost"] as? String)
            }
        }
        return result
    }

    /// Whether you follow someone on Bluesky: your follow's record, or nil.
    public func following(_ did: String) async throws -> String? {
        let data = try await pds("app.bsky.actor.getProfile", query: [URLQueryItem(name: "actor", value: did)], appView: true)
        let profile = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (profile?["viewer"] as? [String: Any])?["following"] as? String
    }

    /// Original posts from the people you follow on Bluesky, for Following (owner, 2026-12-06). The same
    /// rules as For you apply, except the like count: these are people you chose.
    public func timeline() async throws -> [SocialPost] {
        let data = try await pds("app.bsky.feed.getTimeline", query: [URLQueryItem(name: "limit", value: "50")], appView: true)
        guard let page = try? JSONDecoder().decode(BlueskyAPI.FeedPage.self, from: data) else {
            throw BlueskyAccountError.failed("Bluesky sent something Totality couldn't read.")
        }
        return page.feed.filter {
            $0.reason == nil && $0.post.record.reply == nil
                && ($0.post.embed == nil || $0.post.embed?.type == "app.bsky.embed.images#view")
        }
        .compactMap { $0.post.socialPost }
    }

    // MARK: Requests to your Bluesky server

    private func create(_ collection: String, _ fields: [String: Any]) async throws -> String {
        guard let session else { throw BlueskyAccountError.notConnected }
        var record = fields
        record["$type"] = collection
        record["createdAt"] = ISO8601DateFormatter().string(from: Date())
        let data = try await pds("com.atproto.repo.createRecord", body: ["repo": session.did, "collection": collection, "record": record])
        guard let uri = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["uri"] as? String else {
            throw BlueskyAccountError.failed("Bluesky didn't confirm it.")
        }
        return uri
    }

    private func pds(_ method: String, query: [URLQueryItem] = [], body: [String: Any]? = nil, appView: Bool = false) async throws -> Data {
        let turn = generation
        guard let saved = session else { throw BlueskyAccountError.notConnected }
        if !verifiedPDS {
            // Sessions stored by older clients must also pass the current discovery checks.
            let identity = try await resolve(saved.did, turn: turn)
            guard identity.pds == saved.pds, saved.issuer == Self.entryway.absoluteString else {
                throw BlueskyAccountError.failed("Bluesky's account server changed. Reconnect in Social settings.")
            }
            try await verifyResource(saved.pds, issuer: saved.issuer, turn: turn)
            try check(turn)
            verifiedPDS = true
        }
        try await refreshIfNeeded(turn: turn)
        try check(turn)
        guard let session else { throw BlueskyAccountError.notConnected }
        let key = try P256.Signing.PrivateKey(rawRepresentation: session.dpopKey)
        var components = URLComponents(url: session.pds.appendingPathComponent("xrpc/" + method), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw BlueskyAccountError.failed("Bluesky's address was wrong.") }

        var nonce = session.pdsNonce
        for attempt in 0..<2 {
            try check(turn)
            guard let current = self.session else { throw BlueskyAccountError.notConnected }
            let previousNonce = current.pdsNonce
            let verb = body == nil ? "GET" : "POST"
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.httpMethod = verb
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            if appView {
                request.setValue(Self.appView, forHTTPHeaderField: "atproto-proxy")
                BlueskyRules.requestLabelers(&request)
            }
            request.setValue("DPoP \(current.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue(try Self.proof(key: key, method: verb, url: url, nonce: nonce,
                                            accessToken: current.accessToken), forHTTPHeaderField: "DPoP")
            let (data, response) = try await send(request, turn: turn)
            let fresh = try Self.responseNonce(response)
            if self.session?.pdsNonce == previousNonce { self.session?.pdsNonce = fresh }
            if response.statusCode == 401, attempt == 0, fresh != nonce,
               response.value(forHTTPHeaderField: "WWW-Authenticate")?.contains("use_dpop_nonce") == true {
                nonce = fresh
                continue
            }
            guard (200..<300).contains(response.statusCode) else {
                throw BlueskyAccountError.failed("Bluesky didn't confirm the request.")
            }
            if appView { try BlueskyRules.verifyLabelers(response) }
            return data
        }
        throw BlueskyAccountError.failed("Bluesky didn't confirm the request.")
    }

    private func refreshIfNeeded(turn: Int) async throws {
        try check(turn)
        if let refreshTask { return try await refreshTask.value }
        guard let session else { throw BlueskyAccountError.notConnected }
        guard session.expires.timeIntervalSince(now()) < 60 else { return }
        let task = Task { try await self.refresh(session, turn: turn) }
        refreshTask = task
        defer { if generation == turn { refreshTask = nil } }
        try await task.value
    }

    private func refresh(_ old: BlueskySession, turn: Int) async throws {
        try check(turn)
        let signedOut = BlueskyAccountError.failed("Bluesky signed this iPhone out. Connect again in Social settings.")
        guard let refresh = old.refreshToken, !refresh.isEmpty else {
            try expire(old)
            throw signedOut
        }
        guard old.issuer == Self.entryway.absoluteString, Self.isIssuerEndpoint(old.tokenEndpoint) else {
            try expire(old)
            throw signedOut
        }
        let key = try P256.Signing.PrivateKey(rawRepresentation: old.dpopKey)
        var nonce = old.authNonce
        let token: [String: Any]
        do {
            token = try await form(old.tokenEndpoint, ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": Self.clientID],
                                   key: key, nonce: &nonce, turn: turn)
        } catch FormError.invalidGrant {
            try check(turn)
            try expire(old)
            throw signedOut
        }
        try check(turn)
        guard let access = Self.accessToken(token), token["sub"] as? String == old.did else {
            try expire(old)
            throw signedOut
        }
        guard var updated = session else { throw BlueskyAccountError.notConnected }
        updated.accessToken = access
        updated.refreshToken = token["refresh_token"] as? String ?? refresh
        updated.expires = now().addingTimeInterval((token["expires_in"] as? Double) ?? 300)
        updated.authNonce = nonce
        do { try persist(updated, turn: turn) } catch {
            // Rotation already happened. Keep the new credentials only for revocation.
            invalidateRequests()
            session = nil
            pendingDisconnect = updated
            throw error
        }
    }

    // MARK: Discovery

    struct AuthorizationServer {
        let issuer: String
        let par: URL
        let authorize: URL
        let token: URL
        let revoke: URL
    }

    static func isIssuerEndpoint(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme == "https" && parts.percentEncodedHost == entryway.host && parts.port == nil
            && parts.user == nil && parts.password == nil && parts.query == nil && parts.fragment == nil
            && parts.percentEncodedPath.hasPrefix("/") && !parts.percentEncodedPath.hasPrefix("//")
    }

    private func authorizationServer(turn: Int) async throws -> AuthorizationServer {
        let json = try await get(Self.entryway.appendingPathComponent(".well-known/oauth-authorization-server"), turn: turn)
        func endpoint(_ name: String) -> URL? {
            guard let text = json[name] as? String, let url = URL(string: text), Self.isIssuerEndpoint(url) else { return nil }
            return url
        }
        guard json["issuer"] as? String == Self.entryway.absoluteString,
              let par = endpoint("pushed_authorization_request_endpoint"), let authorize = endpoint("authorization_endpoint"),
              let token = endpoint("token_endpoint"), let revoke = endpoint("revocation_endpoint") else {
            throw BlueskyAccountError.failed("Bluesky's sign-in isn't available right now.")
        }
        return AuthorizationServer(issuer: Self.entryway.absoluteString, par: par, authorize: authorize, token: token, revoke: revoke)
    }

    private func verifyResource(_ pds: URL, issuer: String, turn: Int) async throws {
        let json = try await get(pds.appendingPathComponent(".well-known/oauth-protected-resource"), turn: turn)
        guard json["resource"] as? String == pds.absoluteString, json["authorization_servers"] as? [String] == [issuer] else {
            throw BlueskyAccountError.failed("That Bluesky account's sign-in server didn't match.")
        }
    }

    struct Identity {
        let pds: URL
        let handle: String?
    }

    /// Where a Bluesky account lives, from its DID document.
    private func resolve(_ did: String, turn: Int) async throws -> Identity {
        let url: URL?
        if did.range(of: "^did:plc:[a-z2-7]{24}$", options: .regularExpression) != nil {
            url = URL(string: "https://plc.directory/" + did)
        } else if did.range(of: "^did:web:[a-zA-Z0-9-]+(\\.[a-zA-Z0-9-]+)+$", options: .regularExpression) != nil {
            url = URL(string: "https://\(did.dropFirst("did:web:".count))/.well-known/did.json")
        } else {
            url = nil
        }
        guard let url else { throw BlueskyAccountError.failed("That Bluesky account isn't supported.") }
        let json = try await get(url, turn: turn)
        let services = json["service"] as? [[String: Any]] ?? []
        let service = services.first {
            let id = $0["id"] as? String
            return (id == "#atproto_pds" || id == did + "#atproto_pds") && $0["type"] as? String == "AtprotoPersonalDataServer"
        }
        guard json["id"] as? String == did, let endpoint = service?["serviceEndpoint"] as? String,
              var origin = URLComponents(string: endpoint), origin.scheme == "https",
              let host = origin.host, !host.isEmpty, origin.percentEncodedHost == host,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil,
              origin.path.isEmpty || origin.percentEncodedPath == "/" else {
            throw BlueskyAccountError.failed("That Bluesky account's server couldn't be found.")
        }
        origin.path = ""
        if origin.port == 443 { origin.port = nil }
        guard let pds = origin.url else { throw BlueskyAccountError.failed("That Bluesky account's server couldn't be found.") }
        let handle = (json["alsoKnownAs"] as? [String])?.first { $0.hasPrefix("at://") }.map { String($0.dropFirst(5)) }
        return Identity(pds: pds, handle: handle)
    }

    // MARK: HTTP

    private func get(_ url: URL, turn: Int) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await send(request, turn: turn)
        guard response.statusCode == 200, ["application/json", "application/did+json", "application/did+ld+json"].contains(response.mimeType ?? ""),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BlueskyAccountError.failed("Bluesky didn't answer. Try again in a moment.")
        }
        return json
    }

    private enum FormError: Error { case invalidGrant }

    private static func responseNonce(_ response: HTTPURLResponse) throws -> String {
        guard let nonce = response.value(forHTTPHeaderField: "DPoP-Nonce"), !nonce.isEmpty,
              nonce.utf8.allSatisfy({ (33...126).contains($0) && $0 != 44 }) else {
            throw BlueskyAccountError.failed("Bluesky returned an invalid security nonce.")
        }
        return nonce
    }

    /// A form post to the verified sign-in server, retried once for a fresh nonce.
    private func form(_ url: URL, _ fields: [String: String], key: P256.Signing.PrivateKey,
                      nonce: inout String?, turn: Int) async throws -> [String: Any] {
        guard Self.isIssuerEndpoint(url) else { throw BlueskyAccountError.failed("Bluesky's sign-in server didn't match.") }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 20
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(body.utf8)
            request.setValue(try Self.proof(key: key, method: "POST", url: url, nonce: nonce, accessToken: nil), forHTTPHeaderField: "DPoP")
            let (data, response) = try await send(request, turn: turn)
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if response.statusCode == 400, json["error"] as? String == "invalid_grant" { throw FormError.invalidGrant }
            let fresh = try Self.responseNonce(response)
            let changed = fresh != nonce
            nonce = fresh
            if response.statusCode == 400, json["error"] as? String == "use_dpop_nonce", attempt == 0, changed { continue }
            guard (200..<300).contains(response.statusCode) else { throw BlueskyAccountError.failed("Bluesky rejected the sign-in request.") }
            return json
        }
        throw BlueskyAccountError.failed("Bluesky rejected the sign-in request.")
    }

    private func send(_ request: URLRequest, turn: Int) async throws -> (Data, HTTPURLResponse) {
        try check(turn)
        let id = UUID()
        let task = Task { [load] in try await load(request) }
        requests[id] = task
        defer { requests[id] = nil }
        do {
            let (data, response) = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try check(turn)
            guard let response = response as? HTTPURLResponse, response.url == request.url,
                  !(300..<400).contains(response.statusCode) else {
                throw BlueskyAccountError.failed("Bluesky returned an unexpected address.")
            }
            return (data, response)
        } catch {
            try check(turn)
            if let failure = error as? BlueskyAccountError { throw failure }
            throw BlueskyAccountError.failed("Bluesky didn't answer. Check your connection and try again.")
        }
    }

    // MARK: DPoP and PKCE

    /// A DPoP proof (RFC 9449): a fresh ES256 JWT naming this request, signed with this iPhone's key.
    static func proof(key: P256.Signing.PrivateKey, method: String, url: URL, nonce: String?, accessToken: String?) throws -> String {
        let point = key.publicKey.x963Representation
        let jwk: [String: String] = [
            "kty": "EC", "crv": "P-256",
            "x": base64url(point.subdata(in: 1..<33)), "y": base64url(point.subdata(in: 33..<65)),
        ]
        var target = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        target.query = nil
        target.fragment = nil
        var claims: [String: Any] = [
            "jti": randomToken(), "htm": method, "htu": target.url?.absoluteString ?? url.absoluteString,
            "iat": Int(Date().timeIntervalSince1970),
        ]
        if let nonce { claims["nonce"] = nonce }
        if let accessToken { claims["ath"] = base64url(Data(SHA256.hash(data: Data(accessToken.utf8)))) }
        let header: [String: Any] = ["typ": "dpop+jwt", "alg": "ES256", "jwk": jwk]
        let signingInput = base64url(try JSONSerialization.data(withJSONObject: header, options: .sortedKeys)) + "."
            + base64url(try JSONSerialization.data(withJSONObject: claims, options: .sortedKeys))
        let signature = try key.signature(for: Data(signingInput.utf8)).rawRepresentation
        return signingInput + "." + base64url(signature)
    }

    static func challenge(_ verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func randomToken() -> String {
        base64url(Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) }))
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
