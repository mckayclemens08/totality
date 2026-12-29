import CoreGraphics
import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

/// What the Reader's home square shows (issue 127).
@MainActor
@Suite struct ReaderHomeTileTests {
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
