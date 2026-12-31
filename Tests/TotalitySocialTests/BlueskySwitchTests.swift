import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

private actor LateAnswer {
    private var started: CheckedContinuation<Void, Never>?
    private var completion: CheckedContinuation<Void, Never>?

    func hold() async {
        await withCheckedContinuation {
            completion = $0
            started?.resume()
            started = nil
        }
    }

    func waitUntilHeld() async {
        if completion != nil { return }
        await withCheckedContinuation { started = $0 }
    }

    func release() {
        completion?.resume()
        completion = nil
    }
}

private func answered(_ request: URLRequest, _ body: String,
                      headers: [String: String] = [:]) -> (Data, URLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!)
}

/// "Posts from Bluesky" off (EXT-04).
@MainActor
@Suite struct BlueskySwitchTests {
    private func approve(_ model: SocialModel) {
        model.blueskySwitchLoad = { request in
            answered(request, #"{"showBlueskyInForYou":true}"#)
        }
    }

    @Test func switchingOffDuringAFetchLeavesNothingAndStaysOffAfterARestart() async throws {
        let suite = "social.switch." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let world = FakeSocialWorld()
        let model = SocialModel(server: world.person("rowan"), remembered: defaults)
        approve(model)
        let late = LateAnswer()
        model.blueskyClient = BlueskyClient(load: { request in
            await late.hold()
            return answered(request, #"{"feed":[]}"#, headers: ["atproto-content-labelers": "did:plc:ar7c4by46qjdydhdevvrndac"])
        })
        let pending = Task { await model.loadBluesky() }
        await late.waitUntilHeld()
        model.setShowBluesky(false)
        await late.release()
        await pending.value
        #expect(model.blueskyPosts.isEmpty && model.blueskyProblem == nil)

        let restarted = SocialModel(server: world.person("rowan"), remembered: defaults)
        #expect(!restarted.showBluesky && !restarted.blueskyOn)
    }

    @Test func savedOnesStayListedWhileOffWithoutAskingBlueskyAndOnlyForTheirAccount() async throws {
        let world = FakeSocialWorld()
        let owner = UUID()
        let activity = BlueskyActivity(owner: owner, rootKey: try ContentRootKey.generate())
        world.blueskyRows[owner] = [try activity.seal("at://did:plc:abc/app.bsky.feed.post/3kabc", in: .saves)]
        let model = SocialModel(server: world.person("rowan"), blueskyActivity: { _ in activity })
        model.me = "rowan"
        model.showBluesky = false
        model.blueskyClient = BlueskyClient(load: { _ in
            Issue.record("Off means Bluesky is asked nothing")
            throw URLError(.badServerResponse)
        })
        await model.loadSaved()
        #expect(model.savedFromBluesky.map(\.absoluteString) == ["https://bsky.app/profile/did:plc:abc/post/3kabc"])
        #expect(model.saved.isEmpty)

        world.offline = true
        await model.loadSavedBlueskyLinks()
        #expect(model.savedFromBluesky.count == 1, "a failure empties nothing")
        world.offline = false

        let other = BlueskyActivity(owner: UUID(), rootKey: try ContentRootKey.generate())
        let second = SocialModel(server: world.person("wren"), blueskyActivity: { _ in other })
        second.me = "wren"
        second.showBluesky = false
        await second.loadSaved()
        #expect(second.savedFromBluesky.isEmpty)

        model.forgetBlueskyAccount()
        #expect(model.savedFromBluesky.isEmpty)
    }
}
