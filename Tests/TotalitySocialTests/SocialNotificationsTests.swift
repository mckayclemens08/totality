import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

@MainActor
struct SocialNotificationsTests {
    @Test func activityBecomesAlertsWithTheRightTargets() {
        let post = UUID()
        let like = SocialNotifications.note(SocialActivity(
            kind: .like, id: UUID(), username: "jonah_r", post: post, postSnippet: "First frost", date: Date()
        ))
        #expect(like.title == "@jonah_r liked your post" && like.body == "\u{201C}First frost\u{201D}")
        #expect(like.target == NotificationTarget(module: .social, kind: "post", item: post.uuidString) && !like.isPrivate)

        let request = SocialNotifications.note(SocialActivity(kind: .request, id: UUID(), username: "sam", displayName: "Sam Ito", date: Date()))
        #expect(request.title == "Sam Ito asked to follow you" && request.actions == [.approve])
        #expect(request.target.kind == "request" && request.target.item == "sam" && request.kind == SocialNotifications.request)

        let reply = SocialNotifications.note(SocialActivity(kind: .reply, id: UUID(), username: "lena", post: post, snippet: "Agreed", date: Date()))
        #expect(reply.kind == SocialNotifications.comment && reply.body == "Agreed")
    }

    @Test func friendsPostsStartOffAndArePrivate() {
        #expect(!SocialNotifications.friendsPost.startsOn && SocialNotifications.closeFriendsPost.startsOn)
        #expect(Set(SocialNotifications.note(SocialActivity(kind: .follower, id: UUID(), username: "kai", date: Date())).id.split(separator: ".").prefix(2)) == ["social", "follower"])
    }

    @Test func aLikeIsCountedOnceAndEachGroupIsItsOwnAlert() {
        let counted = SeenAlerts(defaults: UserDefaults(suiteName: "likes-\(UUID().uuidString)")!, key: "likes")
        let post = UUID()
        func like(_ who: String, _ seconds: Double) -> SocialActivity {
            SocialActivity(kind: .like, id: UUID(), username: who, post: post, date: Date(timeIntervalSince1970: 1_790_000_000 + seconds))
        }
        let first = like("jonah", 0)
        #expect(SocialNotifications.groupLikes(SocialNotifications.uncounted([first], counted: counted)).map(\.title) == ["@jonah liked your post"])
        // The next look overlaps the last: Jonah's like is already told.
        let pair = [like("sam", 10), like("lena", 20)]
        let second = SocialNotifications.groupLikes(SocialNotifications.uncounted([first] + pair, counted: counted))
        #expect(second.map(\.title) == ["2 new likes on your post"])
        let third = SocialNotifications.groupLikes(SocialNotifications.uncounted(pair + [like("kai", 30), like("ana", 40)], counted: counted))
        #expect(third.map(\.title) == ["2 new likes on your post"])
        #expect(second.first?.id != third.first?.id)
        #expect(SocialNotifications.uncounted([first] + pair, counted: counted).isEmpty)
    }
}
