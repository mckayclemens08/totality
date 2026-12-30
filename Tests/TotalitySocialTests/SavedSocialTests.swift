import CoreGraphics
import Foundation
import ImageIO
import Testing
import TotalityCore
import UniformTypeIdentifiers
@testable import TotalitySocial

/// Social as it was, opened again after the app closed (GAP-68), through the same store the app uses.
@MainActor
@Suite struct SavedSocialTests {
    let world = FakeSocialWorld()
    let matrix = FakeServer()
    let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let key = try! ContentRootKey.generate()

    func store(_ account: String, key: ContentRootKey? = nil) -> SavedSnapshotStore {
        .encrypted(rootKey: key ?? self.key, account: account, baseDirectory: base)
    }

    func phone(_ name: String, account: String = "sam-account", key: ContentRootKey? = nil, rooms: FakeRooms? = nil) -> SocialModel {
        let model = SocialModel(server: world.person(name), privateRooms: rooms ?? matrix.device(for: name))
        model.accountID = account
        model.snapshotStore = store(account, key: key)
        return model
    }

    private func jpeg() -> Data {
        let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    func settle(_ model: SocialModel) async {
        await model.keepingThumbnail?.value
        await model.savedRecheck?.value
        await model.savingSaved?.value
    }

    /// Ana and Sam are friends. Ana posts publicly (with a picture) and to Friends; Sam reads both, then closes.
    func samReads() async throws -> (ana: SocialModel, open: UUID, friends: UUID, picture: PostMedia) {
        let ana = SocialModel(server: world.person("ana"), privateRooms: matrix.device(for: "ana"))
        let sam = phone("sam")
        for (a, b) in [(sam, "ana"), (ana, "sam")] { await a.load(); #expect(await a.setFollowing(true, b)) }
        await ana.load()
        #expect(await ana.publish(.everyone, title: "Trailhead at dawn", body: "Frost on the boardwalk.",
                                  attachments: [Attachment(kind: .photo, data: jpeg(), width: 40, height: 40)]))
        #expect(await ana.publish(.friends, title: "", body: "The spare key is under the fern."))
        await sam.load()
        let open = try #require(sam.following.first { $0.audience == .everyone })
        let friends = try #require(sam.following.first { $0.audience == .friends })
        let picture = try #require(open.photos.first)
        _ = try await sam.mediaData(picture)
        await settle(sam)
        sam.closeSaved()
        return (ana, open.id, friends.id, picture)
    }

    func stored(_ account: String = "sam-account") async -> SocialSnapshot? {
        await store(account).load(SocialSnapshot.self, key: SocialSnapshot.key)
    }

    @Test func opensOfflineAfterARestartOnlyForLooking() async throws {
        let (_, open, friends, picture) = try await samReads()
        world.offline = true
        let server = world.files
        world.files = [:]
        let rooms = matrix.device(for: "sam")
        rooms.unavailableReason = "Offline"
        let model = phone("sam", rooms: rooms)
        model.readingFeed()
        await model.load()
        #expect(model.phase == .offline)
        #expect(Set(model.following.map(\.id)) == [open, friends])
        #expect(model.forYou.map(\.id) == [open])
        #expect(model.me == nil)
        #expect(model.glance != nil)
        #expect(model.postForDetail(friends)?.body == "The spare key is under the fern.")
        #expect(try await model.mediaData(picture).isEmpty == false)

        for post in model.following {
            await model.toggleLike(post)
            await model.toggleRepost(post)
            await model.toggleSaved(post)
            await model.delete(post)
            #expect(await model.comment("Hello", on: post, replyingTo: nil) == false)
            #expect(model.notice == SocialError.offline.message)
        }
        #expect(await model.publish(.everyone, title: "", body: "Hi") == false)
        #expect(await model.setFollowing(false, "ana") == false)
        #expect(model.following.count == 2 && model.following.allSatisfy { !$0.liked && !$0.saved })

        world.offline = false
        world.files = server
        rooms.unavailableReason = nil
        for _ in 0..<2 {
            await model.load()
            await settle(model)
            #expect(model.savedOnly.isEmpty)
            #expect(Set(model.following.map(\.id)) == [open, friends])
        }
        await model.toggleLike(try #require(model.post(open)))
        #expect(model.post(open)?.liked == true)
    }

    @Test func nothingReadableIsWrittenAndABrokenCopyIsIgnored() async throws {
        let (_, _, _, _) = try await samReads()
        let files = try FileManager.default.subpathsOfDirectory(atPath: base.path).map { base.appending(path: $0) }
        var sealed = 0
        for file in files {
            guard let data = try? Data(contentsOf: file) else { continue }
            sealed += 1
            #expect(data.range(of: Data("spare key".utf8)) == nil)
            #expect(data.range(of: Data("Trailhead".utf8)) == nil)
            #expect(!data.starts(with: [0xFF, 0xD8]))
        }
        #expect(sealed == 3, "the feeds, the faces and one thumbnail")
        for file in files where (try? Data(contentsOf: file)) != nil { try Data("broken".utf8).write(to: file) }
        world.offline = true
        let model = phone("sam")
        await model.load()
        #expect(model.following.isEmpty && model.savedOnly.isEmpty)
        world.offline = false
        await model.load()
        await settle(model)
        #expect(model.following.count == 2)
        #expect(await stored()?.following.count == 1)
    }

    @Test func anotherAccountSeesNothingAndSigningOutTakesIt() async throws {
        _ = try await samReads()
        world.offline = true
        let other = phone("priya", account: "priya-account", key: try ContentRootKey.generate())
        await other.restoreSaved()
        #expect(other.following.isEmpty)
        // Even a copy put in the wrong account's place says whose it is.
        try await store("priya-account").save(try #require(await stored()), key: SocialSnapshot.key)
        let third = phone("priya", account: "priya-account")
        await third.restoreSaved()
        #expect(third.following.isEmpty && third.forYou.isEmpty)

        // Someone else on the server than the copy was made for.
        world.offline = false
        let changed = phone("priya")
        await changed.load()
        await changed.erasingSaved?.value
        #expect(changed.following.isEmpty)
        #expect(await stored() == nil)

        _ = try await samReads()
        let leaving = phone("sam")
        await leaving.load()
        leaving.signedOut()
        await leaving.erasingSaved?.value
        #expect(await stored() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: SavedSnapshotStore.accountDirectory(for: "sam-account", in: base).path).isEmpty)
    }

    @Test func aCopyThatArrivesAfterClosingIsDropped() async throws {
        _ = try await samReads()
        let model = phone("sam")
        let late = Task { await model.restoreSaved() }
        await Task.yield()
        model.closeSaved()
        await late.value
        #expect(model.following.isEmpty && model.forYou.isEmpty)
    }

    @Test func newPostsWaitForAPullAndAPartialRefreshKeepsTheRest() async throws {
        let (ana, open, friends, _) = try await samReads()
        #expect(await ana.publish(.everyone, title: "Second", body: "Later the same day."))
        #expect(await ana.publish(.friends, title: "", body: "Back before dark."))
        let rooms = matrix.device(for: "sam")
        rooms.unavailableReason = "Messages is still connecting."
        let model = phone("sam", rooms: rooms)
        model.readingFeed()
        await model.load()
        await settle(model)
        #expect(Set(model.following.map(\.id)) == [open, friends], "nothing moves under the reader")
        #expect(await stored()?.friends.map(\.id) == [friends], "rooms that didn't answer keep what was saved")
        rooms.unavailableReason = nil
        await model.load()
        await settle(model)
        #expect(Set(model.following.map(\.id)) == [open, friends])
        #expect(model.savedOnly.isEmpty)
        await model.feedRefresher.refresh(.pulled)
        await model.load()
        #expect(model.following.count == 4)

        // Nobody was reading: what's new simply shows.
        let unseen = phone("sam")
        await settle(model)
        model.closeSaved()
        #expect(await ana.publish(.everyone, title: "Third", body: "Home."))
        await unseen.load()
        #expect(unseen.following.count == 5)
    }

    @Test func aDeletedPostAndABlockLeaveTheFileToo() async throws {
        let (ana, open, _, picture) = try await samReads()
        await ana.delete(try #require(ana.following.first { $0.id == open }))
        #expect(world.posts[open] == nil)
        let model = phone("sam")
        model.readingFeed()
        await model.load()
        await settle(model)
        #expect(!model.following.contains { $0.id == open } && !model.forYou.contains { $0.id == open })
        #expect(await stored()?.ids.contains(open) == false)
        #expect(await store("sam-account").load(Data.self, key: SocialModel.thumbnailKey(picture.path)) == nil)

        await model.blockMade("ana")
        await settle(model)
        #expect(await stored()?.all.isEmpty == true)
    }

    @Test func aLargeCopyOpensInUnderAThirdOfASecond() async throws {
        let posts = (0..<100).map {
            SavedPost(SocialPost(id: UUID(), author: "person\($0)", audience: .everyone, title: "Post \($0)",
                                 body: String(repeating: "Bring boots. ", count: 300), date: .now))
        }
        var copy = SocialSnapshot(account: "sam-account", username: "sam", feed: "forYou")
        copy.forYou = posts
        copy.following = posts
        copy.friends = posts
        let sealed = store("sam-account")
        try await sealed.save(copy, key: SocialSnapshot.key)
        var best = Duration.seconds(60)
        for _ in 0..<3 {
            let (loaded, reading) = await Task.detached {
                let started = ContinuousClock.now
                let loaded = await sealed.load(SocialSnapshot.self, key: SocialSnapshot.key)
                return (loaded, ContinuousClock.now - started)
            }.value
            let model = phone("sam")
            let started = ContinuousClock.now
            model.adopt(loaded, faces: [:])
            #expect(model.forYou.count == 100)
            best = min(best, reading + (ContinuousClock.now - started))
            model.closeSaved()
        }
        #expect(best < .milliseconds(333))
    }
}

/// Two people: Ana stops being Sam's friend while Sam's app is closed.
@MainActor
@Suite struct SavedSocialTwoUserTests {
    @Test func aRemovedFriendsPostLeavesTheScreenAndTheFile() async throws {
        let suite = SavedSocialTests()
        let (ana, open, friends, _) = try await suite.samReads()
        #expect(await ana.removeFollower("sam"))
        let model = suite.phone("sam")
        model.readingFeed()
        await model.restoreSaved()
        #expect(!model.following.contains { $0.id == friends }, "gone before anything is online")
        #expect(model.following.contains { $0.id == open })
        await suite.settle(model)
        #expect(await suite.stored()?.ids.contains(friends) == false)
        await model.load()
        #expect(!model.following.contains { $0.id == friends })
    }
}
