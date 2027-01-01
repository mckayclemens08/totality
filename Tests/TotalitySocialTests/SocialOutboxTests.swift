import Foundation
import Testing
import TotalityCore
@testable import TotalitySocial

/// Likes, comments and posts approved while offline: sealed here, then sent once, to the people chosen.
@MainActor
@Suite(ScratchFolder()) struct SocialOutboxTests {
    let saved = SavedSocialTests()
    var world: FakeSocialWorld { saved.world }

    /// Sam has read Ana's public and Friends posts, closed the app, and is now opening it with no connection.
    func offline() async throws -> (model: SocialModel, rooms: FakeRooms, open: UUID, friends: UUID) {
        world.clock = Date()
        let read = try await saved.samReads()
        let rooms = saved.matrix.device(for: "sam")
        rooms.offline = true
        world.offline = true
        let model = saved.phone("sam", rooms: rooms)
        await model.load()
        return (model, rooms, read.open, read.friends)
    }

    func online(_ rooms: FakeRooms) {
        world.offline = false
        rooms.offline = false
    }

    /// The app closed and opened again.
    func reopened(_ model: SocialModel, _ rooms: FakeRooms) async -> SocialModel {
        await saved.settle(model)
        model.closeSaved()
        let next = saved.phone("sam", rooms: rooms)
        await next.restoreSaved()
        return next
    }

    func roomBodies(_ text: String) -> Int {
        saved.matrix.rooms.values.flatMap(\.events).filter {
            guard case .post(_, _, _, let body) = $0 else { return false }
            return body.contains(text)
        }.count
    }

    @Test func likesAndCommentsOnSavedPostsWaitSealedAndGoOnceTwiceOver() async throws {
        var (model, rooms, open, friends) = try await offline()
        for round in 1...2 {
            if round == 2 { online(rooms); await model.load(); world.offline = true; rooms.offline = true }
            let public_ = try #require(model.post(open)), private_ = try #require(model.post(friends))
            #expect(await model.comment("Public words \(round)", on: public_, replyingTo: nil, mayWait: true))
            #expect(await model.comment("Secret words \(round)", on: private_, replyingTo: nil, mayWait: true))
            await model.toggleLike(private_)
            #expect(model.isWaiting(friends))
            #expect(model.waitingComments(on: open).map(\.body) == ["Public words \(round)"])
            #expect(model.outboxItems.count == 3)
            let files = try FileManager.default.subpathsOfDirectory(atPath: saved.base.path).map { saved.base.appending(path: $0) }
            for data in files.compactMap({ try? Data(contentsOf: $0) }) {
                #expect(data.range(of: Data("words".utf8)) == nil)
            }
            model = await reopened(model, rooms)
            #expect(model.outboxItems.count == 3)
            online(rooms)
            await model.drainWaiting()
            await model.drainWaiting()
            #expect(model.outboxItems.isEmpty)
            #expect(world.posts[open]?.comments.filter { $0.body == "Public words \(round)" }.count == 1)
            #expect(roomBodies("Secret words \(round)") == 1)
        }
    }

    @Test func anAnswerLostOnTheWayIsNeverSentTwice() async throws {
        let (first, rooms, open, friends) = try await offline()
        online(rooms)
        await first.load()
        world.loseReplies = true
        rooms.loseReplies = true
        #expect(await first.comment("Once only", on: try #require(first.post(open)), replyingTo: nil, mayWait: true))
        #expect(await first.comment("Once, privately", on: try #require(first.post(friends)), replyingTo: nil, mayWait: true))
        #expect(await first.submitPost(.everyone, title: "", body: "Posted once", attachments: [], submissionID: UUID(), mayWait: true) == nil,
                "An unclear answer to a post is left for the person to check, as before")
        world.loseReplies = false
        rooms.loseReplies = false
        let model = await reopened(first, rooms)
        await model.drainWaiting()
        #expect(model.outboxItems.isEmpty)
        #expect(world.posts[open]?.comments.filter { $0.body == "Once only" }.count == 1)
        #expect(roomBodies("Once, privately") == 1)
    }

    @Test func aPostKeepsItsAudienceAndGoesOnce() async throws {
        let (first, rooms, _, _) = try await offline()
        let id = UUID()
        let shown = await first.submitPost(.friends, title: "", body: "Friends only words", attachments: [], submissionID: id, mayWait: true)
        #expect(shown?.id == id && first.isWaitingPost(id))
        #expect(first.postForDetail(id)?.audience == .friends)
        #expect(await first.submitPost(.everyone, title: "Morning", body: "For everyone", attachments: [], submissionID: UUID(), mayWait: true) != nil)
        #expect(await first.publish(.everyone, title: "", body: "Not from a press of Post") == false)
        let model = await reopened(first, rooms)
        #expect(model.waitingPosts.count == 2)
        online(rooms)
        await model.drainWaiting()
        await model.drainWaiting()
        #expect(model.outboxItems.isEmpty)
        #expect(roomBodies("Friends only words") == 1)
        #expect(!world.posts.values.contains { $0.post.body == "Friends only words" })
        #expect(world.posts.values.filter { $0.post.body == "For everyone" }.count == 1)
    }

    @Test func whatIsRefusedIsSaidOnceTakenOffAndKeptAsADraft() async throws {
        let (first, rooms, open, friends) = try await offline()
        #expect(await first.comment("Too late", on: try #require(first.post(open)), replyingTo: nil, mayWait: true))
        #expect(await first.comment("Shut out", on: try #require(first.post(friends)), replyingTo: nil, mayWait: true))
        // Ana takes the public post down and removes Sam from the Friends room.
        world.posts[open] = nil
        for room in Array(saved.matrix.rooms.keys) { saved.matrix.rooms[room]!.joined.removeAll { $0 == "sam" } }
        online(rooms)
        await first.drainWaiting()
        #expect(first.outboxItems.isEmpty && first.notice != nil)
        #expect(roomBodies("Shut out") == 0)
        let model = await reopened(first, rooms)
        #expect(await model.takeReturnedComment(open) == "Too late")
        #expect(await model.takeReturnedComment(friends) == "Shut out")
        #expect(await model.takeReturnedComment(open) == nil)
    }

    @Test func anotherAccountSendsNothingAndSigningOutErasesIt() async throws {
        let (first, rooms, open, _) = try await offline()
        #expect(await first.comment("Sam's words", on: try #require(first.post(open)), replyingTo: nil, mayWait: true))
        await saved.settle(first)
        first.closeSaved()
        online(rooms)
        let other = saved.phone("lee", account: "lee-account")
        await other.drainWaiting()
        #expect(other.outboxItems.isEmpty && world.posts[open]?.comments.isEmpty == true)
        #expect(await SocialModel.hasWaiting(in: saved.store("sam-account"), account: "sam-account"))
        let model = saved.phone("sam", rooms: rooms)
        await model.restoreSaved()
        #expect(model.outboxItems.count == 1)
        model.signedOut()
        await model.erasingSaved?.value
        #expect(await !SocialModel.hasWaiting(in: saved.store("sam-account"), account: "sam-account"))
        #expect(model.outboxItems.isEmpty)
    }

    @Test func cancellingKeepsTheWordsAndASecondTapTakesALikeBack() async throws {
        let (model, _, open, _) = try await offline()
        await model.toggleLike(try #require(model.post(open)))
        #expect(model.post(open)?.liked == true)
        await model.toggleLike(try #require(model.post(open)))
        #expect(model.post(open)?.liked == false && model.outboxItems.isEmpty)
        #expect(await model.comment("Keep me", on: try #require(model.post(open)), replyingTo: nil, mayWait: true))
        await model.cancelOutbox(try #require(model.outboxItems.first).id)
        #expect(model.outboxItems.isEmpty)
        #expect(await model.takeReturnedComment(open) == "Keep me")
        #expect(await model.setFollowing(false, "ana") == false)
        #expect(model.outboxItems.isEmpty)
    }

    @Test func aCancelledPostKeepsItsFilesUntilPostedOrThrownAway() async throws {
        var (model, rooms, _, _) = try await offline()
        let clip = Data("recorded sound".utf8), photo = Data("a picture".utf8)
        for round in 1...2 {
            if round == 2 { online(rooms); await model.load(); world.offline = true; rooms.offline = true }
            let audio = UUID(), picture = UUID()
            _ = await model.submitPost(.everyone, title: "", body: "With sound \(round)",
                                       attachments: [Attachment(kind: .audio, data: clip, duration: 3)], submissionID: audio, mayWait: true)
            _ = await model.submitPost(.everyone, title: "", body: "With a photo",
                                       attachments: [Attachment(kind: .photo, data: photo)], submissionID: picture, mayWait: true)
            await model.cancelWaiting(audio)
            await model.cancelWaiting(picture)
            // Closed with the draft unposted: both are still there, one at a time.
            model = await reopened(model, rooms)
            let first = try #require(await model.returnedDraft())
            #expect(first.body == "With sound \(round)" && first.attachments.map(\.data) == [clip] && first.attachments.first?.duration == 3)
            #expect(await model.returnedDraft()?.id == first.id, "Looking at it doesn't use it up")
            await model.dropReturnedPost(first.id)
            let second = try #require(await model.returnedDraft())
            #expect(second.body == "With a photo" && second.attachments.map(\.data) == [photo])
            let keys = try #require(model.returnedPosts.first?.keys)
            await model.dropReturnedPost(second.id)
            model = await reopened(model, rooms)
            #expect(await model.returnedDraft() == nil)
            for key in keys { #expect(await model.snapshotStore?.load(Data.self, key: key) == nil) }
        }
    }
}

extension SocialOutboxTests {
    @Test func reconnectDuringUndoDoesNotSendTheCancelledPost() async throws {
        let (model, rooms, _, _) = try await offline()
        let id = UUID()
        let post = try #require(await model.submitPost(.friends, title: "", body: "Keep this here", attachments: [],
                                                       submissionID: id, mayWait: true))
        model.offerUndo(post, deleting: false)
        let pending = try #require(model.postUndo)
        online(rooms)
        await model.drainWaiting()
        #expect(model.isWaitingPost(id))
        await model.finishPostUndo(pending.token, undo: true)
        await model.drainWaiting()
        #expect(!model.isWaitingPost(id))
        #expect(roomBodies("Keep this here") == 0)
        #expect(await model.returnedDraft()?.body == "Keep this here")
    }
}
