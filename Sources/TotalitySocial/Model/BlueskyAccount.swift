import CryptoKit
import Foundation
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
    func save(_ session: BlueskySession?)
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

    public func save(_ session: BlueskySession?) {
        if let session, let data = try? JSONEncoder().encode(session) {
            try? store.save(data, as: name)
        } else {
            try? store.delete(name)
        }
    }
}

@MainActor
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
    private let http: URLSession
    public private(set) var session: BlueskySession?

    public init(store: any BlueskySessionStore, http: URLSession = .shared) {
        sessionStore = store
        self.http = http
        session = store.load()
    }

    public var handle: String? { session?.handle }

    // MARK: Signing in

    public func connect(signIn: SignIn) async throws {
        let server = try await authorizationServer(Self.entryway)
        let key = P256.Signing.PrivateKey()
        let verifier = Self.randomToken()
        let state = Self.randomToken()
        var nonce: String?
        let par: [String: Any] = try await form(server.par, [
            "client_id": Self.clientID, "response_type": "code", "redirect_uri": Self.redirectURI, "scope": Self.scope,
            "state": state, "code_challenge": Self.challenge(verifier), "code_challenge_method": "S256",
        ], key: key, nonce: &nonce)
        guard let requestURI = par["request_uri"] as? String,
              var page = URLComponents(url: server.authorize, resolvingAgainstBaseURL: false) else {
            throw BlueskyAccountError.failed("Bluesky's sign-in didn't start. Try again.")
        }
        page.queryItems = [URLQueryItem(name: "client_id", value: Self.clientID), URLQueryItem(name: "request_uri", value: requestURI)]
        guard let pageURL = page.url else { throw BlueskyAccountError.failed("Bluesky's sign-in didn't start.") }

        let callback = try await signIn(pageURL, Self.callbackScheme)
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { throw BlueskyAccountError.failed("That sign-in didn't match. Try again.") }
        if value("error") != nil { throw BlueskyAccountError.failed("Bluesky didn't connect. Nothing was changed.") }
        guard let code = value("code"), value("iss") == server.issuer else {
            throw BlueskyAccountError.failed("That sign-in came from somewhere unexpected. Nothing was changed.")
        }
        let token: [String: Any] = try await form(server.token, [
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirectURI,
            "code_verifier": verifier, "client_id": Self.clientID,
        ], key: key, nonce: &nonce)
        guard let access = token["access_token"] as? String, let did = token["sub"] as? String,
              (token["token_type"] as? String)?.lowercased() == "dpop", did.hasPrefix("did:") else {
            throw BlueskyAccountError.failed("Bluesky's answer wasn't what Totality expected. Nothing was changed.")
        }
        // The account must really be hosted where this sign-in server speaks for it.
        let identity = try await resolve(did)
        let host = try await authorizationServerURL(for: identity.pds)
        guard host == server.issuer else { throw BlueskyAccountError.failed("That account's sign-in server didn't match. Nothing was changed.") }
        let new = BlueskySession(
            did: did, handle: identity.handle ?? did, pds: identity.pds, issuer: server.issuer, tokenEndpoint: server.token,
            accessToken: access, refreshToken: token["refresh_token"] as? String,
            expires: Date().addingTimeInterval((token["expires_in"] as? Double) ?? 300), dpopKey: key.rawRepresentation,
            authNonce: nonce, pdsNonce: nil
        )
        session = new
        sessionStore.save(new)
    }

    /// Signs this iPhone out of Bluesky. Anything already done there stays there.
    public func disconnect() {
        session = nil
        sessionStore.save(nil)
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

    /// A reply you typed, under a top-level Bluesky post. Bluesky allows 300 characters.
    public func reply(_ text: String, to ref: BlueskyRef) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 300 else { throw BlueskyAccountError.failed("A reply on Bluesky can be up to 300 characters.") }
        let parent = ["uri": ref.uri, "cid": ref.cid]
        var record: [String: Any] = ["text": trimmed, "reply": ["root": parent, "parent": parent]]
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
        var result: [String: (like: String?, repost: String?)] = [:]
        for chunk in stride(from: 0, to: uris.count, by: 25).map({ Array(uris[$0..<min($0 + 25, uris.count)]) }) {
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
            $0.reason == nil && $0.post.record.reply == nil && ($0.post.labels ?? []).isEmpty && ($0.post.author.labels ?? []).isEmpty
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
        try await refreshIfNeeded()
        guard var session else { throw BlueskyAccountError.notConnected }
        let key = try P256.Signing.PrivateKey(rawRepresentation: session.dpopKey)
        var components = URLComponents(url: session.pds.appendingPathComponent("xrpc/" + method), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw BlueskyAccountError.failed("Bluesky's address was wrong.") }
        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.httpMethod = body == nil ? "GET" : "POST"
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            if appView { request.setValue(Self.appView, forHTTPHeaderField: "atproto-proxy") }
            request.setValue("DPoP \(session.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue(try Self.proof(key: key, method: request.httpMethod ?? "GET", url: url, nonce: session.pdsNonce,
                                            accessToken: session.accessToken), forHTTPHeaderField: "DPoP")
            let (data, response) = try await send(request)
            if let nonce = response.value(forHTTPHeaderField: "DPoP-Nonce") { session.pdsNonce = nonce }
            if response.statusCode == 401, attempt == 0,
               response.value(forHTTPHeaderField: "WWW-Authenticate")?.contains("use_dpop_nonce") == true {
                continue
            }
            self.session = session
            sessionStore.save(session)
            if response.statusCode == 401 { throw BlueskyAccountError.failed("Bluesky signed this iPhone out. Connect again in Social settings.") }
            guard (200..<300).contains(response.statusCode) else { throw BlueskyAccountError.failed("Bluesky didn't answer. Nothing was changed there.") }
            return data
        }
        throw BlueskyAccountError.failed("Bluesky didn't answer. Nothing was changed there.")
    }

    private func refreshIfNeeded() async throws {
        guard var session else { throw BlueskyAccountError.notConnected }
        guard session.expires.timeIntervalSinceNow < 60 else { return }
        guard let refresh = session.refreshToken else { disconnect(); throw BlueskyAccountError.failed("Bluesky signed this iPhone out. Connect again in Social settings.") }
        let key = try P256.Signing.PrivateKey(rawRepresentation: session.dpopKey)
        var nonce = session.authNonce
        let token: [String: Any]
        do {
            token = try await form(session.tokenEndpoint, ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": Self.clientID],
                                   key: key, nonce: &nonce)
        } catch {
            throw BlueskyAccountError.failed("Bluesky didn't answer. Nothing was changed there.")
        }
        guard let access = token["access_token"] as? String, token["sub"] as? String == session.did else {
            disconnect()
            throw BlueskyAccountError.failed("Bluesky signed this iPhone out. Connect again in Social settings.")
        }
        session.accessToken = access
        session.refreshToken = token["refresh_token"] as? String ?? session.refreshToken
        session.expires = Date().addingTimeInterval((token["expires_in"] as? Double) ?? 300)
        session.authNonce = nonce
        self.session = session
        sessionStore.save(session)
    }

    // MARK: Sign-in server

    struct AuthorizationServer {
        let issuer: String
        let par: URL
        let authorize: URL
        let token: URL
    }

    private func authorizationServer(_ base: URL) async throws -> AuthorizationServer {
        let data = try await get(base.appendingPathComponent(".well-known/oauth-authorization-server"))
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let issuer = json["issuer"] as? String, issuer == base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
              let par = (json["pushed_authorization_request_endpoint"] as? String).flatMap(URL.init(string:)),
              let authorize = (json["authorization_endpoint"] as? String).flatMap(URL.init(string:)),
              let token = (json["token_endpoint"] as? String).flatMap(URL.init(string:)),
              [par, authorize, token].allSatisfy({ $0.scheme == "https" }) else {
            throw BlueskyAccountError.failed("Bluesky's sign-in isn't available right now.")
        }
        return AuthorizationServer(issuer: issuer, par: par, authorize: authorize, token: token)
    }

    private func authorizationServerURL(for pds: URL) async throws -> String {
        let data = try await get(pds.appendingPathComponent(".well-known/oauth-protected-resource"))
        let servers = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["authorization_servers"] as? [String]
        guard let first = servers?.first else { throw BlueskyAccountError.failed("That Bluesky account's server didn't answer.") }
        return first
    }

    struct Identity {
        let pds: URL
        let handle: String?
    }

    /// Where a Bluesky account lives, from its DID document.
    private func resolve(_ did: String) async throws -> Identity {
        let url: URL?
        if did.hasPrefix("did:plc:") {
            url = URL(string: "https://plc.directory/" + did)
        } else if did.hasPrefix("did:web:") {
            url = URL(string: "https://\(did.dropFirst("did:web:".count))/.well-known/did.json")
        } else {
            url = nil
        }
        guard let url else { throw BlueskyAccountError.failed("That Bluesky account isn't supported.") }
        let json = (try? JSONSerialization.jsonObject(with: try await get(url))) as? [String: Any] ?? [:]
        guard json["id"] as? String == did,
              let services = json["service"] as? [[String: Any]],
              let pds = services.first(where: { ($0["id"] as? String)?.hasSuffix("#atproto_pds") == true })?["serviceEndpoint"] as? String,
              let pdsURL = URL(string: pds), pdsURL.scheme == "https" else {
            throw BlueskyAccountError.failed("That Bluesky account's server couldn't be found.")
        }
        let handle = (json["alsoKnownAs"] as? [String])?.first { $0.hasPrefix("at://") }.map { String($0.dropFirst(5)) }
        return Identity(pds: pdsURL, handle: handle)
    }

    // MARK: HTTP

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await send(request)
        guard (200..<300).contains(response.statusCode) else { throw BlueskyAccountError.failed("Bluesky didn't answer. Try again in a moment.") }
        return data
    }

    /// A form post to the sign-in server with a DPoP proof, retried once with the nonce it asks for.
    private func form(_ url: URL, _ fields: [String: String], key: P256.Signing.PrivateKey, nonce: inout String?) async throws -> [String: Any] {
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
            let (data, response) = try await send(request)
            if let fresh = response.value(forHTTPHeaderField: "DPoP-Nonce") { nonce = fresh }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            if response.statusCode == 400, json["error"] as? String == "use_dpop_nonce", attempt == 0 { continue }
            guard (200..<300).contains(response.statusCode) else { throw BlueskyAccountError.failed("Bluesky didn't connect. Nothing was changed.") }
            return json
        }
        throw BlueskyAccountError.failed("Bluesky didn't connect. Nothing was changed.")
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await http.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw BlueskyAccountError.failed("Bluesky didn't answer.") }
            return (data, response)
        } catch let error as BlueskyAccountError {
            throw error
        } catch {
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
