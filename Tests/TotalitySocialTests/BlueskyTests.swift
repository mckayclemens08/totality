import CryptoKit
import Foundation
import Testing
@testable import TotalitySocial

/// Bluesky in For you (issue 303): which posts qualify, how they mix in, and the sign-in's DPoP proofs.
@MainActor
@Suite struct BlueskyTests {
    private func item(likes: Int = 50, avatar: Bool = true, langs: [String]? = ["en"], reply: Bool = false, repost: Bool = false,
                      postLabel: Bool = false, authorLabel: String? = nil, embed: String? = nil, text: String = "Low tide",
                      did: String = "did:plc:abc") throws -> BlueskyAPI.FeedItem {
        var post: [String: Any] = [
            "uri": "at://\(did)/app.bsky.feed.post/3kabc", "cid": "bafy",
            "author": ["did": did, "handle": "rowan.bsky.social", "displayName": "Rowan Vale",
                       "avatar": avatar ? "https://cdn.bsky.app/img/avatar/plain/x/y@jpeg" : NSNull(),
                       "labels": authorLabel.map { [["val": $0]] } ?? []] as [String: Any],
            "record": ["text": text, "createdAt": "2026-12-06T08:00:00.000Z", "langs": langs ?? NSNull(),
                       "reply": reply ? ["root": [:], "parent": [:]] : NSNull()] as [String: Any],
            "likeCount": likes, "replyCount": 3, "repostCount": 2,
            "labels": postLabel ? [["val": "nudity"]] : [],
        ]
        if let embed {
            post["embed"] = ["$type": embed, "images": [["fullsize": "https://cdn.bsky.app/img/feed_fullsize/plain/x/y@jpeg"]]]
        }
        var entry: [String: Any] = ["post": post]
        if repost { entry["reason"] = ["$type": "app.bsky.feed.defs#reasonRepost"] }
        let data = try JSONSerialization.data(withJSONObject: entry)
        return try JSONDecoder().decode(BlueskyAPI.FeedItem.self, from: data)
    }

    private func qualifies(_ item: BlueskyAPI.FeedItem, hidden: Set<String> = []) -> Bool {
        BlueskyRules.qualifies(item, languages: ["en"], hidden: hidden)
    }

    @Test func aPlainPopularPostQualifies() throws {
        #expect(qualifies(try item()))
        #expect(qualifies(try item(embed: "app.bsky.embed.images#view")))
    }

    @Test func labelledPostsAndAuthorsNeverShow() throws {
        #expect(!qualifies(try item(postLabel: true)))
        #expect(!qualifies(try item(authorLabel: "!no-unauthenticated")), "authors who opted out of signed-out viewing")
        #expect(!qualifies(try item(authorLabel: "porn")))
    }

    @Test func repliesRepostsAndThinPostsAreLeftOut() throws {
        #expect(!qualifies(try item(reply: true)))
        #expect(!qualifies(try item(repost: true)))
        #expect(!qualifies(try item(likes: BlueskyRules.leastLikes - 1)))
        #expect(!qualifies(try item(avatar: false)))
        #expect(!qualifies(try item(langs: ["de"])))
        #expect(!qualifies(try item(langs: nil)))
        #expect(!qualifies(try item(text: "  ")))
        #expect(!qualifies(try item(embed: "app.bsky.embed.video#view")))
    }

    @Test func hiddenAccountsStayHidden() throws {
        #expect(!qualifies(try item(did: "did:plc:hidden"), hidden: ["did:plc:hidden"]))
    }

    @Test func aBlueskyPostBecomesAMarkedTile() throws {
        let post = try #require(try item(embed: "app.bsky.embed.images#view").post.socialPost)
        #expect(post.bluesky?.handle == "rowan.bsky.social")
        #expect(post.audience == .everyone)
        #expect(post.photos.first?.store == .bluesky)
        #expect(post.bluesky?.webURL?.absoluteString == "https://bsky.app/profile/did:plc:abc/post/3kabc")
        #expect(post.id == BlueskyAPI.id(for: "at://did:plc:abc/app.bsky.feed.post/3kabc"), "the same post keeps one ID")
    }

    @Test func photosOnlyComeFromBlueskysImageServer() {
        #expect(BlueskyRules.isImageURL(URL(string: "https://cdn.bsky.app/img/x")!))
        #expect(!BlueskyRules.isImageURL(URL(string: "https://evil.example/img.jpg")!))
        #expect(!BlueskyRules.isImageURL(URL(string: "http://cdn.bsky.app/img/x")!))
        #expect(!BlueskyRules.isImageURL(URL(string: "https://cdn.bsky.app.evil.example/x")!))
    }

    @Test func oneBlueskyPostAfterEveryTwoOfTotalitys() {
        func native(_ n: Int) -> SocialPost { SocialPost(id: UUID(), author: "n\(n)", audience: .everyone, body: "n", date: .now) }
        func sky(_ n: Int) -> SocialPost { SocialPost(id: UUID(), author: "b\(n).bsky.social", audience: .everyone, body: "b", date: .now) }
        let mixed = BlueskyRules.mix([native(1), native(2), native(3), native(4)], [sky(1), sky(2), sky(3)])
        #expect(mixed.map(\.author) == ["n1", "n2", "b1.bsky.social", "n3", "n4", "b2.bsky.social", "b3.bsky.social"])
        #expect(BlueskyRules.mix([], [sky(1)]).count == 1, "Bluesky fills For you when Totality has nothing")
        #expect(BlueskyRules.mix([native(1)], []).count == 1)
    }

    @Test func aDPoPProofIsSignedAndNamesItsRequest() throws {
        let key = P256.Signing.PrivateKey()
        let url = URL(string: "https://pds.example/xrpc/com.atproto.repo.createRecord?x=1")!
        let proof = try BlueskyAccount.proof(key: key, method: "POST", url: url, nonce: "n1", accessToken: "token")
        let parts = proof.split(separator: ".").map(String.init)
        #expect(parts.count == 3)
        func decode(_ text: String) throws -> Data {
            var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while s.count % 4 != 0 { s += "=" }
            return try #require(Data(base64Encoded: s))
        }
        let header = try #require(try JSONSerialization.jsonObject(with: decode(parts[0])) as? [String: Any])
        let claims = try #require(try JSONSerialization.jsonObject(with: decode(parts[1])) as? [String: Any])
        #expect(header["typ"] as? String == "dpop+jwt")
        #expect(header["alg"] as? String == "ES256")
        #expect((header["jwk"] as? [String: Any])?["d"] == nil, "the private key never goes in the proof")
        #expect(claims["htu"] as? String == "https://pds.example/xrpc/com.atproto.repo.createRecord", "no query in htu")
        #expect(claims["htm"] as? String == "POST")
        #expect(claims["nonce"] as? String == "n1")
        #expect(claims["ath"] as? String == BlueskyAccount.base64url(Data(SHA256.hash(data: Data("token".utf8)))))
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: decode(parts[2]))
        #expect(key.publicKey.isValidSignature(signature, for: Data((parts[0] + "." + parts[1]).utf8)))
    }

    @Test func pkceChallengeIsTheS256OfTheVerifier() {
        #expect(BlueskyAccount.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }
}
