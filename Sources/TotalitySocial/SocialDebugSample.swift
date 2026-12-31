#if DEBUG
import Foundation
import TotalityUI

extension SocialModel {
    /// Seeds made-up sample posts and people in memory only, for `-show social -at PAGE` and Home's tile.
    public func applyDebugSample(page: String? = nil) {
        usesHomeSample = true
        func post(_ n: Int, _ author: String, _ name: String, _ body: String, _ scene: String,
                  audience: Audience = .everyone, minutes: Double, likes: Int = 24) -> SocialPost {
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-0000000004%02d", n))!
            DebugSampleAssets.sceneOverrides[id.uuidString] = scene
            var post = SocialPost(id: id, author: author, authorName: name, audience: audience, body: body,
                                  tags: ["wasatch"], date: Date().addingTimeInterval(-minutes * 60), likes: likes, comments: 6,
                                  media: [PostMedia(kind: .photo, path: "sample/\(n)", size: 1, width: 4, height: 3)])
            post.saved = true
            return post
        }
        let sunrise = post(1, "ana_reyes", "Ana Reyes", "Sunrise at the pass", "dawn4", minutes: 12, likes: 128)
        let tracks = post(2, "sam_okafor", "Sam Okafor", "First tracks of the year.", "lake", minutes: 60, likes: 61)
        let packed = post(3, "dana_w", "Dana Whitfield", "Packed. Too much, as always.", "forest", minutes: 20)
        let night = post(4, "leo_marsh", "Leo Marsh", "", "night", minutes: 1500)
        let keys = post(5, "priya_nair", "Priya Nair", "Cabin keys are ours!", "dusk", audience: .friends, minutes: 5)
        let seven = post(6, "dana_w", "Dana Whitfield", "See some of you at 7", "forest", audience: .closeFriends, minutes: 60)
        forYou = [sunrise, tracks]
        following = page == "soc-friends" ? [keys, seven] : page == "soc-following" ? [packed, night] : [sunrise]
        saved = [packed, night, sunrise, tracks]
        suggestedPeople = [("leo_marsh", "Leo Marsh"), ("priya_nair", "Priya Nair")].map {
            SocialProfile(username: $0.0, displayName: $0.1, bio: nil, photoKey: nil, posts: 0, followers: 0, following: 0,
                          iFollow: false, followsMe: false)
        }
        stories = [("sam_okafor", "Sam Okafor", "lake"), ("dana_w", "Dana Whitfield", "forest"), ("ana_reyes", "Ana Reyes", "dusk")]
            .enumerated().map { n, s in
                let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-0000000005%02d", n))!
                DebugSampleAssets.sceneOverrides[id.uuidString] = s.2
                return SocialStory(id: id, author: s.0, authorName: s.1, audience: .everyone, kind: .photo,
                                   media: [PostMedia(kind: .photo, path: "sample/story\(n)", size: 1, width: 3, height: 4)],
                                   date: Date().addingTimeInterval(-600))
            }
        debugPage = page
        phase = .ready
    }
}
#endif
