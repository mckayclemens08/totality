import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

/// Social's case of the two-user test (definition of done), against stand-ins for Totality's server and the
/// Matrix server. The live run on two iPhones waits for the owner's friend's account.
@MainActor
@Suite struct SocialTwoUserTests {
    let world = FakeSocialWorld()
    let matrix = FakeServer()

    func device(_ name: String) -> SocialModel {
        SocialModel(server: world.person(name), privateRooms: matrix.device(for: name))
    }

    @Test("Signing in as someone else on the same phone shows nothing of the last account's")
    func anotherAccountOnTheSamePhoneSeesNothingOfTheLast() async throws {
        let maya = device("maya"), jonah = device("jonah")
        for (a, b) in [(jonah, "maya"), (maya, "jonah")] { await a.load(); #expect(await a.setFollowing(true, b)) }
        await maya.load()
        #expect(await maya.publish(.friends, title: "", body: "Only for friends: the spare key is under the fern."))
        #expect(await maya.publish(.everyone, title: "Trailhead at dawn", body: "Frost on the boardwalk."))

        // Jonah's phone, one Social model, then Jonah signs out and Priya signs up on it.
        let server = world.person("jonah"), rooms = matrix.device(for: "jonah")
        let phone = SocialModel(server: server, privateRooms: rooms)
        await phone.load()
        #expect(phone.me == "jonah")
        #expect(phone.following.contains { $0.audience == .friends })
        server.signedIn.name = "priya"
        // Messages hasn't connected Priya yet, so Social can't read any private rooms for her.
        rooms.me = "priya"
        rooms.unavailableReason = "Messages is still connecting."
        await phone.load()
        #expect(phone.me == "priya")
        #expect(!phone.following.contains { $0.audience == .friends }, "Jonah's Friends posts never reach Priya")
        #expect(phone.friends.isEmpty && phone.followingSet.isEmpty)
    }

    @Test("The Home tile keeps the last good posts when Matrix hasn't synced its rooms yet")
    func friendsPostsStayWhenARefreshFindsNoRoomsYet() async throws {
        let maya = device("maya"), jonah = device("jonah")
        for (a, b) in [(jonah, "maya"), (maya, "jonah")] { await a.load(); #expect(await a.setFollowing(true, b)) }
        await maya.load()
        #expect(await maya.publish(.friends, title: "", body: "Sunrise from the ridge."))
        await jonah.load()
        #expect(jonah.following.count == 1)
        // The phone's Matrix connection restarts: it has no rooms for a moment.
        let saved = matrix.rooms
        matrix.rooms = [:]
        await jonah.load()
        #expect(jonah.following.count == 1, "an empty room list is not an empty feed")
        #expect(jonah.phase == .ready)
        matrix.rooms = saved
        await jonah.load()
        #expect(jonah.following.count == 1)
    }

    @Test("The Friends pill leaves public posts to Following (SOC-19)")
    func theFriendsPillShowsOnlyWhatFriendsShared() async throws {
        let maya = device("maya"), jonah = device("jonah")
        for (a, b) in [(jonah, "maya"), (maya, "jonah")] { await a.load(); #expect(await a.setFollowing(true, b)) }
        await maya.load()
        #expect(await maya.publish(.friends, title: "", body: "The spare key is under the fern."))
        #expect(await maya.publish(.everyone, title: "Trailhead at dawn", body: "Frost on the boardwalk."))
        await jonah.load()
        #expect(jonah.followingPosts(friendsOnly: true).map(\.body) == ["The spare key is under the fern."])
        #expect(Set(jonah.followingPosts(friendsOnly: false).map(\.body))
            == ["The spare key is under the fern.", "Frost on the boardwalk."])
    }

    @Test func friendsPostsReachOnlyFriends() async throws {
        let maya = device("maya"), jonah = device("jonah"), priya = device("priya")
        // Jonah and Maya follow each other; Priya follows Maya but Maya doesn't follow back.
        for (a, b) in [(jonah, "maya"), (maya, "jonah"), (priya, "maya")] { await a.load(); #expect(await a.setFollowing(true, b)) }
        await maya.load()
        #expect(await maya.publish(.friends, title: "", body: "Out the door at 4:30. Worth it for the saddle."))
        #expect(world.posts.isEmpty, "a Friends post is never on Totality's server")

        await jonah.load()
        #expect(jonah.following.map(\.body) == ["Out the door at 4:30. Worth it for the saddle."])
        #expect(jonah.following.first?.audience == .friends)
        await priya.load()
        #expect(priya.following.isEmpty, "a follower who isn't followed back isn't a friend")

        // Jonah likes and comments; Maya sees both.
        let post = try #require(jonah.following.first)
        await jonah.toggleLike(post)
        #expect(await jonah.comment("Saddle at first light is the best.", on: post, replyingTo: nil))
        await maya.load()
        let seen = try #require(maya.following.first)
        #expect(seen.likes == 1 && seen.comments == 1)
        #expect(try await maya.comments(on: seen).map(\.author) == ["jonah"])
    }

    @Test func encryptedArticleOnlyReachesFriendsAndCanBeEdited() async throws {
        let maya = device("maya"), jonah = device("jonah"), priya = device("priya")
        for (device, name) in [(jonah, "maya"), (maya, "jonah"), (priya, "maya")] {
            await device.load()
            #expect(await device.setFollowing(true, name))
        }
        await maya.load()
        var draft = ArticleDraft()
        draft.subtitle = "Friends-only notes"
        draft.tags = "writing, outdoors"
        let id = try await maya.publishArticle(.init(title: "Morning light", markdown: "Only friends can read this.",
                                                      draft: draft, audience: .friends))
        #expect(world.posts.isEmpty)
        await jonah.load()
        await priya.load()
        #expect(jonah.post(id)?.isArticle == true)
        #expect(jonah.post(id)?.articleSubtitle == "Friends-only notes")
        #expect(priya.post(id) == nil)

        draft.publicationID = id
        draft.audience = .friends
        let revised = try await maya.publishArticle(.init(title: "Morning light", markdown: "Revised text.",
                                                           draft: draft, audience: .friends))
        #expect(revised == id)
        await jonah.load()
        #expect(jonah.post(id)?.body == "Revised text.")
        #expect(jonah.post(id)?.edited == true)
        try await maya.unpublishArticle(id, audience: .friends)
        await jonah.load()
        #expect(jonah.post(id) == nil)
    }

    @Test func anArticleFromAGroupShowsWhoWroteItAndStopsWithTheList() async throws {
        let maya = device("maya"), jonah = device("jonah"), page = UUID()
        world.groupPages[page] = (name: "Trail Crew", publishers: ["maya"])
        await jonah.load()
        #expect(await jonah.setFollowing(true, "maya"))
        await maya.load()
        var draft = ArticleDraft()
        draft.subtitle = "What we packed and what we left"
        draft.group = ArticleGroup(page: page, name: "Trail Crew")
        func article(_ body: String, _ draft: ArticleDraft, _ audience: ArticleAudience = .everyone) -> ArticleSubmission {
            ArticleSubmission(title: "Three days in the Uintas", markdown: body, draft: draft, audience: audience)
        }
        let id = try await maya.publishArticle(article("Four of us left the trailhead at first light.", draft))
        await jonah.load()
        let seen = try #require(jonah.post(id))
        #expect(seen.groupName == "Trail Crew" && seen.author == "maya")
        #expect(seen.byline == "Trail Crew, by @maya")

        // Jonah isn't on the list, whatever their phone sends.
        await #expect(throws: ArticleRefusal.notAPublisher) { try await jonah.publishArticle(article("Mine now.", draft)) }
        // A group's article is never for friends.
        await #expect(throws: SocialError.self) { try await maya.publishArticle(article("For friends.", draft, .friends)) }

        // Taken off the list, Maya can't change the one that's up, and it stays up.
        world.groupPages[page]?.publishers = []
        draft.publicationID = id
        await #expect(throws: ArticleRefusal.notAPublisher) { try await maya.publishArticle(article("Changed.", draft)) }
        await jonah.load()
        #expect(jonah.post(id)?.body == "Four of us left the trailhead at first light.")
        // Their own is still theirs to take down.
        try await maya.unpublishArticle(id, audience: .everyone)
        await jonah.load()
        #expect(jonah.post(id) == nil)

        world.offline = true
        draft.publicationID = nil
        await #expect(throws: ArticleRefusal.offline) { try await maya.publishArticle(article("Offline.", draft)) }
    }

    @Test func unfollowingStopsNewFriendsPosts() async throws {
        let maya = device("maya"), jonah = device("jonah")
        await jonah.load(); _ = await jonah.setFollowing(true, "maya")
        await maya.load(); _ = await maya.setFollowing(true, "jonah")
        #expect(await maya.publish(.friends, title: "", body: "First."))
        await jonah.load()
        #expect(jonah.following.count == 1)

        _ = await maya.setFollowing(false, "jonah")
        await maya.load()
        #expect(await maya.publish(.friends, title: "", body: "Second, after unfollowing."))
        await jonah.load()
        #expect(!jonah.following.contains { $0.body == "Second, after unfollowing." })
    }

    @Test func closeFriendsAreAListYouChoose() async throws {
        let maya = device("maya"), jonah = device("jonah"), priya = device("priya")
        for (a, b) in [(jonah, "maya"), (priya, "maya"), (maya, "jonah"), (maya, "priya")] { await a.load(); _ = await a.setFollowing(true, b) }
        await maya.load()
        #expect(await maya.setCloseFriends(["priya"]))
        #expect(await maya.publish(.closeFriends, title: "Kyoto list", body: "Close friends only."))
        await priya.load()
        await jonah.load()
        #expect(priya.following.map(\.title) == ["Kyoto list"])
        #expect(priya.following.first?.audience == .closeFriends)
        #expect(!jonah.following.contains { $0.audience == .closeFriends })
    }

    @Test("A post shared in a chat is a card for a friend and only a placeholder for someone who can't open it")
    func aSharedFriendsPostIsAPlaceholderForANonFriend() async throws {
        let maya = device("maya"), jonah = device("jonah"), priya = device("priya")
        for (a, b) in [(jonah, "maya"), (maya, "jonah"), (priya, "maya")] { await a.load(); #expect(await a.setFollowing(true, b)) }
        await maya.load()
        #expect(await maya.publish(.friends, title: "", body: "The spare key is under the fern."))
        await jonah.load()
        await priya.load()
        let post = try #require(jonah.following.first)
        #expect(jonah.canShare(post), "a friend can share a Friends post")

        // Jonah sends it to a chat: the message holds the id and the author's handle, nothing else.
        let text = SharedContentLink.text(for: SocialModel.ref(for: post), author: post.author)
        #expect(!text.contains("fern") && !text.contains("key"))
        let shared = try #require(SharedContentLink.parse(text))

        // Jonah's phone resolves it to the full card. Priya follows Maya but isn't her friend: placeholder only.
        guard case .card(let card) = await jonah.sharedCard(shared.ref, author: shared.author) else { Issue.record("a friend sees the card"); return }
        #expect(card.text == "The spare key is under the fern.")
        let theirs = await priya.sharedCard(shared.ref, author: shared.author)
        #expect(theirs == .unavailable(author: "maya"))
    }

    @Test("Only the author can share a Close-friends post")
    func closeFriendsPostsAreSharedOnlyByTheirAuthor() async throws {
        let maya = device("maya"), priya = device("priya")
        for (a, b) in [(priya, "maya"), (maya, "priya")] { await a.load(); _ = await a.setFollowing(true, b) }
        await maya.load()
        #expect(await maya.setCloseFriends(["priya"]))
        #expect(await maya.publish(.closeFriends, title: "Kyoto list", body: "Close friends only."))
        await priya.load()
        let mine = try #require(maya.following.first { $0.audience == .closeFriends })
        let theirs = try #require(priya.following.first { $0.audience == .closeFriends })
        #expect(maya.canShare(mine))
        #expect(!priya.canShare(theirs))
    }

    @Test("A public post shared in a chat is a card for anyone, and a missing one a placeholder")
    func aSharedPublicPostIsACardForAnyone() async throws {
        let maya = device("maya"), priya = device("priya")
        await maya.load(); await priya.load()
        #expect(await maya.publish(.everyone, title: "Delicate Arch", body: "Sunrise at 7:12."))
        let id = try #require(world.posts.keys.first)
        let ref = ContentRef(module: .social, kind: .post, id: id, keyRef: .plain, preview: .init(title: "x"))
        guard case .card(let card) = await priya.sharedCard(ref, author: "maya") else { Issue.record("expected a card"); return }
        #expect(card.author == "maya" && card.audience == "Public")
        let gone = ContentRef(module: .social, kind: .post, id: UUID(), keyRef: .plain, preview: .init(title: "x"))
        #expect(await priya.sharedCard(gone, author: "maya") == .unavailable(author: "maya"))
        let wrong = ContentRef(module: .reader, kind: .note, id: id, keyRef: .plain, preview: .init(title: "x"))
        #expect(await priya.sharedCard(wrong, author: nil) == .unavailable(author: nil))
    }

    @Test("A Friends post can be saved, on this phone only, and unsaved")
    func friendsPostsCanBeSaved() async throws {
        let maya = device("maya"), jonah = device("jonah")
        for (a, b) in [(jonah, "maya"), (maya, "jonah")] { await a.load(); _ = await a.setFollowing(true, b) }
        await maya.load()
        #expect(await maya.publish(.friends, title: "", body: "Sourdough number six."))
        await jonah.load()
        let post = try #require(jonah.following.first)
        await jonah.toggleSaved(post)
        #expect(jonah.following.first?.saved == true)
        #expect(world.saves["jonah"]?.isEmpty ?? true, "a Friends save never reaches the server")
        await jonah.loadSaved()
        #expect(jonah.saved.map(\.id) == [post.id])
        await jonah.toggleSaved(try #require(jonah.following.first))
        #expect(jonah.following.first?.saved == false && jonah.saved.isEmpty)
    }

    @Test func aStrangerCannotPutPostsInYourFeed() async throws {
        let maya = device("maya")
        let stranger = matrix.device(for: "stranger")
        let room = try await stranger.create(inviting: ["maya": .viewer])
        try await stranger.post(RoomMessage.timeline(.friends).encoded, to: room)
        try await stranger.post(RoomMessage.post(id: UUID(), title: nil, body: "Buy now", tags: [], date: Date()).encoded, to: room)
        await maya.load()
        #expect(maya.following.isEmpty)
        #expect(matrix.rooms[room]?.joined.contains("maya") == false, "an invite from someone you don't follow stays unanswered")
    }

    @Test func publicPostsAreSharedAndOnlyTheAuthorDeletes() async throws {
        let maya = device("maya"), jonah = device("jonah")
        await maya.load()
        #expect(await maya.publish(.everyone, title: "Every Penguin Classic I read this year", body: "Twenty-two of them. #books"))
        await jonah.load()
        let post = try #require(jonah.forYou.first)
        try await world.person("jonah").delete(post.id)
        #expect(world.posts[post.id] != nil, "user 2 can't delete user 1's post")
        await maya.load()
        await maya.delete(try #require(maya.following.first))
        #expect(world.posts.isEmpty)
    }

    // MARK: Reposts

    @Test("A repost reaches the reposter's followers as 'reposted by', counts, and goes when undone")
    func repostsReachFollowersAndUndo() async throws {
        let maya = device("maya"), jonah = device("jonah"), priya = device("priya")
        // Priya follows Jonah only. Maya posts publicly; Jonah follows Maya.
        await jonah.load(); #expect(await jonah.setFollowing(true, "maya"))
        await priya.load(); #expect(await priya.setFollowing(true, "jonah"))
        await maya.load()
        #expect(await maya.publish(.everyone, title: "Trailhead at dawn", body: "Frost on the boardwalk."))
        await jonah.load()
        let original = try #require(jonah.following.first)
        await jonah.toggleRepost(original)
        #expect(jonah.post(original.id)?.reposted == true)

        await priya.load()
        let seen = try #require(priya.following.first { $0.id == original.id })
        #expect(seen.repostedBy?.handle == "jonah")
        #expect(seen.repostedBy?.line(me: priya.me) == "jonah reposted")
        #expect(seen.reposts == 1 && !seen.reposted)
        // Priya reposts it too, which Maya sees as a count of two, and an own post has no repost button.
        await priya.toggleRepost(seen)
        await maya.load()
        let mine = try #require(maya.following.first)
        #expect(mine.reposts == 2 && mine.repostedBy == nil && !mine.canRepost(by: maya.me))

        // It shows on Jonah's profile, marked, and undo takes it back out of both.
        let profile = try await priya.posts(by: "jonah")
        #expect(profile.first?.repostedBy?.handle == "jonah")
        await jonah.toggleRepost(original)
        await priya.load()
        #expect(priya.following.first { $0.id == original.id }?.repostedBy?.handle == "priya")
        #expect(try await priya.posts(by: "jonah").isEmpty)
    }

    @Test("You can't repost your own post, a private account's post, or the same post twice")
    func repostsAreLimited() async throws {
        let maya = device("maya"), jonah = device("jonah")
        await maya.load()
        #expect(await maya.publish(.everyone, title: "Sourdough", body: "Open crumb at last."))
        let own = try #require(maya.following.first)
        await maya.toggleRepost(own)
        #expect(world.reposts["maya"] == nil)
        await jonah.load()
        let theirs = try #require(jonah.forYou.first)
        await jonah.toggleRepost(theirs)
        await jonah.toggleRepost(theirs) // pressed again: that's the undo
        #expect(world.reposts["jonah"]?[theirs.id] == nil)
        await jonah.toggleRepost(theirs)
        #expect(world.reposts["jonah"]?.count == 1)
        await jonah.toggleRepost(theirs) // undo
        world.settings["maya"] = SocialSettings(privateAccount: true)
        await jonah.toggleRepost(theirs)
        #expect(world.reposts["jonah"]?[theirs.id] == nil, "a private account's post can't be reposted")
        #expect(jonah.post(theirs.id)?.reposted == false)
    }

    @Test("A Friends post can't be reposted")
    func friendsPostsCannotBeReposted() async throws {
        let maya = device("maya"), jonah = device("jonah")
        for (a, b) in [(jonah, "maya"), (maya, "jonah")] { await a.load(); #expect(await a.setFollowing(true, b)) }
        await maya.load()
        #expect(await maya.publish(.friends, title: "Spare key", body: "Under the fern."))
        await jonah.load()
        let private1 = try #require(jonah.following.first { $0.audience == .friends })
        #expect(!private1.canRepost(by: jonah.me))
        await jonah.toggleRepost(private1)
        #expect(world.reposts["jonah"] == nil)
    }

    // MARK: Profiles

    /// The two servers keep separate clocks; this keeps their posts in the order they were made.
    func step() {
        let later = max(world.clock, matrix.clock).addingTimeInterval(60)
        world.clock = later
        matrix.clock = later
    }

    /// Maya posts one of each: Public, then Friends (Jonah), then Close friends (Priya).
    func mayaPostsOneOfEach() async throws -> (maya: SocialModel, jonah: SocialModel, priya: SocialModel, sam: SocialModel) {
        let maya = device("maya"), jonah = device("jonah"), priya = device("priya"), sam = device("sam")
        // Jonah and Priya are Maya's friends; Priya is also a close friend. Sam follows Maya, who doesn't follow back.
        for (a, b) in [(jonah, "maya"), (priya, "maya"), (sam, "maya"), (maya, "jonah"), (maya, "priya")] {
            await a.load(); #expect(await a.setFollowing(true, b))
        }
        await maya.load()
        #expect(await maya.setCloseFriends(["priya"]))
        step(); #expect(await maya.publish(.everyone, title: "Trailhead", body: "Public."))
        step(); #expect(await maya.publish(.friends, title: "Spare key", body: "Friends."))
        step(); #expect(await maya.publish(.closeFriends, title: "Kyoto list", body: "Close friends."))
        return (maya, jonah, priya, sam)
    }

    @Test("Your own profile shows every post you made, newest first, whoever it's for")
    func ownProfileShowsEveryAudience() async throws {
        let (maya, _, _, _) = try await mayaPostsOneOfEach()
        let posts = try await maya.posts(by: "maya")
        #expect(posts.map(\.audience) == [.closeFriends, .friends, .everyone])
        let profile = try await maya.profile("maya")
        #expect(maya.postCount(profile) == 3)
    }

    @Test("Someone else's profile shows only what their rooms let you read, and the count stays public")
    func othersSeeOnlyWhatMembershipAllows() async throws {
        let (_, jonah, priya, sam) = try await mayaPostsOneOfEach()
        #expect(try await jonah.posts(by: "maya").map(\.title) == ["Spare key", "Trailhead"])
        #expect(try await priya.posts(by: "maya").map(\.title) == ["Kyoto list", "Spare key", "Trailhead"])
        #expect(try await sam.posts(by: "maya").map(\.title) == ["Trailhead"], "a follower who isn't a friend sees public only")
        // No viewer's count hints at a post they can't see, and none depends on which rooms they're in.
        for viewer in [jonah, priya, sam] {
            #expect(viewer.postCount(try await viewer.profile("maya")) == 1)
        }
    }

    @Test("A profile reads the rooms itself when the feed couldn't, as when Messages was still connecting")
    func profileReadsRoomsWhenTheFeedCouldNot() async throws {
        let (_, _, _, _) = try await mayaPostsOneOfEach()
        let rooms = matrix.device(for: "maya")
        rooms.unavailableReason = "Messages is still connecting."
        let phone = SocialModel(server: world.person("maya"), privateRooms: rooms)
        await phone.load()
        #expect(!phone.following.contains { $0.audience != .everyone })
        rooms.unavailableReason = nil
        #expect(try await phone.posts(by: "maya").count == 3)
    }

    @Test("Paging a profile keeps public and private posts in date order, each once")
    func pagingMergesBothSourcesByDate() async throws {
        let maya = device("maya"), jonah = device("jonah")
        for (a, b) in [(jonah, "maya"), (maya, "jonah")] { await a.load(); _ = await a.setFollowing(true, b) }
        await maya.load()
        for n in 0..<40 {
            step()
            #expect(await maya.publish(n % 4 == 0 ? .friends : .everyone, title: "", body: "Post \(n)"))
        }
        for viewer in [maya, jonah] {
            var page = try await viewer.posts(by: "maya")
            var all = page
            #expect(viewer.hasMore(after: page))
            while viewer.hasMore(after: page), let oldest = all.last?.date {
                page = try await viewer.posts(by: "maya", before: oldest)
                all += page
            }
            #expect(all.map(\.body) == (0..<40).reversed().map { "Post \($0)" })
        }
    }

    @Test("A Friends photo opens on a friend's phone, and the bucket only ever holds ciphertext")
    func friendsPhotosReachOnlyFriendsAndStaySealed() async throws {
        let maya = device("maya"), jonah = device("jonah"), priya = device("priya")
        for (a, b) in [(jonah, "maya"), (maya, "jonah"), (priya, "maya")] { await a.load(); #expect(await a.setFollowing(true, b)) }
        await maya.load()
        let photo = try Attachment.photo(sampleJPEG(width: 1200, height: 900))
        #expect(await maya.publish(.friends, title: "", body: "The saddle at first light.", attachments: [photo]))
        #expect(world.posts.isEmpty, "a Friends post is never a row on Totality's server")
        #expect(world.files.count == 1 && world.files.values.allSatisfy { $0 != photo.data }, "the bucket holds only the sealed file")

        await jonah.load()
        let seen = try #require(jonah.following.first)
        let item = try #require(seen.photos.first)
        #expect(item.isSealed)
        #expect(try await jonah.mediaData(item) == photo.data, "the key from the encrypted room opens it on a friend's phone")

        await priya.load()
        #expect(priya.following.isEmpty, "a follower who isn't a friend never learns the file's address or key")
        // Even with the address, the bytes are only ciphertext without the key.
        let stored = try await world.person("priya").media(item)
        #expect(stored != photo.data)
    }

    @Test func publicAudioIsReadableByAnyone() async throws {
        let maya = device("maya"), priya = device("priya")
        await maya.load()
        let clip = Attachment(kind: .audio, data: Data(repeating: 3, count: 4000), duration: 40)
        #expect(await maya.publish(.everyone, title: "Kant's first Critique in ten minutes", body: "", attachments: [clip]))
        let id = try #require(world.posts.keys.first)
        await priya.load()
        await priya.fetchPost(id)
        let post = try #require(priya.post(id))
        let audio = try #require(post.audio)
        #expect(!audio.isSealed && audio.duration == 40)
        #expect(try await priya.mediaData(audio) == clip.data)
        // Priya can't remove Maya's file.
        try await world.person("priya").removeMedia([audio])
        #expect(world.files[audio.path] != nil)
    }

    @Test("Several live stories per person, each with its own audience, play in order for the right viewers")
    func severalStoriesWithDifferentAudiencesReachTheRightViewers() async throws {
        matrix.clock = Date()  // stories live a day of real time, so the fake Matrix clock starts now
        let maya = device("maya"), jonah = device("jonah"), priya = device("priya")
        await maya.load(); await jonah.load()
        _ = await maya.setFollowing(true, "jonah"); _ = await jonah.setFollowing(true, "maya")
        await priya.load()
        #expect(await priya.setFollowing(true, "maya"))
        await maya.load()
        let photo = try Attachment.photo(sampleJPEG(width: 400, height: 300))
        #expect(await maya.postStory(.friends, kind: .photo, text: "", background: nil, attachments: [photo]))
        #expect(await maya.postStory(.friends, kind: .text, text: "Second one for friends.", background: nil, attachments: []))
        #expect(await maya.postStory(.everyone, kind: .text, text: "Frost on the boardwalk.", background: .sage, attachments: []))
        #expect(await maya.postStory(.everyone, kind: .text, text: "Another public one.", background: nil, attachments: []))
        #expect(maya.ring(for: "maya")?.stories.count == 4, "your own four all stay live")
        await jonah.load()
        let seenByJonah = try #require(jonah.ring(for: "maya")).stories
        #expect(seenByJonah.count == 4)
        #expect(seenByJonah.map(\.date) == seenByJonah.map(\.date).sorted(), "played oldest first")
        #expect(seenByJonah.allSatisfy { $0.expires == $0.date.addingTimeInterval(24 * 3600) })
        await priya.load()
        let seenByPriya = try #require(priya.ring(for: "maya")).stories
        #expect(seenByPriya.count == 2 && seenByPriya.allSatisfy { $0.audience == .everyone }, "a follower who isn't a friend sees the public ones only")
    }
}

@MainActor
@Suite struct SocialTagRoutingTests {
    let world = FakeSocialWorld()
    let matrix = FakeServer()

    @Test("Tapping #Hegel in a post goes to the Hegel tag, never to a profile")
    func aTappedTagOpensThatTagsPosts() async throws {
        let maya = SocialModel(server: world.person("maya"), privateRooms: matrix.device(for: "maya"))
        await maya.load()
        #expect(await maya.publish(.everyone, title: "", body: "First post #Hegel"))
        let link = try #require(PostTags.linked("First post #Hegel").runs.compactMap(\.link).first)
        let name = try #require(PostTags.tag(from: link), "the link is a tag link, not a profile route")
        maya.feed = .following
        let before = maya.tagRequests
        maya.showTag(name)
        #expect(maya.tag == "hegel" && maya.feed == .forYou)
        #expect(maya.tagRequests == before + 1, "the screen is told to leave the post or profile it was on")
    }
}


extension SocialTwoUserTests {
    @Test func homeSearchUsesLoadedAuthorizedPostsAndDropsStaleResults() async throws {
        let maya = device("maya"), jonah = device("jonah"), priya = device("priya")
        for (viewer, author) in [(jonah, "maya"), (priya, "maya"), (maya, "jonah"), (maya, "priya")] {
            await viewer.load()
            _ = await viewer.setFollowing(true, author)
        }
        await maya.load()
        #expect(await maya.setCloseFriends(["priya"]))
        #expect(await maya.publish(.closeFriends, title: "Kyoto tea list", body: "Try the tea shop by Nishiki Market."))
        #expect(await maya.publish(.everyone, title: "Kyoto tram", body: "Early departure from Arashiyama."))
        await priya.load()
        await jonah.load()
        let searcher = SocialSearcher(model: priya)
        let searchers: [any ModuleSearcher] = [searcher]
        #expect(searchers.onHome(removed: [.social]).isEmpty)
        #expect(try await searcher.search("tram Kyoto").count == 1, "the same post is already in both loaded feeds")
        let snapshot = await UniversalSearch(searchers: searchers).run("Nishiki")
        let privateHit = try #require(snapshot.groups.first?.hits.first)
        let id = try #require(UUID(uuidString: privateHit.itemID))
        let cached = try #require(priya.post(id))
        let room = try #require(cached.room)
        #expect(priya.searchablePost(id) != nil)
        #expect(priya.postForDetail(id) != nil)
        #expect(try await SocialSearcher(model: jonah).search("Nishiki").isEmpty)
        #expect(await maya.publish(.everyone, title: "Nara park", body: "Walking near the museum."))
        #expect(try await searcher.search("Nara").isEmpty, "search never asks the server for new posts")
        let savedRoom = matrix.rooms.removeValue(forKey: room)
        #expect(priya.searchablePost(id) == nil && priya.postForDetail(id) == nil, "local membership is unknown")
        #expect(try await searcher.search("Nishiki").isEmpty)
        matrix.rooms[room] = savedRoom
        #expect(priya.searchablePost(id) != nil)
        #expect(await maya.setCloseFriends([]))
        #expect(priya.post(id) == cached, "the post is still cached before Social reloads")
        #expect(priya.searchablePost(id) == nil)
        #expect(priya.postForDetail(id) == nil)
        #expect(try await searcher.search("Nishiki").isEmpty)
        #expect(snapshot.filtering { hit in
            UUID(uuidString: hit.itemID).flatMap { priya.searchablePost($0) } != nil
        }.groups.isEmpty)
    }
}

extension SocialTwoUserTests {
    @Test func aPrivateRequestNeverGrantsSearchAndRevocationDropsBothLists() async throws {
        let ana = device("ana"), eli = device("eli")
        await ana.load()
        await eli.load()
        #expect(await ana.setFollowing(true, "eli"))
        #expect(await ana.save(SocialSettings(privateAccount: true)))
        #expect(await eli.setFollowing(true, "ana"))
        #expect(!eli.followingSet.contains("ana"))
        #expect(eli.outgoingRequests.contains("ana"))
        let list = FollowList(social: eli, username: "ana", showingFollowers: true)
        await list.reload(query: "eli")
        #expect(list.people.isEmpty && list.restricted)
        #expect(list.profile?.following == 1)
        await ana.answerRequest("eli", approve: true)
        for followers in [true, false] {
            list.showingFollowers = followers
            await list.reload(query: "@eli")
            #expect(list.people.map(\.username) == ["eli"])
        }
        let directory = SocialFollowerDirectory(server: world.person("ana"), username: { "ana" })
        #expect(try await directory.followers(among: ["eli"]) == ["eli"])
        #expect(await ana.removeFollower("eli"))
        for followers in [false, true] {
            list.showingFollowers = followers
            await list.reload(query: "@eli")
            #expect(list.restricted && list.people.isEmpty && list.photos.isEmpty && !list.hasMore)
        }
        #expect(try await directory.followers(matching: "@eli", limit: 10).isEmpty)
    }

    @Test func subscribedMailStopsAtTheFirstTap() async throws {
        let ana = device("ana"), eli = device("eli")
        await ana.load()
        await eli.load()
        #expect(try await eli.articleSubscription("ana") == false)
        #expect(try await eli.articleSubscription("ana", subscribe: true))
        let first = try await ana.publishArticle(.init(title: "Mountain light", markdown: "Snow at dawn.", draft: .init(), audience: .everyone))
        #expect(world.mail["eli"] == [first])
        #expect(try await eli.articleSubscription("ana", subscribe: false) == false)
        _ = try await ana.publishArticle(.init(title: "Last light", markdown: "The descent.", draft: .init(), audience: .everyone))
        #expect(world.mail["eli"] == [first])
        #expect(world.mail["ana"] == nil)
    }
}
