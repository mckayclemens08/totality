#if DEBUG
import Foundation
import SwiftUI
import UserNotifications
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
        if ["profile", "profile-me", "follows", "m-profile", "m-follow"].contains(page ?? "") {
            me = "mckayclemens"
        }
        for (handle, name, bio) in [("ana_reyes", "Ana Reyes", "Trail notes and early mornings."),
                                   (me ?? "maya_c", "McKay Clemens", "Building Totality. Mostly outside.")] {
            let mine = handle == me
            sampleProfiles[handle] = SocialProfile(username: handle, displayName: name, bio: bio, posts: 6,
                followers: 214, following: 96, iFollow: !mine, followsMe: !mine)
            samplePosts[handle] = ["dawn1", "lake1", "dusk1", "pine1", "night1", "storm1"].enumerated().map { i, scene in
                post((mine ? 30 : 20) + i, handle, name, ["Sunrise at the pass", "Morning lake", "Last light",
                     "Into the pines", "Moonrise", "Snow coming"][i], scene, minutes: Double(i + 1) * 60)
            }
        }
        samplePeople = [
            SocialPerson(username: "dana_w", displayName: "Dana Whitfield", iFollow: true, followsMe: true),
            SocialPerson(username: "sam_okafor", displayName: "Sam Okafor", followsMe: true),
            SocialPerson(username: "priya_nair", displayName: "Priya Nair", iFollow: true, followsMe: true),
            SocialPerson(username: "river_guide", displayName: "@river_guide", followsMe: true, requested: true)
        ]
        if page == "article" || page == "mail" {
            var article = post(45, "ana_reyes", "Ana Reyes",
                "The first real storm of the year does not arrive so much as settle. By noon the ridge is gone and the lots are full.\n\nWhat follows is what we carry, and why each thing earned its place.",
                "storm4", minutes: 60)
            article.title = "Winter on the Wasatch front"
            article.articleSubtitle = ""
            article.groupName = "Trail Crew"
            forYou = [article]
            if page == "mail" { sampleSubscriptions.insert(article.author) }
        }
        if me == "mckayclemens" { photos["mckayclemens"] = Self.sampleOwnFace() }
        sampleRequests = ["priya_nair": UUID()]
        seedSampleRelationships(following: page == "article" ? ["dana_w", "priya_nair"] : ["dana_w", "ana_reyes", "priya_nair"])
        onEditProfile = { [weak self] in self?.notice = "Edit profile" }
        onShareProfile = { [weak self] in self?.notice = "Share profile" }
        onMessage = { [weak self] _ in self?.notice = "Message" }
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

extension SocialModel {
    public static func isolatedSample(_ state: String, page: String?) -> SocialModel {
        let server = RestSocialServer(base: URL(string: "https://social.invalid")!, publishableKey: "",
                                      token: { throw SocialError.signedOut }, username: { nil })
        let model = SocialModel(server: server)
        model.applyDebugState(state, page: page)
        return model
    }

    func sampleName(_ username: String) -> String? {
        sampleProfiles[username]?.name ?? samplePeople.first { $0.username == username }?.name
    }

    /// The mockup's own face has no art file, so the sample draws it.
    static func sampleOwnFace() -> Data? {
        #if canImport(UIKit)
        let skin = Color(red: 0.95, green: 0.78, blue: 0.65)
        let face = ZStack {
            Color(red: 0.83, green: 0.87, blue: 0.93)
            Ellipse().fill(Color(red: 0.29, green: 0.40, blue: 0.58)).frame(width: 76, height: 52).offset(y: 46)
            Rectangle().fill(skin).frame(width: 16, height: 18).offset(y: 14)
            Ellipse().fill(Color(red: 0.71, green: 0.45, blue: 0.23)).frame(width: 42, height: 46).offset(y: -15)
            Ellipse().fill(skin).frame(width: 38, height: 44).offset(y: -8)
        }
        .frame(width: 100, height: 100)
        let renderer = ImageRenderer(content: face)
        renderer.scale = 3
        return renderer.uiImage?.pngData()
        #else
        return nil
        #endif
    }

    public func sampleArticleMail() throws -> [ArticleInboxItem] {
        guard usesHomeSample else { return [] }
        return try forYou.filter { $0.isArticle && sampleSubscriptions.contains($0.author) }.map { post in
            let fields = ["id": post.id.uuidString, "handle": post.author, "title": post.headline,
                          "subtitle": post.articleSubtitle ?? "", "excerpt": post.body,
                          "publishedAt": ISO8601DateFormatter().string(from: post.date), "groupName": post.groupName ?? ""]
            return try JSONDecoder().decode(ArticleInboxItem.self, from: JSONEncoder().encode(fields))
        }
    }

    func sampleLog() -> ActivityLog {
        if let requestLog { return requestLog }
        let log = ActivityLog(directory: nil)
        let owner = "sample"
        accountID = owner
        log.activate(owner: owner)
        requestLog = log
        if let id = sampleRequests["priya_nair"], let post = following.first {
            let now = Date()
            let like = SocialActivity(kind: .like, id: UUID(), username: "ana_reyes", displayName: "Ana and 3 others",
                                      post: post.id, postSnippet: "Sunrise at the pass", date: now.addingTimeInterval(-720))
            let request = SocialActivity(kind: .request, id: id, username: "priya_nair", displayName: "Priya", date: now.addingTimeInterval(-86400))
            log.record([SocialNotifications.note(like), SocialNotifications.note(request)], owner: owner)
            log.recordDelivered(id: "mention", title: "Sam mentioned you in gear", body: "Can you bring the stove?",
                                target: .init(module: .messages, kind: "room", item: "sample"), kind: "mention", date: now.addingTimeInterval(-2400), person: "sam_okafor")
        }
        return log
    }
}

/// A local request passes through the same category, payload decoder and handler as iOS.
/// No notification centre, persistent cursor or account session is involved.
public struct SocialDebugAlerts: View {
    let model: SocialModel
    let page: String
    let close: () -> Void
    @State private var expanded: Bool
    private let log: ActivityLog

    public init(model: SocialModel, page: String, close: @escaping () -> Void) {
        self.model = model
        self.page = page
        self.close = close
        log = model.sampleLog()
        _expanded = State(initialValue: page == "m-ntf2")
    }

    public var body: some View {
        if page == "activity" {
            ActivityView(backTitle: "Back", localLog: log, localAction: { target, action in
                await SocialNotifications.respond(action, target: target, model: model, owner: log.owner)
            }, onOpen: { entry in
                if entry.module == .social { Task { _ = await model.open(entry.target, request: UUID()) } }
                close()
            }, onClose: close)
        } else {
            ZStack {
                Backdrop().ignoresSafeArea()
                VStack(spacing: Space.s3) {
                    Text("Friday, December 25").font(Typeface.headline)
                    Text("9:41").font(Typeface.heroNumber)
                    Spacer()
                    if let entry = log.entries.first(where: { $0.target.kind == "request" }) {
                        let category = NotificationHub.category([.approve])
                        let request = AlertRequest.make(id: entry.id, title: entry.title, from: "Social", body: "",
                            thread: "people", target: entry.target.owned(by: log.owner), category: category.identifier, at: nil)
                        if expanded {
                            VStack(spacing: 0) {
                                ForEach(category.actions, id: \.identifier) { button in
                                    Button(button.title, systemImage: button.identifier == NotificationAction.approve.identifier ? "checkmark" : "xmark") {
                                        guard let target = NotificationTarget(userInfo: request.content.userInfo),
                                              let action = NotificationAction(identifier: button.identifier) else { return }
                                        Task { await SocialNotifications.respond(action, target: target, model: model, owner: log.owner) }
                                    }
                                }
                            }.buttonStyle(PostMenuButton()).labelStyle(PostMenuLabel())
                                .frame(width: Metric.headerButton * 6).neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
                        } else {
                            Text("Social · Ana and 3 others liked your post").itemCard()
                            Button { expanded = true } label: {
                                VStack(alignment: .leading) {
                                    Text("Social · " + request.content.title).font(Typeface.headline)
                                    Text("Hold to approve").font(Typeface.caption)
                                }.frame(maxWidth: .infinity, alignment: .leading).itemCard()
                            }.onLongPressGesture { expanded = true }
                        }
                    }
                    Spacer()
                    HeaderPill("Close", action: close)
                }.padding(Space.s4)
            }.foregroundStyle(Theme.current.textPrimary.color)
        }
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
