import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

/// GAP-58: editing a post's words.
@MainActor
@Suite struct SocialEditTests {
    let world = FakeSocialWorld()
    let matrix = FakeServer()

    func device(_ name: String) -> SocialModel {
        SocialModel(server: world.person(name), privateRooms: matrix.device(for: name))
    }

    private func friends() async -> (SocialModel, SocialModel) {
        let maya = device("maya"), jonah = device("jonah")
        for (a, b) in [(jonah, "maya"), (maya, "jonah")] { await a.load(); _ = await a.setFollowing(true, b) }
        await maya.load()
        return (maya, jonah)
    }

    @Test func aFriendsEditStaysInItsRoomAndKeepsItsAudience() async throws {
        let (maya, jonah) = await friends()
        #expect(await maya.publish(.friends, title: "", body: "Key is under the fern."))
        await jonah.load()
        let post = try #require(maya.following.first { $0.audience == .friends })
        #expect(!jonah.canEdit(post), "only the author")
        #expect(await maya.edit(post, title: "", body: "Key is under the pot."))
        await jonah.load()
        let seen = try #require(jonah.following.first { $0.id == post.id })
        #expect(seen.body == "Key is under the pot.")
        #expect(seen.edited && seen.audience == .friends && seen.room == post.room)
        #expect(await jonah.versions(of: seen)?.map(\.body) == ["Key is under the fern."])
        #expect(world.lock.withLock { world.posts.isEmpty }, "no readable copy on the server")
    }

    @Test func someoneElsesEditInTheRoomIsIgnored() async throws {
        let (maya, jonah) = await friends()
        #expect(await maya.publish(.friends, title: "", body: "Mine."))
        await jonah.load()
        let post = try #require(jonah.following.first { $0.audience == .friends })
        let rooms = matrix.device(for: "jonah")
        try await rooms.post(RoomMessage.edit(post: post.id, title: nil, body: "Not yours.", tags: []).encoded, to: try #require(post.room))
        await jonah.load()
        #expect(jonah.following.first { $0.id == post.id }?.body == "Mine.")
    }

    @Test func aPublicPostCannotBeEditedUntilTheServerKeepsVersions() async throws {
        let (maya, _) = await friends()
        #expect(await maya.publish(.everyone, title: "", body: "Frost."))
        await maya.load()
        let post = try #require((maya.following + maya.forYou).first { $0.body == "Frost." })
        await maya.checkEditing(post)
        #expect(!maya.canEdit(post))
        #expect(!(await maya.edit(post, title: "", body: "Changed.")))
        #expect(maya.notice != nil)
    }
}
