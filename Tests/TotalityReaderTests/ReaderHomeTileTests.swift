import CoreGraphics
import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

/// What the Reader's home square shows (issue 127).
@MainActor
@Suite struct ReaderHomeTileTests {
    @Test func legacyHomeUsesVaultOpeningDatesAndIgnoresRemovedTitles() async throws {
        let vault = try newVault()
        let guide = try await vault.createNote(title: "Orchard guide")
        let schedule = try await vault.createNote(title: "Picking schedule")
        try await vault.markOpened(guide.id, at: schedule.updatedAt.addingTimeInterval(60))
        let stale = GlanceHero(itemID: UUID(), title: "Old harvest", detail: "Page 8", progress: 0.5)
        for items: [ReaderItem]? in [nil, [schedule, guide]] {
            let model = ReaderModel(vault: vault, listen: ListenController(engine: FakeSpeechEngine()))
            await model.restoreHomeLibrary(items: items, folders: [], opened: nil, hero: stale, cover: nil)
            let front = try #require(model.frontOfShelf)
            #expect(front.id == guide.id)
            #expect(model.glance?.hero?.detail == nil)
            var tapped: UUID?
            let tile = ReaderHomeTile(model: model, size: .large) { tapped = model.requestedItem }
            tile.open(front)
            #expect(tapped == guide.id)
        }
    }

    @Test func coldOpenRestoresOnlyTheMatchingCoverRevision() async throws {
        let context = try #require(CGContext(data: nil, width: 64, height: 96, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.35, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 96))
        let image = try #require(context.makeImage())
        var book = ReaderItem(id: UUID(), kind: .file, title: "The Living Mountain", mime: "application/pdf",
                              byteCount: 4096, createdAt: .now, updatedAt: .now, listenPosition: 0)
        @MainActor func reader() throws -> ReaderModel {
            ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        }
        let shelf = BlurShelf()
        book.keepCoverBlur(image, on: shelf)
        #expect(BlurCode.image(shelf.code(for: book.coverBlurKey)) != nil)
        #expect(!book.coverBlurKey.contains(book.title))
        let first = try reader()
        first.applySavedLibrary([book])
        await first.rememberHomeCover(image, for: book)
        let copy = try #require(first.homeCoverCopy)
        let saved = try JSONDecoder().decode(ReaderHomeCover.self, from: JSONEncoder().encode(copy))
        let reopened = try reader()
        let note = ReaderItem(id: UUID(), kind: .note, title: "Trail plan", byteCount: 0,
                              createdAt: .now, updatedAt: book.updatedAt.addingTimeInterval(10), listenPosition: 0)
        let hero = GlanceHero(itemID: book.id, title: book.title, detail: "Page 3 of 12", progress: 0.25)
        reopened.applySavedLibrary([note, book], opened: [book.id: book.updatedAt.addingTimeInterval(20)],
                                   hero: hero, cover: saved)
        await reopened.loadHomePlace()
        #expect(reopened.frontOfShelf?.id == book.id)
        #expect(reopened.glance?.hero == hero)
        #expect(reopened.homeCover(for: .item(book))?.height == 96)
        var opened: UUID?
        let tile = ReaderHomeTile(model: reopened, size: .large) { opened = reopened.requestedItem }
        let front = try #require(reopened.frontOfShelf)
        tile.open(front)
        #expect(opened == book.id)
        book.updatedAt.addTimeInterval(1)
        #expect(shelf.code(for: book.coverBlurKey) == nil)
        let revised = try reader()
        revised.applySavedLibrary([book], cover: saved)
        #expect(revised.homeCoverCopy == nil)
        await reopened.stopForKeyChange()
        #expect(reopened.homeCoverCopy == nil)
    }

    @Test func savedHeroBelongsOnlyToItsOwnBook() throws {
        let item = ReaderItem(id: UUID(), kind: .note, title: "Kiln schedule", byteCount: 0,
                              createdAt: .now, updatedAt: .now, listenPosition: 0)
        let hero = GlanceHero(itemID: item.id, title: item.title, detail: "Page 2 of 4", progress: 0.5)
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        model.applySavedLibrary([item], hero: hero)
        #expect(model.glance?.hero == hero)
        let other = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        other.applySavedLibrary([item], hero: GlanceHero(itemID: UUID(), title: "Other", detail: "Page 7", progress: 0.7))
        #expect(other.glance?.hero?.detail == nil)
        #expect(other.glance?.hero?.progress == nil)
    }

    @Test("The hero uses the saved position and clears it when a page has no total")
    func homeReadingProgress() async throws {
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        let note = try #require(await model.newNote())
        await model.load()
        let places = ReadingPlaceBook(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        model.places = places
        try await places.remember(.doc(scroll: 0.375, cursor: 3), listen: nil, for: note.id)
        await model.loadHomePlace()
        #expect(model.homePlaceID == note.id)
        #expect(model.homeReadingFraction == 0.375)
        try await places.remember(.book(chapter: "chapter2", progress: 0.42), listen: nil, for: note.id)
        await model.loadHomePlace()
        #expect(model.homeReadingFraction == 0.42)
        try await places.remember(.pdf(page: 40), listen: nil, for: note.id)
        await model.loadHomePlace()
        #expect(model.homePlace == "Page 41")
        #expect(model.homeReadingFraction == nil)
    }

    #if DEBUG
    @Test("Loading the Home tile preserves the sample page without a vault lookup")
    func sampleReadingProgress() async throws {
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        model.applyDebugSample()
        await model.loadHomePlace()
        #expect(model.frontOfShelf?.title == "The Living Mountain")
        #expect(model.homePlace == "Page 41 of 114")
        #expect(model.homeReadingFraction == 41.0 / 114)
    }
    #endif

    @Test("Where you are, in words")
    func whereYouAre() {
        let now = Date()
        #expect(ReaderModel.whereYouAre(ReadingPlace(spot: .pdf(page: 111), at: now)) == "Page 112")
        #expect(ReaderModel.whereYouAre(ReadingPlace(spot: .book(chapter: "ch04.xhtml", progress: 0.42), at: now)) == "42% through the chapter")
        #expect(ReaderModel.whereYouAre(ReadingPlace(spot: .doc(scroll: 0.5, cursor: 10), at: now)) == "50% of the way down")
        // The very start isn't worth saying.
        #expect(ReaderModel.whereYouAre(ReadingPlace(spot: .doc(scroll: 0, cursor: 0), at: now)) == nil)
        #expect(ReaderModel.whereYouAre(nil) == nil)
    }

    @Test("The word being said is found around where speech has reached")
    func wordAround() {
        let text = "The tram climbs the hill to the castle."
        let word = { (spoken: Int) in ReaderModel.word(in: text, at: spoken).map { String(decoding: Array(text.utf16)[$0], as: UTF16.self) } }
        #expect(word(0) == "The")
        #expect(word(5) == "tram")
        // On a space, the word before it.
        #expect(word(8) == "tram")
        #expect(word(1_000) == "castle.")
        #expect(ReaderModel.word(in: "", at: 0) == nil)
    }

    @Test("The square shows what's playing, its sentence, and two more; Listen works from it")
    func squareListens() async throws {
        let engine = FakeSpeechEngine()
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: engine))
        var notes: [ReaderItem] = []
        for (title, body) in [
            ("Lisbon trip", "The tram climbs the hill to the castle. Then lunch by the river."),
            ("Lease", "Rent is due on the first."),
            ("Deck plans", "Wider stairs."),
            ("Garden", "Plant the beans in April."),
        ] {
            let note = try #require(await model.newNote())
            #expect(await model.saveNote(note.id, title: title, body: body))
            notes.append(note)
        }
        await model.load()
        let front = try #require(model.frontOfShelf)
        #expect(model.homeMore.count == 3)
        #expect(!model.homeMore.contains { $0.id == front.id })
        #expect(model.homeCanListen && !model.homeIsListening)
        #expect(model.homeListenLine == nil)

        await model.playFromHome()
        #expect(model.homeIsListening)
        #expect(model.homeMore.count == 2)
        #expect(model.listen.current?.id == front.id)
        let first = try #require(model.homeListenLine)
        #expect(!first.text.isEmpty)

        model.listen.togglePause()
        #expect(model.listen.isPaused)
        await model.playFromHome()
        #expect(!model.listen.isPaused)
        #expect(engine.resumes == 1)
    }

    @Test("Home Reader hero never shows file types and rejects mostly blank white thumbnails")
    func neverShowsTypeNameAndRejectsBlankCover() throws {
        let id = UUID()
        #expect(ReaderHomeTile.detailText(entryID: id, homePlaceID: nil, homePlace: nil) == "")
        #expect(ReaderHomeTile.detailText(entryID: id, homePlaceID: UUID(), homePlace: "Page 5 of 12") == "")
        #expect(ReaderHomeTile.detailText(entryID: id, homePlaceID: id, homePlace: "Page 5 of 12") == "Page 5 of 12")

        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func makeImage(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CGImage {
            let ctx = try #require(CGContext(
                data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            return try #require(ctx.makeImage())
        }
        #expect(CoverThumbnails.isMostlyBlank(try makeImage(red: 1, green: 1, blue: 1)))
        #expect(!CoverThumbnails.isMostlyBlank(try makeImage(red: 0.2, green: 0.4, blue: 0.35)))
    }
}
