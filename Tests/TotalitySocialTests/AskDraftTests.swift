import Foundation
import Testing
@testable import TotalitySocial

/// DO-07: what Ask drafts waits in Social's own composer and reply field. Nothing is posted.
@MainActor
@Suite struct AskDraftTests {
    @Test func aDraftOpensTheComposerOrTheReplyField() {
        let matrix = FakeServer()
        let world = FakeSocialWorld()
        let model = SocialModel(server: world.person("maya"), privateRooms: matrix.device(for: "maya"))
        model.composeForAsk("Sunrise hike Saturday", audience: .everyone)
        #expect(model.homeRequest == .compose && model.askPost?.text == "Sunrise hike Saturday")
        let post = UUID()
        model.replyForAsk("Count me in", to: post)
        #expect(model.homeRequest == .post(post) && model.askReply?.post == post && model.askReply?.text == "Count me in")
    }
}
