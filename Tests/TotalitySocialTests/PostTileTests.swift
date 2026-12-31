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

    @Test func theLineUnderTheNameSaysHowLongAgoAndWhoCanSeeIt() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func age(_ seconds: Double) -> String { PostTile.age(now.addingTimeInterval(-seconds), now: now, calendar: calendar) }
        #expect(age(5) == "just now")
        #expect(age(12 * 60) == "12 min")
        #expect(age(3600) == "1 hr")
        #expect(age(25 * 3600) == "Yesterday")
        #expect(age(3 * 86_400) == "3 days")
        var close = SocialPost(id: UUID(), author: "dana", audience: .closeFriends, body: "Hi",
                               date: now.addingTimeInterval(-3600))
        #expect(PostTile.detail(close, now: now) == "Close friends · 1 hr", "No room, so it doesn't claim to be encrypted.")
        close.groupName = "Trail Crew"
        #expect(PostTile.detail(close, now: now) == "by @dana · 1 hr")
    }

    @Test func photosAndVideosOpenFullScreenButArticlesDoNot() {
        #expect(PostDetailView.fillsScreen(post([PostMedia(kind: .video, path: "a/b.mp4", size: 1)])))
        #expect(PostDetailView.fillsScreen(post([PostMedia(kind: .photo, path: "a/b.jpg", size: 1)])))
        #expect(!PostDetailView.opensFullScreen(post([PostMedia(kind: .photo, path: "a/b.jpg", size: 1)])))
        #expect(PostDetailView.opensFullScreen(post([PostMedia(kind: .video, path: "a/b.mp4", size: 1)])))
        #expect(!PostDetailView.fillsScreen(post([PostMedia(kind: .photo, path: "a/b.jpg", size: 1)], subtitle: "Cover")))
        #expect(!PostDetailView.fillsScreen(post([PostMedia(kind: .audio, path: "a/b.m4a", size: 1)])))
        #expect(!PostDetailView.fillsScreen(post()))
    }
}

@MainActor
@Test func aStripOfAPictureIsShownWholeAndAPhotoFillsItsTile() {
    #expect(PostPhoto.isStrip(width: 1766, height: 462))
    #expect(PostPhoto.isStrip(width: 400, height: 1200))
    #expect(!PostPhoto.isStrip(width: 1600, height: 900))
    #expect(!PostPhoto.isStrip(width: 900, height: 1600))
    func shape(_ width: Int?, _ height: Int?) -> CGFloat {
        PostTile.shape(of: PostMedia(kind: .photo, path: "a", size: 1, width: width, height: height))
    }
    #expect(shape(900, 1600) == 4.0 / 5)
    #expect(shape(1000, 1000) == 1)
    #expect(shape(2400, 600) == 3.0 / 2)
    #expect(shape(nil, nil) == 4.0 / 5)
}
