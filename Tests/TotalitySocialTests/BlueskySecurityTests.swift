import CryptoKit
import Foundation
import Testing
@testable import TotalitySocial

@MainActor
@Suite struct BlueskySecurityTests {
    @Test func callbackRequiresRegisteredTargetAndUnambiguousParameters() throws {
        let issuer = "https://bsky.social"
        let query = "?code=code&state=state&iss=https%3A%2F%2Fbsky.social"
        let target = BlueskyAccount.redirectURI
        #expect(try BlueskyAccount.callbackCode(URL(string: target + query)!, state: "state", issuer: issuer) == "code")
        let invalid = [
            "com.usetotality.app:/oauth/other" + query,
            "com.usetotality.app:/oauth/%62luesky" + query,
            "com.usetotality.app://other/oauth/bluesky" + query,
            "another.app:/oauth/bluesky" + query,
            target + query + "#fragment",
            target + query + "&code=second",
            target + query + "&state=state",
            target + query + "&iss=https://bsky.social",
            target + query + "&error=access_denied",
            target + "?state=state&iss=https://bsky.social&code=",
            target + "?state=state&iss=https://wrong.example&code=code",
        ]
        for address in invalid {
            let url = try #require(URL(string: address))
            #expect(throws: BlueskyAccountError.self) {
                try BlueskyAccount.callbackCode(url, state: "state", issuer: issuer)
            }
        }
    }

    @Test func onlyAnExplicitFreshApprovalOpensTheKillSwitch() {
        var gate = BlueskyAvailability()
        let now = ContinuousClock.now
        #expect(!gate.allows(at: now))
        let enabled = Data(#"{"showBlueskyInForYou":true}"#.utf8)
        #expect(BlueskyAvailability.isApproval(enabled, status: 200))
        #expect(!BlueskyAvailability.isApproval(enabled, status: 503))
        #expect(BlueskyAvailability.remainingLifetime(age: "300") == nil)
        #expect(BlueskyAvailability.remainingLifetime(age: "295") == .seconds(5))
        #expect(BlueskyAvailability.remainingLifetime(age: "invalid") == nil)
        for config in ["{", "{}", #"{"showBlueskyInForYou":false}"#, #"{"showBlueskyInForYou":1}"#,
                       #"{"showBlueskyInForYou":"true"}"#] {
            #expect(!BlueskyAvailability.isApproval(Data(config.utf8), status: 200))
        }
        gate.approve(at: now)
        #expect(gate.allows(at: now))
        #expect(!gate.allows(at: now.advanced(by: BlueskyAvailability.lifetime)))
        let generation = gate.generation
        gate.invalidate()
        #expect(!gate.allows(at: now))
        #expect(gate.generation != generation)
    }

    @Test func failedRecheckDisablesSavedProfilesAndPreviouslyApprovedPosts() async throws {
        let model = SocialModel(server: FakeSocialWorld().person("rowan"), blueskyActivity: { _ in
            Issue.record("Saved must not read encrypted rows while the switch is off")
            throw SocialError.signedOut
        })
        model.me = "rowan"
        model.showBluesky = true
        model.blueskySwitchLoad = { request in
            BlueskyFixture.response(request, body: #"{"showBlueskyInForYou":true}"#)
        }
        let first = await model.blueskyAccess()
        #expect(first != nil)
        model.blueskySwitchLoad = { _ in throw URLError(.timedOut) }
        model.blueskyClient = BlueskyClient(load: { _ in
            Issue.record("Disabled Bluesky must not contact AppView")
            throw URLError(.badServerResponse)
        })

        #expect(await model.blueskyAccess(recheck: true) == nil)
        #expect(!model.blueskyOn)
        await model.loadSaved()
        #expect(model.saved.isEmpty)
        #expect(try await model.blueskyProfile("rowan.bsky.social") == nil)
    }

    @Test func aBlueskyPhotoOpensFullScreen() async throws {
        let model = SocialModel(server: FakeSocialWorld().person("rowan"))
        model.me = "rowan"
        model.showBluesky = true
        model.blueskySwitchLoad = { request in
            BlueskyFixture.response(request, body: #"{"showBlueskyInForYou":true}"#)
        }
        let picture = Data([1, 2, 3])
        model.blueskyClient = BlueskyClient(load: { request in
            (picture, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"])!)
        })
        let photo = PostMedia(kind: .photo, path: "https://cdn.bsky.app/img/feed_fullsize/plain/did:plc:other/bafyone@jpeg", size: 0, width: 4, height: 3, store: .bluesky)
        var post = SocialPost(id: UUID(), author: "rowan.bsky.social", audience: .everyone, title: nil, body: "Snow", tags: [], date: Date(), room: nil, media: [photo])
        post.bluesky = BlueskyRef(uri: "at://did:plc:other/app.bsky.feed.post/3one", cid: "bafy-one", did: "did:plc:other", handle: post.author, avatar: nil,
                                  threadRoot: BlueskyPostLink(uri: "at://did:plc:other/app.bsky.feed.post/3one", cid: "bafy-one"))
        let viewed = try await model.photoForViewer(photo, from: post)
        #expect(viewed.data == picture && !viewed.allowsCopy)
    }

    @Test func profileResultFromBeforeDisableIsDiscarded() async throws {
        let late = HeldRequest()
        let model = SocialModel(server: FakeSocialWorld().person("rowan"))
        model.showBluesky = true
        model.blueskySwitchLoad = { request in
            BlueskyFixture.response(request, body: #"{"showBlueskyInForYou":true}"#)
        }
        model.blueskyClient = BlueskyClient(load: { request in
            #expect(request.url?.lastPathComponent == "app.bsky.actor.getProfile")
            await late.hold()
            return BlueskyFixture.response(request, body: #"{"did":"did:plc:abc","handle":"rowan.bsky.social"}"#,
                                           headers: ["atproto-content-labelers": "did:plc:ar7c4by46qjdydhdevvrndac"])
        })
        let pending = Task { try await model.blueskyProfile("rowan.bsky.social") }
        await late.waitUntilHeld()
        model.setShowBluesky(false)
        await late.release()
        await #expect(throws: CancellationError.self) { try await pending.value }
    }

    @Test func disconnectCancelsRequestsAndDiscardsLateResponses() async throws {
        for expired in [false, true] {
            let late = HeldRequest()
            let fixture = BlueskyFixture(hold: expired ? "token" : "com.atproto.repo.createRecord", late: late,
                                         challenge: expired ? nil : "fresh")
            let store = TestBlueskyStore(BlueskyFixture.session(expired: expired))
            let account = BlueskyAccount(store: store, load: { try await fixture.load($0) })
            let request = Task { try await account.follow(did: BlueskyFixture.did) }
            await late.waitUntilHeld()
            try await account.disconnect()
            #expect(account.session == nil)
            #expect(store.load() == nil)
            #expect(await fixture.paths.filter { $0 == "revoke" }.count == 2)
            await late.release()
            await #expect(throws: CancellationError.self) { try await request.value }
            #expect(await fixture.cancelledAfterHold)
            #expect(await fixture.authorizations.count == (expired ? 0 : 1))
            #expect(store.writes == 0)
            #expect(account.session == nil)
        }
    }

    @Test func disconnectSurfacesKeychainFailureAndCanBeRetried() async throws {
        let fixture = BlueskyFixture()
        let store = TestBlueskyStore(BlueskyFixture.session(), blockDeletion: true)
        let account = BlueskyAccount(store: store, load: { try await fixture.load($0) })
        await #expect(throws: BlueskyAccountError.self) { try await account.disconnect() }
        #expect(account.session == nil)
        #expect(account.needsDisconnect)
        #expect(await fixture.paths.contains("revoke"))
        store.allowDeletion()
        try await account.disconnect()
        #expect(!account.needsDisconnect)
        #expect(store.load() == nil)
    }

    @Test func concurrentCallsShareOneRefreshAndPersistOnlyTheRotatedCredentials() async throws {
        let late = HeldRequest()
        let fixture = BlueskyFixture(hold: "token", late: late)
        let store = TestBlueskyStore(BlueskyFixture.session(expired: true))
        let account = BlueskyAccount(store: store, load: { try await fixture.load($0) })
        let first = Task { try await account.follow(did: BlueskyFixture.did) }
        await late.waitUntilHeld()
        let second = Task { try await account.follow(did: BlueskyFixture.did) }
        await Task.yield()
        await late.release()
        _ = try await first.value
        _ = try await second.value
        #expect(await fixture.paths.filter { $0 == "token" }.count == 1)
        #expect(await fixture.authorizations == ["DPoP rotated-access", "DPoP rotated-access"])
        #expect(store.writes == 1)
        #expect(store.load()?.refreshToken == "rotated-refresh")
        #expect(account.session?.pdsNonce != nil)
    }

    @Test func latePDSResponseDoesNotReplaceRotatedCredentialsOrNewerNonce() async throws {
        let late = HeldRequest()
        let fixture = BlueskyFixture(hold: "com.atproto.repo.createRecord", late: late)
        let session = BlueskyFixture.session()
        let store = TestBlueskyStore(session)
        var clock = session.expires.addingTimeInterval(-120)
        let account = BlueskyAccount(store: store, now: { clock }, load: { try await fixture.load($0) })
        let first = Task { try await account.follow(did: BlueskyFixture.did) }
        await late.waitUntilHeld()
        clock = session.expires
        _ = try await account.follow(did: BlueskyFixture.did)
        await late.release()
        _ = try await first.value
        #expect(await fixture.authorizations == ["DPoP access", "DPoP rotated-access"])
        #expect(account.session?.accessToken == "rotated-access")
        #expect(account.session?.pdsNonce == "pds-later-nonce")
        #expect(store.writes == 1)
    }

    @Test(arguments: ["invalid_grant", "wrong_scope", "wrong_type"])
    func invalidRefreshClearsTheSession(failure: String) async throws {
        let fixture = BlueskyFixture(tokenFailure: failure)
        let store = TestBlueskyStore(BlueskyFixture.session(expired: true))
        let account = BlueskyAccount(store: store, load: { try await fixture.load($0) })
        await #expect(throws: BlueskyAccountError.self) { try await account.follow(did: BlueskyFixture.did) }
        #expect(account.session == nil)
        #expect(store.load() == nil)
        #expect(await fixture.authorizations.isEmpty)
    }

    @Test(arguments: ["missing", "same", "fresh"])
    func retriesOnlyFreshPDSNonceChallenges(nonce: String) async throws {
        let fixture = BlueskyFixture(challenge: nonce)
        let account = BlueskyAccount(store: TestBlueskyStore(BlueskyFixture.session()), load: { try await fixture.load($0) })
        if nonce == "fresh" {
            _ = try await account.follow(did: BlueskyFixture.did)
            #expect(await fixture.authorizations.count == 2)
        } else {
            await #expect(throws: BlueskyAccountError.self) { try await account.follow(did: BlueskyFixture.did) }
            #expect(await fixture.authorizations.count == 1)
        }
    }

    @Test func aTokenResponseWithoutNonceCannotRotateCredentials() async throws {
        let fixture = BlueskyFixture(tokenFailure: "missing_nonce")
        let store = TestBlueskyStore(BlueskyFixture.session(expired: true))
        let account = BlueskyAccount(store: store, load: { try await fixture.load($0) })
        await #expect(throws: BlueskyAccountError.self) { try await account.follow(did: BlueskyFixture.did) }
        #expect(store.writes == 0)
        #expect(await fixture.authorizations.isEmpty)
    }

    @Test func OAuthEndpointsMustStayOnTheBlueskyIssuer() throws {
        #expect(BlueskyAccount.isIssuerEndpoint(URL(string: "https://bsky.social/oauth/token")!))
        for address in ["https://other.example/oauth/token", "https://bsky.social.example/oauth/token",
                        "https://viewer@bsky.social/oauth/token", "https://bsky.social:8443/oauth/token",
                        "http://bsky.social/oauth/token"] {
            #expect(!BlueskyAccount.isIssuerEndpoint(try #require(URL(string: address))))
        }
    }

    @Test(arguments: ["wrong_type", "wrong_resource", "extra_issuer", "redirect"])
    func unverifiedPDSSendsNoCredentials(discoveryFailure: String) async throws {
        let fixture = BlueskyFixture(discoveryFailure: discoveryFailure)
        let account = BlueskyAccount(store: TestBlueskyStore(BlueskyFixture.session()), load: { try await fixture.load($0) })
        await #expect(throws: BlueskyAccountError.self) { try await account.follow(did: BlueskyFixture.did) }
        #expect(await fixture.authorizations.isEmpty)
    }

    @Test func replyWritesTheSelectedParentAndPreservesTheThreadRoot() async throws {
        let fixture = BlueskyFixture()
        let account = BlueskyAccount(store: TestBlueskyStore(BlueskyFixture.session()), load: { try await fixture.load($0) })
        let model = SocialModel(server: FakeSocialWorld().person("rowan"))
        model.showBluesky = true
        model.blueskyAvailability.approve(at: .now)
        model.blueskyAccount = account
        let root = BlueskyPostLink(uri: "at://did:plc:root/app.bsky.feed.post/3root", cid: "bafy-root")
        let opened = BlueskyPostLink(uri: "at://did:plc:other/app.bsky.feed.post/3opened", cid: "bafy-opened")
        let parent = BlueskyPostLink(uri: "at://did:plc:rowan/app.bsky.feed.post/3parent", cid: "bafy-parent")
        var post = SocialPost(id: UUID(), author: "jules.bsky.social", audience: .everyone, body: "Low tide", date: .now)
        post.bluesky = BlueskyRef(uri: opened.uri, cid: opened.cid, did: "did:plc:other", handle: post.author,
                                  avatar: nil, threadRoot: root)
        var comment = SocialComment(id: UUID(), parent: nil, author: "rowan.bsky.social", body: "Where was this?", date: .now)
        #expect(!(await model.replyOnBluesky("By the harbour.", to: post, parent: comment)))
        #expect(await fixture.writeBody == nil)
        model.blueskyClient = BlueskyClient(load: { request in
            let author = ["did": "did:plc:rowan", "handle": "rowan.bsky.social"]
            let record = ["text": "Where was this?", "createdAt": "2026-12-06T08:00:00Z"]
            let thread: [String: Any] = [
                "post": ["uri": opened.uri, "cid": opened.cid, "author": author, "record": record],
                "replies": [["post": ["uri": parent.uri, "cid": parent.cid, "author": author, "record": record]]],
            ]
            let data = try JSONSerialization.data(withJSONObject: ["thread": thread])
            let (_, response) = BlueskyFixture.response(request, headers: ["atproto-content-labelers": "did:plc:ar7c4by46qjdydhdevvrndac"])
            return (data, response)
        })
        comment = try #require(try await model.comments(on: post).first)

        #expect(await model.replyOnBluesky("By the harbour.", to: post, parent: comment))
        let data = try #require(await fixture.writeBody)
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let record = try #require(payload["record"] as? [String: Any])
        let reply = try #require(record["reply"] as? [String: [String: String]])
        #expect(reply["root"] == ["uri": root.uri, "cid": root.cid])
        #expect(reply["parent"] == ["uri": parent.uri, "cid": parent.cid])
    }
}

private actor HeldRequest {
    private var started: CheckedContinuation<Void, Never>?
    private var completion: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation {
            completion = $0
            started?.resume()
            started = nil
        }
    }

    func waitUntilHeld() async {
        if completion != nil { return }
        await withCheckedContinuation { started = $0 }
    }

    func release() {
        completion?.resume()
        completion = nil
    }
}

private final class TestBlueskyStore: BlueskySessionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: BlueskySession?
    private var blockDeletion: Bool
    private var nonemptyWrites = 0

    init(_ session: BlueskySession, blockDeletion: Bool = false) {
        stored = session
        self.blockDeletion = blockDeletion
    }

    var writes: Int { lock.withLock { nonemptyWrites } }
    func load() -> BlueskySession? { lock.withLock { stored } }
    func allowDeletion() { lock.withLock { blockDeletion = false } }

    func save(_ session: BlueskySession?) throws {
        try lock.withLock {
            if session == nil && blockDeletion { throw URLError(.cannotRemoveFile) }
            if session != nil { nonemptyWrites += 1 }
            stored = session
        }
    }
}

private actor BlueskyFixture {
    static let did = "did:plc:z72i7hdynmk6r22z27h6tvur"
    static let pds = "https://pds.example"
    static let issuer = "https://bsky.social"
    let hold: String?
    let late: HeldRequest?
    let tokenFailure: String?
    let challenge: String?
    let discoveryFailure: String?
    private(set) var paths: [String] = []
    private(set) var authorizations: [String] = []
    private(set) var writeBody: Data?
    private(set) var cancelledAfterHold = false

    init(hold: String? = nil, late: HeldRequest? = nil, tokenFailure: String? = nil, challenge: String? = nil,
         discoveryFailure: String? = nil) {
        self.hold = hold
        self.late = late
        self.tokenFailure = tokenFailure
        self.challenge = challenge
        self.discoveryFailure = discoveryFailure
    }

    static func session(expired: Bool = false) -> BlueskySession {
        BlueskySession(did: did, handle: "rowan.bsky.social", pds: URL(string: pds)!, issuer: issuer,
                       tokenEndpoint: URL(string: issuer + "/oauth/token")!, accessToken: "access", refreshToken: "refresh",
                       expires: Date().addingTimeInterval(expired ? -1 : 600), dpopKey: P256.Signing.PrivateKey().rawRepresentation,
                       authNonce: "issuer-nonce", pdsNonce: "pds-nonce")
    }

    static func response(_ request: URLRequest, body: String = "{}", status: Int = 200,
                         headers: [String: String] = [:]) -> (Data, URLResponse) {
        let fields = ["Content-Type": "application/json"].merging(headers) { _, new in new }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: fields)!)
    }

    func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let path = try #require(request.url?.lastPathComponent)
        let first = !paths.contains(path)
        paths.append(path)
        if let auth = request.value(forHTTPHeaderField: "Authorization") { authorizations.append(auth) }
        if first, path == hold {
            await late?.hold()
            cancelledAfterHold = Task.isCancelled
        }
        switch path {
        case Self.did:
            let type = discoveryFailure == "wrong_type" ? "OtherService" : "AtprotoPersonalDataServer"
            return Self.response(request, body: """
                {"id":"\(Self.did)","service":[{"id":"#atproto_pds","type":"\(type)","serviceEndpoint":"\(Self.pds)"}]}
                """)
        case "oauth-protected-resource":
            if discoveryFailure == "redirect" {
                return Self.response(request, status: 302, headers: ["Location": "https://outside.example/resource"])
            }
            let resource = discoveryFailure == "wrong_resource" ? Self.pds + "/different" : Self.pds
            let issuers = discoveryFailure == "extra_issuer" ? #","https://outside.example""# : ""
            return Self.response(request, body: """
                {"resource":"\(resource)","authorization_servers":["\(Self.issuer)"\(issuers)]}
                """)
        case "oauth-authorization-server":
            return Self.response(request, body: """
                {"issuer":"\(Self.issuer)","pushed_authorization_request_endpoint":"\(Self.issuer)/oauth/par",
                 "authorization_endpoint":"\(Self.issuer)/oauth/authorize","token_endpoint":"\(Self.issuer)/oauth/token",
                 "revocation_endpoint":"\(Self.issuer)/oauth/revoke"}
                """)
        case "revoke":
            #expect(request.url?.host == "bsky.social")
            #expect(request.value(forHTTPHeaderField: "DPoP") != nil)
            return Self.response(request, headers: ["DPoP-Nonce": "issuer-nonce"])
        case "token":
            let headers = tokenFailure == "missing_nonce" ? [:] : ["DPoP-Nonce": "issuer-nonce"]
            if tokenFailure == "invalid_grant" {
                return Self.response(request, body: #"{"error":"invalid_grant"}"#, status: 400, headers: headers)
            }
            let scope = tokenFailure == "wrong_scope" ? "transition:generic" : "atproto transition:generic"
            let type = tokenFailure == "wrong_type" ? "Bearer" : "DPoP"
            return Self.response(request, body: """
                {"access_token":"rotated-access","refresh_token":"rotated-refresh","expires_in":300,
                 "sub":"\(Self.did)","scope":"\(scope)","token_type":"\(type)"}
                """, headers: headers)
        case "com.atproto.repo.createRecord":
            if let challenge, first {
                var headers = ["WWW-Authenticate": #"DPoP error="use_dpop_nonce""#]
                if challenge != "missing" { headers["DPoP-Nonce"] = challenge == "fresh" ? "next-nonce" : "pds-nonce" }
                return Self.response(request, status: 401, headers: headers)
            }
            writeBody = request.httpBody
            return Self.response(request, body: #"{"uri":"at://did:plc:abc/app.bsky.feed.post/3record"}"#,
                                 headers: ["DPoP-Nonce": first ? "pds-nonce" : "pds-later-nonce"])
        default:
            Issue.record("Unexpected Bluesky request")
            throw URLError(.unsupportedURL)
        }
    }
}
