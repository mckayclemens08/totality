import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

@MainActor
@Suite struct SocialSafetyTests {
    let world = FakeSocialWorld()
    let matrix = FakeServer()

    func device(_ name: String) -> SocialModel {
        SocialModel(server: world.person(name), privateRooms: matrix.device(for: name))
    }

    @Test func appRoutesNonPostSocialLinksThroughContentLink() throws {
        // RootView belongs to the app target and supplies Social's openURL environment.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("App/Totality/RootView.swift"), encoding: .utf8)
        let action = try #require(source.components(separatedBy: "private var socialLinkAction:").dropFirst().first)
        #expect(action.prefix(while: { $0 != "}" }).contains("openPublicPostLink(url) ? .handled : routeContentLink(url)"))
        #expect(source.contains("switch ContentLink.resolvedDestination(for: url"))
    }

    /// A post can be in both feeds. Dropping the second one crashed the app.
    @Test func askGetsEachPostOnce() async throws {
        let ana = device("ana"), eli = device("eli")
        await ana.load()
        for number in 1...5 { _ = await ana.publish(.everyone, title: "", body: "Kiln day \(number).") }
        await eli.load()
        _ = await eli.setFollowing(true, "ana")
        await eli.load()
        for limit in [0, 1, 3, 25] {
            let posts = eli.headlinesForAsk(limit: limit, question: "Post Snow is coming this weekend to friends")
            #expect(Set(posts.map(\.id)).count == posts.count && posts.count == min(limit, 5))
        }
    }

    @Test func aPrivateAccountTurnsFollowsIntoRequests() async throws {
        let ana = device("ana"), eli = device("eli")
        await ana.load()
        #expect(await ana.save(SocialSettings(privateAccount: true)))
        await eli.load()
        _ = await eli.setFollowing(true, "ana")
        #expect(try await eli.profile("ana").requested)
        await ana.load()
        #expect(ana.followRequests == ["eli"])
        await ana.answerRequest("eli", approve: true)
        #expect(ana.followRequests.isEmpty)
        #expect(try await eli.profile("ana").iFollow)
    }

    @Test func muteHidesTheirPostsAndTellsNoOne() async throws {
        let ana = device("ana"), eli = device("eli")
        await ana.load()
        _ = await ana.publish(.everyone, title: "", body: "Raku firing this weekend.")
        await eli.load()
        #expect(eli.forYou.count == 1)
        #expect(await eli.setMuted(true, try await eli.profile("ana")))
        #expect(eli.forYou.isEmpty)
        #expect(world.mutes["ana"] == nil, "ana's side records nothing")
    }

    @Test func muteCoversEncryptedPostsAndStoriesToo() async throws {
        // Stories live for a day of real time.
        matrix.clock = Date()
        let ana = device("ana"), eli = device("eli")
        await eli.load(); _ = await eli.setFollowing(true, "ana")
        await ana.load(); _ = await ana.setFollowing(true, "eli")
        #expect(await ana.publish(.friends, title: "", body: "Friends only: the kiln finally works."))
        #expect(await ana.postStory(.friends, kind: .text, text: "Glaze day", background: .accent, attachments: []))
        await eli.load()
        #expect(eli.following.map(\.body) == ["Friends only: the kiln finally works."])
        #expect(eli.stories.map(\.text) == ["Glaze day"])
        let anaProfile = try await eli.profile("ana")
        #expect(await eli.setMuted(true, anaProfile))
        #expect(eli.following.isEmpty && eli.stories.isEmpty)
        await eli.load()
        #expect(eli.following.isEmpty && eli.stories.isEmpty, "a refresh doesn't bring them back")
        #expect(await eli.setMuted(false, anaProfile))
        #expect(eli.following.count == 1 && eli.stories.count == 1)
    }

    @Test func unfollowingTakesTheirPostsAwayAtOnceAndForGood() async throws {
        let ana = device("ana"), eli = device("eli")
        await eli.load(); _ = await eli.setFollowing(true, "ana")
        await ana.load(); _ = await ana.setFollowing(true, "eli")
        #expect(await ana.publish(.friends, title: "", body: "Friends only: the kiln finally works."))
        _ = await ana.publish(.everyone, title: "", body: "Raku firing this weekend.")
        await eli.load()
        #expect(eli.following.count == 2)
        #expect(await eli.setFollowing(false, "ana"))
        #expect(eli.following.isEmpty)
        await eli.load()
        #expect(eli.following.isEmpty, "with no other private room to read, the old Friends post still goes")
    }

    @Test func friendsPostsOfEveryoneYouFollowArrivePastTheFirstPage() async throws {
        let eli = device("eli")
        for n in 0..<430 { world.lock.withLock { _ = world.follows.insert(["eli", String(format: "person%03d", n)]) } }
        await eli.load()
        #expect(eli.followingSet.count == 430)
    }

    @Test func whatOthersDoOnYourEncryptedPostsIsActivity() async throws {
        let ana = device("ana"), eli = device("eli")
        await eli.load(); _ = await eli.setFollowing(true, "ana")
        await ana.load(); _ = await ana.setFollowing(true, "eli")
        #expect(await ana.publish(.friends, title: "", body: "Friends only: the kiln finally works."))
        await eli.load()
        let post = try #require(eli.following.first)
        await eli.toggleLike(post)
        _ = await eli.comment("Congratulations!", on: post, replyingTo: nil)
        await ana.load()
        let done = ana.privatePosts!.timelines.values.flatMap(\.activity)
        #expect(Set(done.map(\.kind)) == [.like, .comment] && done.allSatisfy { $0.username == "eli" && $0.post == post.id })
        #expect(Set(done.map(\.id)).count == 2)
        let note = SocialNotifications.note(try #require(done.first { $0.kind == .comment }), encrypted: true)
        #expect(note.isPrivate && note.body == "Congratulations!")
        #expect(eli.privatePosts!.timelines.values.flatMap(\.activity).isEmpty, "your own likes and comments aren't news to you")
    }

    @Test func blockingTakesThemOutOfYourFriendsRoom() async throws {
        let ana = device("ana"), eli = device("eli")
        await eli.load(); _ = await eli.setFollowing(true, "ana")
        await ana.load(); _ = await ana.setFollowing(true, "eli")
        #expect(await ana.publish(.friends, title: "", body: "Friends only: the kiln finally works."))
        await eli.load()
        #expect(eli.following.count == 1)
        #expect(await ana.setBlocked(true, try await ana.profile("eli")))
        #expect(await ana.publish(.friends, title: "", body: "After the block."))
        await eli.load()
        #expect(!eli.following.contains { $0.body == "After the block." })
    }

    /// Blocking in Social covers Messages, and the one list can lift it again.
    @Test func aBlockReachesMessagesAndCanBeLifted() async throws {
        final class List: BlockList {
            var blocked: Set<String> = []
            var fails = false
            func names() -> [String] { blocked.sorted() }
            func block(_ name: String, by account: String) throws {
                #expect(account == "ana")
                if fails { throw SocialError.signedOut }
                blocked.insert(name)
            }
            func extendFromMessages(_ name: String, by account: String) {}
            func unblock(_ name: String) { blocked.remove(name) }
        }
        let ana = device("ana"), eli = device("eli")
        await eli.load(); await ana.load()
        let list = List()
        ana.blockList = list
        #expect(await ana.setBlocked(true, try await ana.profile("eli")))
        #expect(list.names() == ["eli"])
        #expect(try await ana.server.blockedPeople().keys.sorted() == ["eli"] && ana.blockedAuthors == ["eli"])
        await ana.blockLifted("eli")
        #expect(ana.blockedAuthors.isEmpty)

        // Messages being out of reach doesn't undo the block, and says so.
        list.fails = true
        #expect(await ana.setBlocked(true, try await ana.profile("eli")))
        #expect(ana.notice != nil && ana.blockedAuthors == ["eli"])
    }

    @Test func aBlockEndsTheFriendshipForGood() async throws {
        let ana = device("ana"), eli = device("eli")
        await eli.load(); _ = await eli.setFollowing(true, "ana")
        await ana.load(); _ = await ana.setFollowing(true, "eli")
        #expect(world.follows == [["ana", "eli"], ["eli", "ana"]])
        let profile = try await ana.profile("eli")
        #expect(await ana.setBlocked(true, profile))
        #expect(world.follows.isEmpty)
        #expect(await ana.setBlocked(false, profile))
        #expect(world.follows.isEmpty, "unblocking doesn't make you friends again")
    }

    @Test func reportingAnEncryptedPostSendsNoPost() async throws {
        let ana = device("ana"), eli = device("eli")
        await eli.load(); _ = await eli.setFollowing(true, "ana")
        await ana.load(); _ = await ana.setFollowing(true, "eli")
        _ = await ana.publish(.friends, title: "", body: "Friends only.")
        await eli.load()
        let post = try #require(eli.following.first)
        #expect(await eli.report("ana", post: post, comment: nil, reason: .spam))
        #expect(world.reports.count == 1)
        #expect(world.reports[0].post == nil, "the moderator never gets an encrypted post's ID")
        #expect(world.reports[0].reason == "Spam")
    }

    @Test func savesArePublicPostsOnly() async throws {
        let ana = device("ana"), eli = device("eli")
        await ana.load()
        _ = await ana.publish(.everyone, title: "Glaze recipes", body: "Celadon, tenmoku, shino.")
        await eli.load()
        let post = try #require(eli.forYou.first)
        await eli.toggleSaved(post)
        #expect(eli.forYou.first?.saved == true)
        await eli.loadSaved()
        #expect(eli.saved.map(\.id) == [post.id])
        await eli.toggleSaved(eli.forYou[0])
        #expect(eli.saved.isEmpty)
    }

    @Test func hiddenLikeCountsReadAsLike() {
        var post = SocialPost(id: UUID(), author: "ana", audience: .everyone, body: "x", date: Date(), likes: 41)
        #expect(LikeText.count(post, hideEverywhere: false) == "41")
        #expect(LikeText.count(post, hideEverywhere: true) == "Like")
        post.likesHidden = true
        post.liked = true
        #expect(LikeText.count(post, hideEverywhere: false) == "Liked")
    }
}

@MainActor
@Suite struct SocialGlanceTests {
    @Test func theTileWaitsThenShowsTheNewest() async {
        let world = FakeSocialWorld()
        let maya = world.person("maya")
        let model = SocialModel(server: world.person("jonah"))
        #expect(model.glance == nil, "nothing claimed before loading")
        await model.load()
        #expect(model.glance == ModuleGlance(lines: ["Nothing new yet"], isQuiet: true))
        _ = try? await maya.publish(title: "Sunrise on Timpanogos", body: "Summit to saddle.", tags: [])
        await model.load()
        #expect(model.glance?.lines == ["@maya: Sunrise on Timpanogos"])
    }

    @Test func homeRefreshUsesTheFeedBeatAndKeepsItsSnapshotOffline() async throws {
        let world = FakeSocialWorld()
        let maya = world.person("maya")
        let server = world.person("jonah")
        var now = ContinuousClock.now
        let model = SocialModel(server: server, feedNow: { now })
        _ = try await maya.publish(title: "Trail conditions", body: "Snow at the pass.", tags: [])
        await model.load()
        let first = try #require(model.forYou.first)
        model.didShow(first)
        _ = try await maya.publish(title: "Trail reopened", body: "The pass is clear.", tags: [])
        await model.refreshForHome()
        #expect(world.feedRequests == 1)
        now = now.advanced(by: AppRefresh.interval(for: .social))
        model.publishingCount = 1
        await model.refreshForHome()
        #expect(world.feedRequests == 1)
        model.publishingCount = 0
        async let one: Void = model.refreshForHome()
        async let two: Void = model.refreshForHome()
        _ = await (one, two)
        #expect(world.feedRequests == 2)
        #expect(model.forYou.map(\.headline) == ["Trail reopened"])
        #expect(world.seen.isEmpty)

        now = now.advanced(by: AppRefresh.interval(for: .social))
        world.offline = true
        let glance = model.glance
        await model.refreshForHome()
        #expect(model.phase == .offline && model.glance == glance)
        world.offline = false
        server.signedIn.name = "riley"
        now = now.advanced(by: AppRefresh.interval(for: .social))
        await model.refreshForHome()
        #expect(model.me == "riley" && model.forYou.contains { $0.id == first.id })
    }
}

@MainActor
@Suite struct SocialLinkTests {
    final class Reader: ContentReceiver, @unchecked Sendable {
        let module = ModuleID.reader
        let kinds: Set<ContentKind> = [.note]
        var notes: [(String, String)] = []
        var copies: [UUID: ContentRef] = [:]
        var fails = false
        func attachable() async throws -> [ContentRef] { [] }
        func current(_ ref: ContentRef) async throws -> ContentRef? {
            if fails { throw CancellationError() }
            return copies[ref.id]
        }
        func receive(noteTitled title: String, body: String) async throws -> ContentRef {
            if fails { throw CancellationError() }
            notes.append((title, body))
            let id = UUID()
            let ref = ContentRef(module: .reader, kind: .note, id: id, keyRef: .crk(objectID: id), preview: .init(title: title))
            copies[id] = ref
            return ref
        }
        func receive(file data: Data, named filename: String) async throws -> ContentRef { throw CancellationError() }
    }

    @Test func aPostBecomesAReaderNoteAndATaskDraft() async throws {
        let world = FakeSocialWorld()
        _ = try await world.person("maya").publish(title: "Kyoto ramen list", body: "Ichiran, Menbaka Fire. #food", tags: ["food"])
        let model = SocialModel(server: world.person("jonah"))
        let reader = Reader()
        model.receiver = reader
        await model.load()
        let post = try #require(model.forYou.first)
        await model.saveToReader(post)
        #expect(reader.notes.first?.0 == "Kyoto ramen list")
        #expect(reader.notes.first?.1.contains("@maya") == true)
        let source = try #require(SharePolicy.link(for: post))
        #expect(reader.notes.first?.1.contains("[Open original post](\(source.absoluteString))") == true)
        let draft = model.taskDraft(post)
        #expect(draft.title == "Kyoto ramen list")
        #expect(draft.source.module == .social && draft.source.itemID == post.id.uuidString)
    }

    final class SlowReader: ContentReceiver, @unchecked Sendable {
        let module = ModuleID.reader
        let kinds: Set<ContentKind> = [.note]
        var notes = 0
        func attachable() async throws -> [ContentRef] { [] }
        func current(_ ref: ContentRef) async throws -> ContentRef? { ref }
        func receive(noteTitled title: String, body: String) async throws -> ContentRef {
            try await Task.sleep(for: .milliseconds(100))
            notes += 1
            return ContentRef(module: .reader, kind: .note, id: UUID(), keyRef: .plain, preview: .init(title: title))
        }
        func receive(file data: Data, named filename: String) async throws -> ContentRef { throw CancellationError() }
    }

    @Test func savingToTheReaderTwiceMakesOneNote() async throws {
        let world = FakeSocialWorld()
        _ = try await world.person("maya").publish(title: "Kyoto ramen list", body: "Ichiran.", tags: [])
        let model = SocialModel(server: world.person("jonah"))
        let reader = Reader()
        model.receiver = reader
        await model.load()
        let post = try #require(model.forYou.first)
        await model.saveToReader(post)
        #expect(model.notice == "Saved to the Reader.")
        #expect(model.isSavedToReader(post))
        await model.saveToReader(post)
        #expect(reader.notes.count == 1)
        #expect(model.notice == "Already saved to the Reader.")
    }

    @Test func twoTapsDuringASaveMakeOneNote() async throws {
        let world = FakeSocialWorld()
        _ = try await world.person("maya").publish(title: "Kyoto ramen list", body: "Ichiran.", tags: [])
        let model = SocialModel(server: world.person("jonah"))
        let reader = SlowReader()
        model.receiver = reader
        await model.load()
        let post = try #require(model.forYou.first)
        async let first = model.saveToReader(post)
        async let second = model.saveToReader(post)
        let results = await [first, second]
        #expect(results.compactMap { $0 }.count == 1)
        #expect(reader.notes == 1)
        #expect(!model.isSavingToReader(post))
    }

    @Test func savedPostsAreRememberedOnThisDevice() async throws {
        let world = FakeSocialWorld()
        _ = try await world.person("maya").publish(title: "Kyoto ramen list", body: "Ichiran.", tags: [])
        let defaults = try #require(UserDefaults(suiteName: "social.test." + UUID().uuidString))
        let model = SocialModel(server: world.person("jonah"), remembered: defaults)
        let reader = Reader()
        model.receiver = reader
        await model.load()
        let post = try #require(model.forYou.first)
        await model.saveToReader(post)
        let later = SocialModel(server: world.person("jonah"), remembered: defaults)
        later.receiver = reader
        await later.load()
        #expect(later.isSavedToReader(post))
        await later.saveToReader(post)
        #expect(reader.notes.count == 1)
    }

    @Test func readerReceiptsSurviveRenameAndRestoreAndAllowASaveAfterTrash() async throws {
        let world = FakeSocialWorld()
        let author = world.person("maya")
        let server = world.person("jonah")
        let id = try await author.publish(title: "Kyoto ramen list", body: "Ichiran.", tags: [])
        let model = SocialModel(server: server)
        let reader = Reader()
        model.receiver = reader
        await model.load()
        let post = try #require(model.forYou.first)
        reader.fails = true
        #expect(await model.saveToReader(post) == nil && !model.isSavedToReader(post))
        reader.fails = false
        let original = try #require(await model.saveToReader(post))
        let renamed = ContentRef(module: .reader, kind: .note, id: original.id, keyRef: original.keyRef,
                                 preview: .init(title: "Japan food notes"))
        reader.copies[original.id] = renamed
        #expect(await model.saveToReader(post) == renamed)
        var opened: ContentRef?
        model.onOpenInReader = { opened = $0 }
        await model.openInReader(original)
        #expect(opened == renamed)
        reader.copies[original.id] = nil
        opened = nil
        await model.openInReader(original)
        #expect(opened == nil)
        reader.copies[original.id] = renamed
        #expect(await model.saveToReader(post) == renamed)
        reader.copies[original.id] = nil
        let replacement = try #require(await model.saveToReader(post))
        #expect(replacement.id != original.id && reader.notes.count == 2)
        try await author.delete(id)
        await model.openInReader(replacement)
        #expect(opened == replacement)
        server.signedIn.name = "riley"
        await model.load()
        #expect(!model.isSavedToReader(post))
    }

    @Test func oldReaderFlagsWithoutAReceiptCanBeSavedAgain() async throws {
        let world = FakeSocialWorld()
        let id = try await world.person("maya").publish(title: "Kyoto ramen list", body: "Ichiran.", tags: [])
        let defaults = try #require(UserDefaults(suiteName: "social.test." + UUID().uuidString))
        defaults.set([id.uuidString], forKey: "social.readerSaves.jonah")
        let model = SocialModel(server: world.person("jonah"), remembered: defaults)
        model.receiver = Reader()
        await model.load()
        let post = try #require(model.forYou.first)
        #expect(!model.isSavedToReader(post))
        #expect(await model.saveToReader(post) != nil)
    }

    @Test func theComposerKeepsItsSourceLocallyUntilDismissed() async throws {
        let world = FakeSocialWorld()
        let model = SocialModel(server: world.person("maya"))
        await model.load()
        let id = UUID()
        let source = ContentRef(module: .hiking, kind: .hike, id: id, keyRef: .crk(objectID: id), preview: .init(title: "North Ridge"))
        let draft = PostDraft(title: "North Ridge", body: "A six kilometre hike.", source: source)
        model.draft = draft
        #expect(model.takeComposerDraft() == draft)
        #expect(model.draft == nil && model.composerSource == source)
        #expect(world.posts.isEmpty)
        model.clearComposerDraft()
        #expect(model.composerSource == nil && world.posts.isEmpty)

        // The original could be gone. Only the snapshot the person reviewed goes to Social.
        model.draft = draft
        let reviewed = try #require(model.takeComposerDraft())
        let published = try #require(await model.submitPost(.everyone, title: reviewed.title, body: reviewed.body, attachments: []))
        #expect(published.title == draft.title && published.body == draft.body)
        #expect(!published.body.contains(id.uuidString) && published.media.isEmpty)
    }

    @Test func aDoubleTapLikesButNeverUnlikes() async throws {
        let world = FakeSocialWorld()
        _ = try await world.person("maya").publish(title: nil, body: "Sourdough attempt #4.", tags: [])
        let model = SocialModel(server: world.person("jonah"))
        await model.load()
        let post = try #require(model.forYou.first)
        await model.like(post)
        await model.like(post)
        #expect(model.forYou[0].liked && model.forYou[0].likes == 1)
        #expect(world.posts[post.id]?.likedBy == ["jonah"])
        await model.toggleLike(model.forYou[0])
        #expect(!model.forYou[0].liked, "the Like button still unlikes")
    }

    @Test func aLinkedPostLoadsWhenItIsNotInAFeed() async throws {
        let world = FakeSocialWorld()
        let id = try await world.person("maya").publish(title: nil, body: "Old post.", tags: [])
        let model = SocialModel(server: world.person("jonah"))
        #expect(model.post(id) == nil)
        await model.fetchPost(id)
        #expect(model.post(id)?.body == "Old post.")
    }

    @Test func aTaskOrListenLinkCannotReopenAnUnavailableCachedPost() async throws {
        let world = FakeSocialWorld()
        let author = world.person("maya")
        let id = try await author.publish(title: "Tide pools", body: "The tide is out.", tags: [])
        let model = SocialModel(server: world.person("jonah"))
        await model.load()
        let post = try #require(model.forYou.first)
        let ref = SocialModel.ref(for: post)
        #expect(model.taskSourceAvailability(id) == .available)
        #expect(await model.openLinkedPost(ref, revision: [], canOpen: { false }) == .unavailable)
        #expect(model.requestedSharedPost == nil)
        world.offline = true
        #expect(await model.openLinkedPost(ref, revision: [], canOpen: { true }) == .unavailable)
        #expect(model.taskSourceAvailability(id) == .available)
        world.offline = false
        try await author.delete(id)
        #expect(await model.openLinkedPost(ref, revision: [], canOpen: { true }) == .missing)
        #expect(model.taskSourceAvailability(id) == .missing)
        #expect(model.requestedSharedPost == nil)
        world.offline = true
        #expect(await model.openLinkedPost(ref, revision: [], canOpen: { true }) == .missing)
    }
}
