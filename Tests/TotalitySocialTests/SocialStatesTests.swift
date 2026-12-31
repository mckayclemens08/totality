import Foundation
import Testing
@testable import TotalitySocial

/// What the first pictures of Social showed: the states, the sample and reporting.
@MainActor
struct SocialStatesTests {
    private let world = FakeSocialWorld()

    #if DEBUG
    @Test func aDebugStateShowsItselfAndAsksForNothing() async {
        for (state, phase) in [("empty", SocialModel.Phase.ready), ("offline", .offline), ("loading", .loading),
                               ("failed", .failed("Social didn't open. Pull down to try again."))] {
            let model = SocialModel(server: world.person("maya"))
            model.applyDebugState(state)
            await model.load()
            await model.loadSaved()
            #expect(model.phase == phase, "\(state)")
            if state != "offline" { #expect(model.forYou.isEmpty && model.following.isEmpty, "\(state)") }
        }
    }

    @Test func offlineStillHasWhatWasSaved() {
        let model = SocialModel(server: world.person("maya"))
        model.applyDebugState("offline")
        #expect(!model.saved.isEmpty)
        #expect(!model.forYou.isEmpty)
    }

    @Test func theSampleHasFacesInARingRowAndSaysWhySomeoneIsSuggested() async {
        let model = SocialModel(server: world.person("maya"))
        model.applyDebugState("sample")
        #expect(model.storyRings.map(\.name).prefix(2) == ["Ana Reyes", "Dana Whitfield"])
        #expect(model.suggestionReasons["leo_marsh"] == SocialModel.inPeopleLine)
        #expect(await model.tagCount("wasatch") == 1204)
        #expect((try? await model.blockList?.names().count) == 2)
    }
    #endif

    @Test func youCanBlockSomeoneElseAfterAReportButNotYourselfOrABlueskyAccount() async {
        let model = SocialModel(server: world.person("maya"))
        _ = world.person("jonah")
        await model.load()
        #expect(model.canBlock("jonah"))
        #expect(!model.canBlock("Maya"))
        #expect(!model.canBlock("someone.bsky.social"))
    }
}
