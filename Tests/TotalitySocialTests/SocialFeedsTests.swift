import Foundation
import Testing
@testable import TotalitySocial

@MainActor
extension SavedSocialTests {
    @Test func savedPostsOpenOfflineAfterARestart() async throws {
        let (_, open, _, _) = try await samReads()
        let sam = phone("sam")
        await sam.load()
        await sam.toggleSaved(try #require(sam.following.first { $0.id == open }))
        await sam.loadSaved()
        await settle(sam)
        sam.closeSaved()
        world.offline = true
        let again = phone("sam")
        await again.load()
        #expect(again.saved.map(\.id) == [open])
        #expect(again.isSavedOnly(open))
    }

    @Test func newerPostsLightThePillAndATapShowsThem() async throws {
        let (ana, _, _, _) = try await samReads()
        #expect(await ana.publish(.everyone, title: "Second", body: "Later the same day."))
        let model = phone("sam")
        model.readingFeed()
        await model.load()
        #expect(model.newPostsWaiting)
        #expect(model.following.count == 2)
        await model.refresh()
        #expect(!model.newPostsWaiting)
        #expect(model.following.count == 3)
    }

    @Test func savedPublicPostsAreCheckedInOneRequestPerFeed() async throws {
        _ = try await samReads()
        world.batches = true
        let model = phone("sam")
        await model.restoreSaved()
        model.recheckSaved()
        await settle(model)
        // One for Following; For You holds the same post, so it isn't asked twice.
        #expect(world.batchRequests >= 1 && world.batchRequests <= 2)
        #expect(!model.savedOnly.contains(where: { id in model.following.contains { $0.id == id && $0.audience == .everyone } }))
    }

    @Test func aTagPageLeavesForYouAlone() async throws {
        _ = try await samReads()
        let sam = phone("sam")
        await sam.load()
        let before = sam.forYou
        let found = try await sam.tagPosts("Dawn")
        #expect(sam.forYou == before)
        for post in found { #expect(sam.post(post.id) != nil) }
    }
}
