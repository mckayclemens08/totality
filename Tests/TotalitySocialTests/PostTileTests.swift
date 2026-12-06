import Foundation
import Testing
@testable import TotalitySocial

/// The redesign's rules that don't need a screen (approved 2026-12-05).
@MainActor @Suite struct PostTileTests {
    private func post(_ media: [PostMedia] = [], subtitle: String? = nil) -> SocialPost {
        var post = SocialPost(id: UUID(), author: "maya", audience: .everyone, body: "Hi", date: .now, media: media)
        post.articleSubtitle = subtitle
        return post
    }

    @Test func captionsStopAtFiveHundredWhileWordsPostsKeepTheLongLimit() {
        let caption = String(repeating: "a", count: 501)
        #expect(PostLimits.problem(title: "", body: caption, hasMedia: true) == "The caption is 1 characters too long.")
        #expect(PostLimits.problem(title: "", body: String(repeating: "a", count: 500), hasMedia: true) == nil)
        #expect(PostLimits.problem(title: "", body: caption, hasMedia: false) == nil, "A Words post may run to 5,000.")
        #expect(PostLimits.bodyLimit(hasMedia: false) == PostLimits.body)
    }

    @Test func eachClipGetsItsOwnBarsAndTheyStayInRange() {
        let one = ClipBars.heights(UUID())
        let two = ClipBars.heights(UUID())
        #expect(one.count == ClipBars.count)
        #expect(one != two, "No two audio posts look alike.")
        #expect(one.allSatisfy { (0.15...1).contains($0) })
        let seed = UUID()
        #expect(ClipBars.heights(seed) == ClipBars.heights(seed), "The same post always draws the same bars.")
    }

    @Test func savedFiltersSplitMediaFromArticles() {
        let photo = post([PostMedia(kind: .photo, path: "a/b.jpg", size: 1)])
        let article = post(subtitle: "Three weeks on the river")
        let words = post()
        #expect(SavedPostsView.Filter.media.includes(photo))
        #expect(!SavedPostsView.Filter.media.includes(article))
        #expect(SavedPostsView.Filter.articles.includes(article))
        #expect(!SavedPostsView.Filter.articles.includes(words))
        #expect(SavedPostsView.Filter.all.includes(words))
    }

    @Test func photosAndVideosOpenFullScreenButArticlesDoNot() {
        #expect(PostDetailView.fillsScreen(post([PostMedia(kind: .photo, path: "a/b.jpg", size: 1)])))
        #expect(!PostDetailView.fillsScreen(post([PostMedia(kind: .photo, path: "a/b.jpg", size: 1)], subtitle: "Cover")))
        #expect(!PostDetailView.fillsScreen(post([PostMedia(kind: .audio, path: "a/b.m4a", size: 1)])))
        #expect(!PostDetailView.fillsScreen(post()))
    }
}
