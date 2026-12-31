import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

struct BookContinuationTests {
    @Test func contentsIsSafeAwayFromMainActor() async {
        let names = await Task.detached {
            BookContentsSheet.rows([nil, "Plateau", nil, "Water"], current: 2).filter(\.isCurrent).map(\.title)
        }.value
        #expect(names == ["Plateau"])
    }

    @Test func chapterPagesAndFindUseTheSpineAndUTF16() {
        let map = BookPagination([37 * 1200, 14 * 1200, 0, 1201])
        #expect(map.starts == [1, 38, 52, 53])
        #expect(map.number(1, 3.0 / 13) == 41)
        #expect(map.number(3, 1) == map.total)
        #expect(BookFind.hits(in: "🌨 RIDGE ridge", for: "ridge").map(\.id) == [3, 9])
        #expect(BookFind.hits(in: "Wind", for: " ").isEmpty)
    }

    @Test func theFontSurvivesReopeningAndIsAvailableOffline() throws {
        let suite = UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        for face in ReadingTypography.Face.allCases {
            ReadingTypography(fontScale: 1.25, lineHeight: 1.7, columnWidth: 275, face: face).save(to: store)
            let opened = ReadingTypography(store: store)
            #expect(opened.face == face)
            #expect(opened.columnWidth == 275)
            if face == .original { #expect(face.css.isEmpty) }
            else { #expect(ReadingTypography.embeddedFaces[face]?.contains("data:font/ttf;base64,") == true) }
        }
    }

    @MainActor @Test func pageFortyOneRequiresGoAndCannotRegress() async throws {
        let key = try ContentRootKey.generate()
        let store = MemoryBlobStore()
        let here = ReadingPlaceBook(store: store, rootKey: key)
        let away = ReadingPlaceBook(store: MemoryBlobStore(), rootKey: key)
        let item = ReaderItem(id: UUID(), kind: .file, title: "Ridges", mime: "application/pdf", byteCount: 200,
                              createdAt: .now, updatedAt: .now, listenPosition: 0)
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        model.places = here
        try await here.remember(.pdf(page: 9), listen: nil, for: item.id)
        try await away.remember(.pdf(page: 40), listen: nil, for: item.id)
        try await away.publish()
        let id = try #require(try await away.sealedObjectIDs().first)
        let object = try #require(try await away.sealedObject(id))
        try await here.store(object, ifLocalHash: nil)
        #expect(await model.opening(of: item) == .spot(.pdf(page: 9)))
        let offer = try #require(await here.offered(item.id))
        #expect(offer.spot == .pdf(page: 40))
        try await here.remember(.pdf(page: 10), listen: nil, for: item.id)
        try await here.publish()
        #expect(await here.offered(item.id) == offer)
        try await here.accept(offer, for: item.id)
        try await here.remember(.pdf(page: 1), listen: nil, for: item.id)
        let reopened = ReadingPlaceBook(store: store, rootKey: key)
        #expect(await reopened.here(item.id)?.spot == .pdf(page: 40))
        #expect(await reopened.offered(item.id) == nil)
        #expect(try await reopened.sealedObjectIDs() == [id])
        try await reopened.forget([item.id])
        #expect(await reopened.here(item.id) == nil)
    }

    @Test func aNewPhoneOnlyOffersTheFartherChapterEvenWithReverseFilenames() async throws {
        let id = UUID(), key = try ContentRootKey.generate()
        let phone = ReadingPlaceBook(store: MemoryBlobStore(), rootKey: key)
        let other = ReadingPlaceBook(store: MemoryBlobStore(), rootKey: key)
        let far = ReadingPlace.Spot.book(chapter: "a", progress: 0.1)
        try await other.remember(far, listen: nil, anchor: nil, spineIndex: 2, for: id)
        try await other.publish()
        let record = try #require(try await other.sealedObjectIDs().first)
        let remote = try #require(try await other.sealedObject(record))
        try await phone.store(remote, ifLocalHash: nil)
        #expect(await phone.here(id) == nil)
        #expect(await phone.offered(id)?.spot == far)
        try await phone.remember(.book(chapter: "z", progress: 1), listen: nil, anchor: nil, spineIndex: 1, for: id)
        try await phone.publish()
        let offered = try #require(await phone.offered(id))
        #expect(offered.spot == far)
        try await phone.accept(offered, for: id)
        try await phone.remember(.book(chapter: "a", progress: 0), listen: nil, anchor: nil, spineIndex: 2, for: id)
        #expect(await phone.here(id)?.spot == far)
    }

    @MainActor @Test func listenFromTheBookUsesTheLocalPassageAndChapter() async throws {
        let vault = try newVault()
        let data = GutenbergBook.epub()
        let item = try await vault.importFile(data, filename: "Pride and Prejudice.epub")
        let source = try #require(BookSource(data: data, mime: ReadableText.epubMime, text: nil))
        let chapter = source.chapters[1]
        let offset = try #require(chapter.listen?.lowerBound)
        let places = ReadingPlaceBook(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        try await places.remember(.book(chapter: chapter.path, progress: 0), listen: offset, anchor: nil, spineIndex: 1, for: item.id)
        let listen = ListenController(engine: FakeSpeechEngine())
        let model = ReaderModel(vault: vault, listen: listen)
        model.places = places
        model.listeningChapters = (item.id, [(0, "Opening"), (offset, "Second")])
        await model.openListenPlayer(for: item.id)
        let track = try #require(listen.current)
        #expect(model.showsListenPlayer)
        #expect(track.startOffset == offset)
        listen.jump(to: track.script.sentences.count - 1)
        #expect(model.listeningChapter(for: track) == "Second")
        listen.stop()
    }

    @Test func photographDataAndTimingAreDebugOnly() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/TotalityReader")
        let page = try String(contentsOf: root.appendingPathComponent("Views/BookSample.swift"), encoding: .utf8)
        #expect(page.hasPrefix("#if DEBUG\n"))
        #expect(page.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("#endif"))
        let engine = try String(contentsOf: root.appendingPathComponent("Listen/ListenController.swift"), encoding: .utf8)
        let regions = engine.components(separatedBy: "#if DEBUG").dropFirst().compactMap {
            $0.components(separatedBy: "#endif").first
        }
        #expect(regions.contains { $0.contains("func stageSample") })
        #expect(regions.contains { $0.contains("Listen request to first word") })
    }

    @MainActor @Test func chapterTwoOpensFromTheArchiveWithoutRemoteResources() throws {
        let book = try #require(BookSource(data: GutenbergBook.epub(), mime: ReadableText.epubMime, text: nil))
        let part = try #require(book.part(book.chapters[1].path))
        #expect(String(decoding: part.data, as: UTF8.self).contains("Mr. Bingley"))
        #expect(book.part("OEBPS/text/run.js") == nil)
        #expect(BookPage.path(of: URL(string: "https://example.org/tracker.png")) == nil)
        #expect(BookPage.policy.contains("script-src 'none'"))
        #expect(BookPage.policy.contains("img-src totality-book: data:;"))
    }

    @MainActor @Test func articleThenBookKeepsSourceUntilItChangesAndTimerExpiresOnce() throws {
        let engine = FakeSpeechEngine(), listen = ListenController(engine: engine)
        let focus = AudioTransportCoordinator()
        listen.audioFocus = focus
        let news = ContentRef(module: .news, kind: .newsArticle, id: UUID(), keyRef: .plain, preview: .init(title: "Storm"))
        let article = try #require(ListenTrack(id: news.id, title: "Storm", text: "Snow fell.", source: news))
        let book = try #require(ListenTrack(id: UUID(), title: "Plateau", text: "The path rose."))
        listen.playSingle(article)
        listen.enqueue(book)
        #expect(focus.summary?.source == news)
        #expect(listen.queue == [book])
        engine.onFinish?()
        #expect(listen.current == book)
        #expect(focus.summary?.itemID == book.id)
        #expect(focus.summary?.source == nil)
        let timer = ListenSleepTimer(), start = Date()
        timer.start(.minutes(15), listen: listen, now: start)
        timer.evaluate(now: start.addingTimeInterval(899), listen: listen)
        #expect(!listen.isPaused)
        timer.evaluate(now: start.addingTimeInterval(900), listen: listen)
        timer.evaluate(now: start.addingTimeInterval(901), listen: listen)
        #expect(listen.isPaused && !timer.isActive)
        #expect(engine.pauses == 1)
        #expect(ReaderHomeView.opensUpNext(CGSize(width: 2, height: -90)))
        #expect(!ReaderHomeView.opensUpNext(CGSize(width: 100, height: -60)))
    }

    @Test func voiceChoicesIncludeTheSelectionAndPlayerTimeUsesRate() throws {
        let options = ["Ava", "Tom", "Serena", "Alex"].map {
            ListenVoiceOption(id: $0, name: $0, detail: "", isNatural: false, language: "en")
        }
        #expect(VoicePickerSheet.shortlist(options, selected: "Alex").map(\.name) == ["Alex", "Ava", "Tom"])
        let track = try #require(ListenTrack(id: UUID(), title: "Trail", text: String(repeating: "Snow. ", count: 150)))
        #expect(track.estimatedSeconds(speed: 2) < track.estimatedSeconds(speed: 1))
        #expect(ListenBar.clock(252) == "4:12")
    }

    #if DEBUG
    @MainActor @Test func allPhotographsAreIsolatedAndFirstWordIsMeasuredOnlyOnce() throws {
        let store = MemoryBlobStore()
        let engine = FakeSpeechEngine(), listen = ListenController(engine: engine)
        let model = ReaderModel(vault: try newVault(store: store), listen: listen)
        let before = try store.names()
        let routes: Set<String> = ["book", "toc", "text", "m-book", "listen", "voices", "lqueue", "m-speed", "m-sleep"]
        #expect(ReaderModel.bookRoutes == routes)
        for route in routes {
            model.applyDebugSample(at: route, showsFrontPage: true)
            #expect(model.debugBookRoute == route)
            #expect(model.skipsAutomaticLoad)
            for state in ["loading", "empty", "failed", "offline"] {
                model.applyDebugSample(at: route, bookState: state)
                #expect(model.debugBookState == state)
                #expect(model.debugBookRoute == route)
            }
        }
        let sample = BookSample.player()
        #expect(sample.queue.map(\.title) == ["Packing notes", "First big storm of the season"])
        #expect(sample.queue.last?.source?.module == .news)
        #expect(try store.names() == before)
        #expect(engine.spoken.isEmpty)
        listen.onPosition = nil
        let track = try #require(sample.current)
        let opening = listen.open(track.id, title: track.title)
        listen.play(track, opened: opening)
        #expect(listen.firstWordDelay == nil)
        engine.onWord?(0)
        let elapsed = try #require(listen.firstWordDelay)
        engine.onWord?(4)
        #expect(listen.firstWordDelay == elapsed)
    }
    #endif
}
