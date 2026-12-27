import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

@Suite("Stage 1 social alerts")
struct Stage1AlertsTests {
    @Test("SocialNotifications attaches comment ID on comment and reply alerts (alerts-check cause 6)")
    @MainActor
    func socialCommentID() {
        let postID = UUID()
        let commentID = UUID()
        let item = SocialActivity(
            kind: .comment, id: commentID, username: "alice", displayName: "Alice",
            post: postID, postSnippet: "Nice shot", snippet: "Thanks!", date: Date()
        )
        let alert = SocialNotifications.note(item)
        #expect(alert.target.item == postID.uuidString)
        #expect(alert.target.comment == commentID.uuidString)
    }

    @Test("SocialNotifications.prepareToOpen wires requestedComment and requestedFollowRequest (Codex #9)")
    @MainActor
    func prepareToOpenSetsExactSelection() {
        let world = FakeSocialWorld()
        let model = SocialModel(server: world.person("maya"))
        let source = SocialNotifications(model: model, owner: "u1")
        let postID = UUID()
        let commentID = UUID()
        source.prepareToOpen(NotificationTarget(module: .social, kind: "post", item: postID.uuidString, comment: commentID.uuidString))
        #expect(model.requestedPost == postID)
        #expect(model.requestedComment == commentID)

        source.prepareToOpen(NotificationTarget(module: .social, kind: "request", item: "alice"))
        #expect(model.requestedFollowRequest == "alice")
        #expect(model.homeRequest == .followRequests)
    }

    @Test("SocialModel.open accepts producer 'request' spelling and shared 'room' targets via AlertRouter")
    @MainActor
    func alertRouterAcceptsRequestAndRoom() async {
        let world = FakeSocialWorld()
        let model = SocialModel(server: world.person("maya"))
        var sharedRooms: Set<String> = []
        model.sharedRoomLookup = { sharedRooms.contains($0) }
        let router = AlertRouter()
        router.activate(owner: "u1")
        router.register(model)

        router.request(NotificationTarget(module: .social, kind: "request", item: "alice", owner: "u1"))
        #expect(await router.resolveNow() == .notHere)
        #expect(model.requestedFollowRequest == nil)

        router.request(NotificationTarget(module: .social, kind: "room", item: "!feed:test", owner: "u1"))
        #expect(await router.resolveNow() == .notHere)
        #expect(model.requestedSharedRoom == nil)
        sharedRooms.insert("!feed:test")
        await router.retry(module: .social)
        #expect(model.requestedSharedRoom == "!feed:test")
    }
}
