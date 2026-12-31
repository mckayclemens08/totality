#if DEBUG
import Foundation
import TotalityCore
import TotalityUI

extension SocialModel {
    /// Seeds made-up sample posts and people in memory only, for `-show social -at PAGE` and Home's tile.
    public func applyDebugSample(page: String? = nil) {
        usesHomeSample = true
        func post(_ n: Int, _ author: String, _ name: String, _ body: String, _ scene: String,
                  audience: Audience = .everyone, minutes: Double, likes: Int = 24, room: String? = nil) -> SocialPost {
            let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-0000000004%02d", n))!
            DebugSampleAssets.sceneOverrides[id.uuidString] = scene
            DebugSampleAssets.sceneOverrides["sample/\(n)"] = scene
            var post = SocialPost(id: id, author: author, authorName: name, audience: audience, body: body,
                                  tags: ["wasatch"], date: Date().addingTimeInterval(-minutes * 60), likes: likes, comments: 6, room: room,
                                  media: [PostMedia(kind: .photo, path: "sample/\(n)", size: 1, width: 4, height: 3)])
            post.saved = true
            return post
        }
        var sunrise = post(1, "ana_reyes", "Ana Reyes", "Sunrise at the pass", "dawn4", minutes: 12, likes: 128)
        if page == "post" || page == "m-post" {
            sunrise.tags = []
            sunrise.saved = false
            sunrise.comments = 14
            sunrise.edited = true
        }
        var tracks = post(2, "sam_okafor", "Sam Okafor", "First tracks of the year.", "lake", minutes: 60, likes: 61)
        tracks.media.append(PostMedia(kind: .video, path: "sample/video", size: 1, width: 4, height: 3, duration: 24))
        let packed = post(3, "dana_w", "Dana Whitfield", "Packed. Too much, as always.", "forest", minutes: 20)
        let night = post(4, "leo_marsh", "Leo Marsh", "", "night", minutes: 1500)
        let keys = post(5, "priya_nair", "Priya Nair", "Cabin keys are ours!", "dusk", audience: .friends, minutes: 5, room: "!sample")
        let seven = post(6, "dana_w", "Dana Whitfield", "See some of you at 7", "forest", audience: .closeFriends, minutes: 60)
        forYou = [sunrise, tracks]
        following = page == "soc-friends" ? [keys, seven] : page == "soc-following" ? [packed, night] : [sunrise]
        saved = [packed, night, sunrise, tracks]
        suggestedPeople = [("leo_marsh", "Leo Marsh"), ("priya_nair", "Priya Nair")].map {
            SocialProfile(username: $0.0, displayName: $0.1, bio: nil, photoKey: nil, posts: 0, followers: 0, following: 0,
                          iFollow: false, followsMe: false)
        }
        me = "maya_c"
        stories = [("ana_reyes", "Ana Reyes", "dusk4"), ("dana_w", "Dana Whitfield", "forest"), ("sam_okafor", "Sam Okafor", "lake"),
                   ("priya_nair", "Priya Nair", "dawn4")]
            .enumerated().map { n, s in
                let id = UUID(uuidString: String(format: "00000000-0000-0000-0000-0000000005%02d", n))!
                DebugSampleAssets.sceneOverrides[id.uuidString] = s.2
                DebugSampleAssets.sceneOverrides["sample/story\(n)"] = s.2
                return SocialStory(id: id, author: s.0, authorName: s.1, audience: .everyone, kind: .photo,
                                   media: [PostMedia(kind: .photo, path: "sample/story\(n)", size: 1, width: 3, height: 4)],
                                   date: Date().addingTimeInterval(-600 - Double(n) * 60))
            }
        if page == "story", let current = stories.first {
            for offset in [-1, 1] {
                stories.append(SocialStory(id: UUID(), author: current.author, authorName: current.authorName,
                                           audience: .everyone, kind: .photo, media: current.media,
                                           date: current.date.addingTimeInterval(Double(offset)), viewed: offset < 0))
            }
        }
        debugPage = page
        suggestionReasons = ["leo_marsh": Self.inPeopleLine, "priya_nair": "Trail Crew"]
        tags = ["wasatch", "dawnpatrol", "skitouring"]
        tagCounts = ["wasatch": 1204]
        blockList = SampleBlockList()
        savedLoaded = true
        phase = .ready
    }

    /// `-show NAME -as STATE`: Social shows that state and asks the server and the account for nothing.
    public func applyDebugState(_ state: String, page: String? = nil) {
        usesHomeSample = true
        switch state {
        case "sample": applyDebugSample(page: page); return
        case "offline":
            // What a phone with no connection still has: the posts it saved.
            applyDebugSample(page: page)
            stories = []
            phase = .offline
        case "failed": phase = .failed("Social didn't open. Pull down to try again.")
        case "loading": phase = .loading
        default:
            savedLoaded = true
            phase = .ready
        }
        me = me ?? "maya_c"
        debugPage = page
    }
}

/// Two blocked names in memory, for the sample's Privacy page.
@MainActor
private final class SampleBlockList: BlockList {
    private var blocked = ["sample_one", "sample_two"]
    func names() async throws -> [String] { blocked }
    func block(_ name: String, by account: String) async throws { blocked.append(name) }
    func extendFromMessages(_ name: String, by account: String) async throws {}
    func unblock(_ name: String) async throws { blocked.removeAll { $0 == name } }
}
#endif
