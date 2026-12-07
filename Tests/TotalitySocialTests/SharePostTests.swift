import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

private func post(_ audience: Audience, by author: String = "maya") -> SocialPost {
    SocialPost(id: UUID(), author: author, authorName: "Maya Reyes", audience: audience, body: "Finally got up to Delicate Arch.", date: Date())
}

@MainActor
@Suite struct SharePolicyTests {
    @Test func publicAndFriendsPostsCanBeSharedByAnyone() {
        #expect(SharePolicy.canShare(post(.everyone), me: "jonah", blocked: []))
        #expect(SharePolicy.canShare(post(.friends), me: "jonah", blocked: []))
    }

    @Test func closeFriendsPostsOnlyByTheirAuthor() {
        #expect(!SharePolicy.canShare(post(.closeFriends), me: "jonah", blocked: []))
        #expect(!SharePolicy.canShare(post(.closeFriends), me: nil, blocked: []))
        #expect(SharePolicy.canShare(post(.closeFriends), me: "Maya", blocked: []))
    }

    @Test func aBlockedAuthorsPostsGetNoShare() {
        #expect(!SharePolicy.canShare(post(.everyone), me: "jonah", blocked: ["maya"]))
        #expect(!SharePolicy.canShare(post(.friends, by: "Maya"), me: "jonah", blocked: ["maya"]))
    }

    @Test func copyLinkIsForPublicPostsOnly() {
        let open = post(.everyone)
        #expect(SharePolicy.link(for: open)?.absoluteString == "https://usetotality.com/post/\(open.id.uuidString.lowercased())")
        #expect(SharePolicy.linkReason(for: open) == nil)
        #expect(SharePolicy.link(for: post(.friends)) == nil)
        #expect(SharePolicy.link(for: post(.closeFriends)) == nil)
        #expect(SharePolicy.linkReason(for: post(.friends)) != nil)
    }

    @Test func publicPostURLRequiresTheExactHTTPSHostPathAndUUID() throws {
        let open = post(.everyone)
        let link = try #require(SharePolicy.link(for: open))
        #expect(SharePolicy.publicPostID(in: link) == open.id)
        for address in [
            "https://example.org/post/\(open.id)", "http://usetotality.com/post/\(open.id)",
            "https://usetotality.com/post/invalid", "https://usetotality.com/post/\(open.id)/comments",
            "https://usetotality.com/article/\(open.id)", "https://name@usetotality.com/post/\(open.id)",
            "https://usetotality.com/post/\(open.id)?preview=1", "https://usetotality.com/post/\(open.id)#text"
        ] {
            #expect(SharePolicy.publicPostID(in: try #require(URL(string: address))) == nil)
        }
    }

    @Test func theRefNamesThePostAndNoKey() {
        let p = post(.friends)
        let ref = SocialModel.ref(for: p)
        #expect(ref.module == .social && ref.kind == .post && ref.id == p.id && ref.keyRef == .plain)
    }
}

@MainActor
@Suite struct RecipientPostShareTests {
    private struct Pair {
        let owner: FakeSocial
        let ownerRooms: FakeRooms
        let recipient: FakeSocial
        let recipientRooms: FakeRooms
        let model: SocialModel
    }

    private func pair() async throws -> Pair {
        let world = FakeSocialWorld()
        let matrix = FakeServer()
        let owner = world.person("maya")
        let recipient = world.person("jonah")
        let ownerRooms = matrix.device(for: "maya")
        let recipientRooms = matrix.device(for: "jonah")
        try await recipient.setFollowing(true, "maya")
        try await owner.setFollowing(true, "jonah")
        return Pair(owner: owner, ownerRooms: ownerRooms, recipient: recipient, recipientRooms: recipientRooms,
                    model: SocialModel(server: recipient, privateRooms: recipientRooms))
    }

    private func sharedPost(_ pair: Pair, audience: Audience) async throws -> (ContentRef, String) {
        let author = PrivatePosts(rooms: pair.ownerRooms)
        try await author.setMembers(["jonah"], of: audience)
        let result = try await author.publishWithRoom(audience, title: nil, body: "The trailhead moved to the north lot.",
                                                      tags: [], media: [], date: Date())
        let ref = ContentRef(module: .social, kind: .post, id: result.id, keyRef: .plain,
                             preview: .init(title: "I am an untrusted sender preview"))
        return (ref, result.room)
    }

    @Test func publicLinksRecheckAvailabilityAndCannotOpenCachedPrivatePosts() async throws {
        let pair = try await pair()
        // A cached private post never opens from a public link. Checked before blocking, which ends the follow.
        let (privateRef, _) = try await sharedPost(pair, audience: .friends)
        let privatePost = try #require(try await pair.model.resolveSharedPost(privateRef, author: "maya"))
        pair.model.remember([privatePost])
        #expect(try await pair.model.resolvePublicPostLink(privateRef.id) == nil)

        let id = try await pair.owner.publish(title: nil, body: "The trail is open.", tags: [], media: [])
        let found = try #require(try await pair.model.resolvePublicPostLink(id))
        #expect(found.id == id)
        pair.model.remember([found])
        let profile = try await pair.model.profile("maya")
        #expect(await pair.model.setBlocked(true, profile))
        #expect(try await pair.model.resolvePublicPostLink(id) == nil)
        #expect(await pair.model.setBlocked(false, profile))
        try await pair.owner.delete(id)
        #expect(try await pair.model.resolvePublicPostLink(id) == nil)

        let signedOut = SocialModel(server: RestSocialServer(
            base: URL(string: "https://example.org")!, publishableKey: "",
            token: { throw SocialError.signedOut }, username: { nil }
        ))
        await #expect(throws: SocialError.signedOut) { try await signedOut.resolvePublicPostLink(id) }
    }

    @Test(arguments: [Audience.friends, .closeFriends])
    func opensAnAuthorizedPrivatePostThatWasNeverInTheRecipientFeed(_ audience: Audience) async throws {
        let pair = try await pair()
        let (ref, _) = try await sharedPost(pair, audience: audience)
        #expect(pair.model.post(ref.id) == nil)
        let state = await pair.model.sharedCard(ref, author: "maya")
        guard case .card(let card) = state else { Issue.record("Expected an authorized card"); return }
        #expect(card.text == "The trailhead moved to the north lot.")
        #expect(card.audience == audience.name)
        #expect(await pair.model.openShared(ref, author: "maya", canOpen: { true }) == nil)
        #expect(pair.model.requestedSharedPost?.ref == ref)
    }

    @Test func revokedMembershipAndRedactionHideCachedPreviews() async throws {
        let pair = try await pair()
        let (ref, room) = try await sharedPost(pair, audience: .closeFriends)
        let original = try #require(try await pair.model.resolveSharedPost(ref, author: "maya"))
        pair.model.remember([original])
        try await pair.ownerRooms.remove("jonah", from: room)
        #expect(await pair.model.sharedCard(ref, author: "maya") == .unavailable(author: "maya"))
        #expect(await pair.model.openShared(ref, author: "maya", canOpen: { true }) == .unavailable(author: "maya"))
        #expect(pair.model.requestedSharedPost == nil)

        try await pair.ownerRooms.invite("jonah", as: .viewer, to: room)
        try await pair.ownerRooms.post(RoomMessage.delete(post: ref.id).encoded, to: room)
        #expect(await pair.model.sharedCard(ref, author: "maya") == .unavailable(author: "maya"))
    }

    @Test func failedRefreshAndBlockedAuthorNeverReturnAPreviousCard() async throws {
        let pair = try await pair()
        let (ref, _) = try await sharedPost(pair, audience: .friends)
        let original = try #require(try await pair.model.resolveSharedPost(ref, author: "maya"))
        pair.model.remember([original])
        pair.recipientRooms.historyError = .unavailable("Offline")
        #expect(await pair.model.sharedCard(ref, author: "maya") == .failed)
        pair.recipientRooms.historyError = nil

        let profile = try await pair.model.profile("maya")
        #expect(await pair.model.setBlocked(true, profile))
        #expect(await pair.model.sharedCard(ref, author: "maya") == .unavailable(author: "maya"))
        #expect(await pair.model.sharedCard(ref, author: "untrusted") == .unavailable(author: "untrusted"))
    }

    @Test func friendsPostDisappearsWhenTheAuthorStopsFollowingBeforeRoomSync() async throws {
        let pair = try await pair()
        let (ref, _) = try await sharedPost(pair, audience: .friends)
        #expect(try await pair.model.resolveSharedPost(ref, author: "maya") != nil)
        try await pair.owner.setFollowing(false, "jonah")
        #expect(await pair.model.sharedCard(ref, author: "maya") == .unavailable(author: "maya"))
    }
}
