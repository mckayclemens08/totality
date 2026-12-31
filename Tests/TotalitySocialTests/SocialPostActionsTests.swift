import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

@MainActor
struct SocialPostActionsTests {
    @Test func preloadStaysOffInLowDataModeAndFollowsTheSwitch() {
        #expect(VideoPreload.allowed(expensive: false, constrained: false, onMobileData: false))
        #expect(VideoPreload.allowed(expensive: true, constrained: false, onMobileData: true))
        #expect(!VideoPreload.allowed(expensive: true, constrained: false, onMobileData: false))
        #expect(!VideoPreload.allowed(expensive: false, constrained: true, onMobileData: true))
    }

    @Test func preloadTakesTheNextVideoOnly() {
        func post(_ video: String?) -> SocialPost {
            SocialPost(id: UUID(), author: "a", audience: .everyone, body: "", date: Date(),
                       media: video.map { [PostMedia(kind: .video, path: $0, size: 1)] } ?? [])
        }
        let posts = [post("first"), post(nil), post("third")]
        #expect(VideoPreload.next(after: posts[0].id, in: posts)?.path == "third")
        #expect(VideoPreload.next(after: posts[2].id, in: posts) == nil)
    }

    @Test func encryptedIsSaidOnlyForAPostInItsRoom() {
        func post(_ room: String?) -> SocialPost {
            SocialPost(id: UUID(), author: "a", audience: .friends, body: "", date: Date(), room: room)
        }
        #expect(post(nil).audienceChip == "Friends")
        #expect(post("!room").audienceChip == "Friends · encrypted")
    }

    @Test func eachNarrowerChoiceNamesWhoIsLeftOut() {
        #expect(Reach.anyone.cannotComment == nil && Reach.anyone.cannotMessage == nil)
        for reach in [Reach.followers, .friends, .noOne] { #expect(reach.cannotComment != nil) }
        #expect(Reach.friends.cannotMessage?.contains("Followers who aren't friends") == true)
    }

    @Test func aCommentIsDeletedOnlyByItsAuthorOrThePostOwner() async throws {
        let world = FakeSocialWorld()
        let owner = SocialModel(server: world.person("maya"))
        let other = SocialModel(server: world.person("jonah"))
        let stranger = SocialModel(server: world.person("priya"))
        for model in [owner, other, stranger] { await model.load() }
        #expect(await owner.publish(.everyone, title: "", body: "Hello"))
        let post = try #require(owner.forYou.first ?? owner.following.first)
        #expect(await other.comment("Hi", on: post, replyingTo: nil))
        let list = try await owner.comments(on: post)
        let comment = try #require(list.first)

        #expect(!stranger.canDelete(comment, on: post))
        #expect(await stranger.deleteComment(comment, on: post, from: list) == nil)
        #expect(other.canDelete(comment, on: post))
        #expect(await owner.deleteComment(comment, on: post, from: list) == [])
        #expect(try await owner.comments(on: post).isEmpty)
    }
}

@MainActor
struct SocialNotInterestedTests {
    @Test func notInterestedCanBeTakenBackAndIsOtherwiseSent() async throws {
        let world = FakeSocialWorld()
        let writer = SocialModel(server: world.person("maya"))
        let reader = SocialModel(server: world.person("jonah"))
        await writer.load()
        #expect(await writer.publish(.everyone, title: "", body: "Hello"))
        await reader.load()
        let post = try #require(reader.forYou.first)

        await reader.notInterested(post)
        #expect(reader.forYou.isEmpty)
        reader.undoNotInterested()
        #expect(reader.forYou.map(\.id) == [post.id])
        #expect(world.seen["jonah", default: []].isEmpty, "Undone, so the server was never told.")

        await reader.notInterested(post)
        await reader.commitNotInterested()
        #expect(world.seen["jonah", default: []] == [post.id])
        #expect(reader.setAside == nil)
    }
}

@MainActor
struct PostInteractionTests {
    @Test func undoDeletionKeepsTheOriginalPostAndComments() async throws {
        let world = FakeSocialWorld()
        let model = SocialModel(server: world.person("maya"))
        await model.load()
        let post = try #require(await model.submitPost(.everyone, title: "", body: "Sunrise", attachments: []))
        #expect(await model.comment("At the pass", on: post, replyingTo: nil))
        model.offerUndo(post, deleting: true)
        let held = try #require(model.postUndo)
        #expect(world.posts[post.id] != nil)
        await model.finishPostUndo(held.token, undo: true)
        #expect(try await model.comments(on: post).map(\.body) == ["At the pass"])
        model.offerUndo(post, deleting: true)
        let next = try #require(model.postUndo)
        await model.finishPostUndo(held.token, undo: false)
        #expect(world.posts[post.id] != nil)
        await model.finishPostUndo(next.token, undo: false)
        #expect(world.posts[post.id] == nil)
        #expect(model.postForDetail(post.id) == nil)
    }

    @Test func undoPublishingRetractsOnlyTheChosenPost() async throws {
        let world = FakeSocialWorld()
        let model = SocialModel(server: world.person("maya"))
        await model.load()
        let first = try #require(await model.submitPost(.everyone, title: "", body: "First", attachments: []))
        let second = try #require(await model.submitPost(.everyone, title: "", body: "Second", attachments: []))
        model.offerUndo(first, deleting: false)
        let expiry = try #require(model.postUndo)
        await model.finishPostUndo(expiry.token, undo: false)
        model.offerUndo(second, deleting: false)
        let undo = try #require(model.postUndo)
        await model.finishPostUndo(undo.token, undo: true)
        #expect(world.posts[first.id] != nil)
        #expect(world.posts[second.id] == nil)
        #expect(model.postUndo == nil)
    }

    @Test func switchingAccountsClearsPendingActionsAndDrafts() async throws {
        let world = FakeSocialWorld()
        let model = SocialModel(server: world.person("maya"))
        await model.load()
        let mine = try #require(await model.submitPost(.everyone, title: "", body: "First", attachments: []))
        model.offerUndo(mine, deleting: true)
        let pending = try #require(model.postUndo)
        model.interruptedPost = ("Title", "Caption", .friends, [])
        model.forgetAccount()
        await model.finishPostUndo(pending.token, undo: false)
        #expect(world.posts[mine.id] != nil)
        #expect(model.interruptedPost == nil)
        #expect(model.postUndo == nil)
    }

    @Test func holdAndMoreKeepTheSameOrderWhenActionsAreUnavailable() {
        #expect(PostMoreMenu.actions(photos: true, reader: true, tasks: true) == [.save, .photos, .reader, .tasks, .remind])
        #expect(PostMoreMenu.actions(photos: false, reader: true, tasks: true) == [.save, .reader, .tasks, .remind])
        #expect(PostMoreMenu.actions(photos: false, reader: false, tasks: false) == [.save, .remind])
        #expect(Audience.allCases.map(\.composerName) == ["Everyone", "Friends", "Close friends"])
    }

    @Test func storyPreloadFollowsPlaybackAcrossAuthorsAndStopsAtTheEnd() {
        func story(_ author: String, seen: Bool = false) -> SocialStory {
            SocialStory(id: UUID(), author: author, audience: .everyone, kind: .text, text: "Morning", date: Date(), viewed: seen)
        }
        let rings = [StoryRing(author: "maya", name: "Maya", stories: [story("maya"), story("maya")]),
                     StoryRing(author: "sam", name: "Sam", stories: [story("sam", seen: true), story("sam")])]
        let same = StoryViewer.nextPosition(in: rings, ring: 0, index: 0)
        #expect(same?.ring == 0 && same?.index == 1)
        let next = StoryViewer.nextPosition(in: rings, ring: 0, index: 1)
        #expect(next?.ring == 1 && next?.index == 1)
        #expect(StoryViewer.nextPosition(in: rings, ring: 1, index: 1) == nil)
        #expect(StoryViewer.nextPosition(in: [], ring: 0, index: 0) == nil)
    }

    @Test func authorCanDeleteTheirOwnCommentOnAnotherPersonsPost() async throws {
        let world = FakeSocialWorld()
        let author = SocialModel(server: world.person("maya"))
        let commenter = SocialModel(server: world.person("sam"))
        await author.load()
        await commenter.load()
        let post = try #require(await author.submitPost(.everyone, title: "", body: "First", attachments: []))
        #expect(await commenter.comment("Hi", on: post, replyingTo: nil))
        let comments = try await commenter.comments(on: post)
        let comment = try #require(comments.first)
        #expect(await commenter.deleteComment(comment, on: post, from: comments) == [])
        #expect(try await author.comments(on: post).isEmpty)
    }

    @Test func postMenuResolvesTheAuthorForMuteAndBlock() async throws {
        let world = FakeSocialWorld()
        let author = SocialModel(server: world.person("maya"))
        let reader = SocialModel(server: world.person("sam"))
        await author.load()
        #expect(await author.publish(.everyone, title: "", body: "Sunrise"))
        await reader.load()
        let post = try #require(reader.forYou.first)
        #expect(await reader.muteAuthor(post.author))
        #expect(reader.mutedAuthors.contains("maya"))
        #expect(reader.forYou.isEmpty)
        #expect(await reader.blockAuthor(post.author))
        #expect(reader.blockedAuthors.contains("maya"))
    }
}

extension PostInteractionTests {
    @Test func changingThePreloadSwitchIsReadOnTheNextRequest() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(VideoPreload.mobileDataEnabled(in: defaults))
        defaults.set(false, forKey: VideoPreload.mobileDataKey)
        #expect(!VideoPreload.mobileDataEnabled(in: defaults))
        defaults.set(true, forKey: VideoPreload.mobileDataKey)
        #expect(VideoPreload.mobileDataEnabled(in: defaults))
    }

    @Test func switchingKindsKeepsTheSelectionAndSendsOnlyTheChosenMedia() {
        let photos = (0..<5).map { Attachment(kind: .photo, data: Data([UInt8($0)])) }
        let video = [Attachment(kind: .video, data: Data([5])), photos[0]]
        let audio = Attachment(kind: .audio, data: Data([6]))
        func selected(_ kind: ComposeView.Kind) -> [TotalitySocial.Attachment] {
            ComposeView.attachments(for: kind, photos: photos, video: video, audio: audio)
        }
        #expect(selected(.photo) == Array(photos.prefix(4)))
        #expect(selected(.text).isEmpty)
        #expect(selected(.video) == video)
        #expect(selected(.audio) == [audio])
        #expect(selected(.photo) == Array(photos.prefix(4)))
    }

    @Test func editedCaptionOpensHistoryWithoutOpeningOrLikingThePost() {
        let post = SocialPost(id: UUID(), author: "maya", audience: .everyone, body: "Sunrise", date: Date(), edited: true)
        var opened = false
        var liked = false
        var history = false
        let caption = EditedWords(post: post, lines: 3, onOpen: { opened = true }, onLike: { liked = true }, onEdited: { history = true })
        caption.onEdited()
        #expect(history && !opened && !liked)
    }

    #if DEBUG
    @Test func postAndStoryRoutesHaveTheApprovedSampleContent() throws {
        let model = SocialModel(server: FakeSocialWorld().person("maya"))
        model.applyDebugSample(page: "post")
        let post = try #require(model.forYou.first)
        #expect(post.edited && post.comments == 14 && post.likes == 128)
        #expect(post.body == "Sunrise at the pass" && !PostDetailView.opensFullScreen(post))
        model.applyDebugSample(page: "m-post")
        #expect(model.debugPage == "m-post")
        #expect(!model.canEdit(post))
        model.applyDebugSample(page: "story")
        let ring = try #require(model.storyRings.first { $0.author == "ana_reyes" })
        #expect(ring.stories.count == 3 && ring.firstUnviewed == 1)
    }
    #endif
}
