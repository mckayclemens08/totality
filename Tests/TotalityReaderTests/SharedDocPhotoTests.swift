import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@Suite("Shared docs: photos go along, sealed") @MainActor
struct SharedDocPhotoTests {
    let server = FakeServer()
    let photo = NotePhoto(data: Data("a private picture of the camp".utf8), isPNG: false)

    init() {
        server.roomVersion12 = true
        server.keysFromInvite = true
        for name in ["mckay", "carter", "jonah"] { server.people.insert(name) }
    }

    private func model(_ username: String) async -> SharedDocsModel {
        let model = SharedDocsModel(rooms: server.device(for: username))
        await model.refresh()
        return model
    }

    private func reader(_ shared: SharedDocsModel) throws -> ReaderModel {
        let page = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        page.shared = shared
        return page
    }

    private var text: String { "Camp here.\n\n\(photo.markdown)" }

    @Test func anInviteeSeesThePhotoAndTheServerCannot() async throws {
        let owner = await model("mckay")
        let extra = NotePhoto(data: Data("taken out of the doc".utf8), isPNG: true)
        let room = try #require(await owner.share(title: "Moab", text: text, photos: [photo, extra], with: ["carter": .viewer]))
        // Only the photo its words show went, and nothing readable did.
        #expect(server.media.count == 1)
        #expect(server.media.values.allSatisfy { $0.range(of: photo.data) == nil })

        let friend = await model("carter")
        #expect(try await friend.photo(photo.id, in: room) == nil)
        await friend.accept(friend.invites[0])
        #expect(try await friend.photo(photo.id, in: room)?.data == photo.data)
        // Reopened from nothing.
        let again = await model("carter")
        #expect(try await again.photo(photo.id, in: room)?.data == photo.data)
        #expect(again.doc(room)?.text == text)

        await owner.remove("carter", from: room)
        #expect(try await again.photo(photo.id, in: room) == nil)
        #expect(again.openedPhotos(in: room).isEmpty)
        await again.reload(room)
        #expect(again.photoCache.isEmpty)
        let stranger = await model("jonah")
        #expect(try await stranger.photo(photo.id, in: room) == nil)
    }

    @Test func someoneInvitedLaterSeesItAndAnAddedOne() async throws {
        let owner = await model("mckay")
        let room = try #require(await owner.share(title: "Moab", text: text, photos: [photo], with: ["carter": .editor]))
        let added = NotePhoto(data: Data("the arch at dawn".utf8), isPNG: true)
        let base = try #require(owner.doc(room)?.visibleBlocks)
        #expect(await owner.save(room, base: base, text: text + "\n\n" + added.markdown, photos: [added]) != nil)
        #expect(await owner.invite("jonah", as: .viewer, to: room))
        let late = await model("jonah")
        await late.accept(late.invites[0])
        #expect(try await late.photo(photo.id, in: room)?.data == photo.data)
        #expect(try await late.photo(added.id, in: room)?.data == added.data)
        #expect(late.doc(room)?.photos[added.id]?.isPNG == true)
    }

    @Test func aPhotoThatWontSendLeavesTheDocPrivate() async throws {
        let owner = await model("mckay")
        server.refusesMedia = true
        #expect(await owner.share(title: "Moab", text: text, photos: [photo], with: ["carter": .editor]) == nil)
        #expect(server.rooms.isEmpty)
    }

    @Test func aPrivateCopyKeepsThePhotosAndStoppingWaitsForThem() async throws {
        let owner = await model("mckay")
        let room = try #require(await owner.share(title: "Moab", text: text, photos: [photo], with: ["carter": .editor]))
        // A fresh launch, with nothing opened yet and no way to fetch.
        let fresh = await model("mckay")
        let page = try reader(fresh)
        let doc = try #require(fresh.doc(room))
        server.refusesMedia = true
        #expect(await page.keepBeforeLeaving(doc) == false)
        #expect(fresh.notice != nil)
        #expect(fresh.doc(room) != nil)
        fresh.toldOfMissingPhotos = []
        server.refusesMedia = false
        #expect(await page.keepBeforeLeaving(doc))
        let kept = try #require(page.items.first { $0.title == "Moab" })
        let opened = try await page.loadWritingNote(kept.id)
        #expect(opened.text == text)
        #expect(opened.photos.map(\.data) == [photo.data])
        #expect(opened.photos.map(\.id) == [photo.id])
    }

    @Test func aViewerCannotAddOrSwapAPhoto() throws {
        let owner = "mckay"
        func record(_ id: UUID, at place: String) -> SharedDocPhoto {
            SharedDocPhoto(id: id, isPNG: false, byteCount: 5, locations: [place], key: Data(count: 32))
        }
        var state = SharedDocState.seeded(
            room: "!r", docID: UUID(), title: "T", blocks: [], owner: owner, invitees: ["carter": .viewer], photos: [record(photo.id, at: "a")]
        )
        let other = UUID()
        let changed = state.lastChange
        let posts = try SharedDocPhoto.posts([record(photo.id, at: "b"), record(other, at: "c")], docID: state.docID)
        let byViewer = state.apply(posts[0], sender: "carter", date: Date())
        #expect(!byViewer)
        #expect(state.photos[other] == nil)
        let byOwner = state.apply(posts[0], sender: owner, date: Date(timeIntervalSinceNow: 60))
        #expect(byOwner)
        #expect(state.photos[photo.id]?.locations == ["a"])
        #expect(state.photos[other]?.locations == ["c"])
        #expect(state.lastChange == changed)
        // Many photos stay under what one post may hold, and a post from before photos still reads.
        let many = try SharedDocPhoto.posts((0..<400).map { record(UUID(), at: "mxc://usetotality.com/\($0)") }, docID: state.docID)
        #expect(try many.allSatisfy { try $0.encoded().utf8.count <= SharedDocPost.byteLimit })
        #expect(many.compactMap(\.photos).joined().count == 400)
        #expect(SharedDocPost.decode(#"{"v":1,"kind":"blocks","blocks":[]}"#)?.photos == nil)
    }

    @Test func aParagraphSplitsIntoWordsAndPhotos() {
        #expect(PhotoReferences.pieces(of: "Before \(photo.markdown) after") == [.text("Before"), .photo(photo.id), .text("after")])
        #expect(PhotoReferences.pieces(of: "![x](https://example.com/a.png)") == [.text("![x](https://example.com/a.png)")])
        #expect(PhotoReferences.ids(in: text) == [photo.id])
    }
}
