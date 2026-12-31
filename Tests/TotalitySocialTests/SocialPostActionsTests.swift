import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

@MainActor
struct SocialPostActionsTests {
    @Test func preloadStaysOffInLowDataModeAndFollowsTheSwitch() {
        #expect(VideoPreload.allowed(expensive: false, constrained: false, onMobileData: false))
        #expect(VideoPreload.allowed(expensive: true, constrained: false, onMobileData: true))
        #expect(!VideoPreload.allowed(expensive: true, constrained: false, onMobileData: false))
        #expect(!VideoPreload.allowed(expensive: false, constrained: true, onMobileData: true))
    }

    @Test func preloadTakesTheNextVideoOnly() {
        func post(_ video: String?) -> SocialPost {
            SocialPost(id: UUID(), author: "a", audience: .everyone, body: "", date: Date(),
                       media: video.map { [PostMedia(kind: .video, path: $0, size: 1)] } ?? [])
        }
        let posts = [post("first"), post(nil), post("third")]
        #expect(VideoPreload.next(after: posts[0].id, in: posts)?.path == "third")
        #expect(VideoPreload.next(after: posts[2].id, in: posts) == nil)
    }

    @Test func encryptedIsSaidOnlyForAPostInItsRoom() {
        func post(_ room: String?) -> SocialPost {
            SocialPost(id: UUID(), author: "a", audience: .friends, body: "", date: Date(), room: room)
        }
        #expect(post(nil).audienceChip == "Friends")
        #expect(post("!room").audienceChip == "Friends · encrypted")
    }

    @Test func eachNarrowerChoiceNamesWhoIsLeftOut() {
        #expect(Reach.anyone.cannotComment == nil && Reach.anyone.cannotMessage == nil)
        for reach in [Reach.followers, .friends, .noOne] { #expect(reach.cannotComment != nil) }
        #expect(Reach.friends.cannotMessage?.contains("Followers who aren't friends") == true)
    }

    @Test func aCommentIsDeletedOnlyByItsAuthorOrThePostOwner() async throws {
        let world = FakeSocialWorld()
        let owner = SocialModel(server: world.person("maya"))
        let other = SocialModel(server: world.person("jonah"))
        let stranger = SocialModel(server: world.person("priya"))
        for model in [owner, other, stranger] { await model.load() }
        #expect(await owner.publish(.everyone, title: "", body: "Hello"))
        let post = try #require(owner.forYou.first ?? owner.following.first)
        #expect(await other.comment("Hi", on: post, replyingTo: nil))
        let list = try await owner.comments(on: post)
        let comment = try #require(list.first)

        #expect(!stranger.canDelete(comment, on: post))
        #expect(await stranger.deleteComment(comment, on: post, from: list) == nil)
        #expect(other.canDelete(comment, on: post))
        #expect(await owner.deleteComment(comment, on: post, from: list) == [])
        #expect(try await owner.comments(on: post).isEmpty)
    }
}
