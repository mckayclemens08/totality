import CoreGraphics
import Foundation
import ImageIO
import Testing
import TotalityCore
import UniformTypeIdentifiers
@testable import TotalityReader

@Suite struct LibraryFlowTests {
    @Test func libraryPillsAndSearchKeepEveryLocalKindReachable() {
        #expect(ReaderFilter.libraryPills == [.all, .books, .docs, .articles, .shared])
        for filter in ReaderFilter.allCases {
            #expect(!filter.emptyMessage.localizedCaseInsensitiveContains("+ button"))
        }
        #expect(ReaderLibrary(items: [item("Trail note", kind: .note)], folders: []).matching(.shared, sortedBy: .opened).isEmpty)
        #expect(ReaderFilter.searchGroup(for: item("Book", mime: "application/pdf")) == .books)
        #expect(ReaderFilter.searchGroup(for: item("Web", mime: "text/html")) == .articles)
        #expect(ReaderFilter.searchGroup(for: item("Entry", kind: .journal)) == .journal)
        #expect(ReaderFilter.searchGroup(for: item("Other")) == .docs)
    }

    @MainActor @Test func frontPageMixesEverythingByLastOpenedAndShelvesOnlyBooks() throws {
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        let folder = item("Trip", kind: .folder, at: 30)
        let note = item("Packing", kind: .note, at: 40)
        let book = item("Mountain", mime: ReadableText.epubMime, at: 10)
        let unopened = item("Permit", mime: "application/pdf", at: 20)
        let inside = item("Map", mime: "image/jpeg", at: 50, folder: folder.id)
        model.library = ReaderLibrary(items: [book, unopened, note, inside], folders: [folder], opened: [
            book.id: Date(timeIntervalSince1970: 60),
            note.id: Date(timeIntervalSince1970: 40),
        ])
        #expect(model.frontEntries(sortedBy: .opened).map(\.title) == ["Mountain", "Packing", "Trip", "Permit"])
        #expect(model.coverShelf.map(\.id) == [book.id])
        #expect(model.rowDetail(of: folder, sortedBy: .opened, onFront: true) == "1 file")
        #expect(model.rowDetail(of: book, sortedBy: .opened, onFront: true) == "Book · offline")
        #expect(model.rowDetail(of: unopened, sortedBy: .opened, onFront: true) == "PDF")
        #expect(model.rowDetail(of: inside, sortedBy: .opened, onFront: false) == "Image")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let nextDay = Date(timeIntervalSince1970: 86_400 + 40)
        #expect(model.rowDetail(of: note, sortedBy: .opened, onFront: true, now: nextDay, calendar: utc) == "Doc · yesterday")
        #expect(model.rowDetail(of: note, sortedBy: .opened, onFront: false) == "Doc")
    }

    @Test func quickSwitcherRanksTitlesThenActualOpens() {
        let exact = item("Éverest")
        let prefix = item("Everest expedition")
        let recentPrefix = item("Everest weather", kind: .folder)
        let inside = item("Training for Everest")
        let other = item("Rainier", at: 100)
        let library = ReaderLibrary(items: [inside, other, prefix, exact], folders: [recentPrefix], opened: [
            recentPrefix.id: Date(timeIntervalSince1970: 10),
            inside.id: Date(timeIntervalSince1970: 20),
        ])
        #expect(library.quickMatches(" everest ") == [exact, recentPrefix, prefix, inside])
        #expect(library.quickMatches("", limit: 2) == [inside, recentPrefix])
        #expect(library.quickMatches("Denali").isEmpty)
    }

    @Test func globalFiltersReuseFolderSortingAndLocations() {
        let travel = item("Travel", kind: .folder)
        let winter = item("Winter", kind: .folder, folder: travel.id)
        let pairs: [(ReaderFilter, String?, String?, ReaderItem.Kind)] = [
            (.articles, "text/html", "application/xhtml+xml", .file),
            (.books, ReadableText.epubMime, "application/pdf", .file),
            (.docs, nil, nil, .note),
        ]
        for (filter, firstMime, secondMime, kind) in pairs {
            let first = item("A trail guide", kind: kind, mime: firstMime, at: 1, folder: winter.id)
            let second = item("Winter trails", kind: kind, mime: secondMime, at: 2, folder: winter.id)
            let unrelated = item("Track coordinates", mime: "text/plain", at: 3)
            let library = ReaderLibrary(items: [first, second, unrelated], folders: [travel, winter], opened: [
                first.id: Date(timeIntervalSince1970: 20),
            ])
            for sort in ReaderSort.allCases {
                #expect(library.matching(filter, sortedBy: sort) == library.contents(of: winter.id, sortedBy: sort).items)
            }
            #expect(library.matching(filter, sortedBy: .name) == [first, second])
            #expect(library.matching(filter, sortedBy: .added) == [second, first])
            #expect(library.location(of: first) == "Reader › Travel › Winter")
        }
    }

    @MainActor
    @Test func savedArticleDraftReopensUnderArticles() async throws {
        let vault = try newVault()
        let draft = try await vault.createNote(article: ArticleDraft())
        let doc = try await vault.createNote()
        try await vault.saveNote(draft.id, title: "Trail dispatch", body: "First draft")

        let model = ReaderModel(vault: vault, listen: ListenController(engine: FakeSpeechEngine()))
        await model.load()
        let library = model.library
        let articles = library.matching(.articles, sortedBy: .name)
        #expect(articles.map(\.id) == [draft.id])
        #expect(articles.first?.title == "Trail dispatch")
        #expect(library.matching(.docs, sortedBy: .name).map(\.id) == [doc.id])
    }

    @Test func pdfCoverAndFallback() throws {
        let pdf = try makePDF("Trail conditions at Logan Pass")
        let image = try #require(CoverThumbnails.extract(from: pdf, mime: "application/pdf"))
        #expect(image.height == 320)
        #expect(image.width < image.height)
        let locked = try makePDF("Trail conditions at Logan Pass", password: "test-password")
        #expect(CoverThumbnails.extract(from: locked, mime: "application/pdf") == nil)
        #expect(CoverThumbnails.extract(from: Data("Trail conditions".utf8), mime: "text/plain") == nil)
        #expect(CoverThumbnails.extract(from: Data(), mime: ReadableText.epubMime) == nil)
    }

    @Test(arguments: [true, false])
    func epubCover(modern: Bool) throws {
        let context = try #require(CGContext(data: nil, width: 480, height: 640, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.fill(CGRect(x: 0, y: 0, width: 480, height: 640))
        let art = try #require(context.makeImage())
        let png = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(png as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, art, nil)
        try #require(CGImageDestinationFinalize(output))

        let container = #"<container><rootfiles><rootfile full-path="OEBPS/book.opf"/></rootfiles></container>"#
        let marker = modern ? #"properties="cover-image""# : ""
        let metadata = modern ? "" : #"<meta name="cover" content="art"/>"#
        let package = """
        <package><metadata>\(metadata)</metadata><manifest>
        <item id="art" href="../Images/Winter%20Trails.png" media-type="image/png" \(marker)/>
        </manifest></package>
        """
        let entries = [
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/book.opf", Data(package.utf8)),
        ]
        let book = zip(entries + [("Images/Winter Trails.png", png as Data)])
        let image = try #require(CoverThumbnails.extract(from: book, mime: ReadableText.epubMime))
        #expect(image.width == 240)
        #expect(image.height == 320)
        #expect(CoverThumbnails.extract(from: zip(entries), mime: ReadableText.epubMime) == nil)
    }

    @MainActor
    @Test func nestedImportReportsEachFileAndUsesArticleTitle() async throws {
        let vault = try newVault()
        let folder = try await vault.createFolder(title: "Trail reports")
        let model = ReaderModel(vault: vault, listen: ListenController(engine: FakeSpeechEngine()))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let article = directory.appendingPathComponent("report-2026-11.html")
        let html = "<html><head><title>Winter Trails &amp; Passes</title></head><body><p>Logan Pass is closed.</p></body></html>"
        try Data(html.utf8).write(to: article)
        var steps: [LibraryImportStep] = []
        var outcomes: [LibraryImportOutcome] = []
        await model.importLibraryFiles([article, directory.appendingPathComponent("missing.pdf")], into: folder.id) {
            steps.append($0)
        } completed: {
            outcomes.append($0)
        }

        #expect(steps.map(\.index) == [0, 1])
        #expect(steps.map(\.total) == [2, 2])
        #expect(outcomes.map(\.name) == ["report-2026-11.html", "missing.pdf"])
        #expect(outcomes.first?.failure == nil)
        #expect(outcomes.last?.failure != nil)
        let imported = try #require(model.library.contents(of: folder.id).items.first)
        #expect(imported.displayTitle == "Winter Trails & Passes")
        #expect(imported.isArticle)
    }

    @MainActor
    @Test func aBatchOfImportsCountsWhatWentInAndOffersWhatDidnt() async throws {
        let jobs = ProgressJobs(showsAfter: .zero, lingers: .seconds(60))
        let box = ImportBox(jobs: jobs, names: "a.pdf", count: 3)
        let job = try #require(jobs.jobs.first).id
        for _ in 0..<400 where jobs.job(job)?.isDue != true { try await Task.sleep(for: .milliseconds(5)) }
        box.went(true)
        box.went(false)
        box.went(true)
        #expect(jobs.job(job)?.amount == .items(done: 2, total: 3))
        var retried = 0
        box.settle { retried += 1 }
        #expect(jobs.job(job)?.state == .failed(title: "1 file wasn’t added", detail: "2 are in"))
        jobs.retry(job)
        #expect(retried == 1)
        #expect(jobs.jobs.isEmpty)
    }

    @MainActor
    @Test func cancellingAnImportSaysWhatIsInAndSigningOutStopsIt() async throws {
        let jobs = ProgressJobs(showsAfter: .zero, lingers: .seconds(60))
        let box = ImportBox(jobs: jobs, names: "a.pdf", count: 1_000)
        let job = try #require(jobs.jobs.first).id
        for _ in 0..<400 where jobs.job(job)?.isDue != true { try await Task.sleep(for: .milliseconds(5)) }
        box.went(true)
        jobs.cancel(job)
        #expect(box.isStopped)
        #expect(jobs.job(job)?.state == .cancelled("1 are in your library. The rest weren’t added."))

        let other = ImportBox(jobs: jobs, names: "b.pdf", count: 2)
        jobs.clear()
        #expect(other.isStopped)
    }

    @Test func typographyPersistsAndClampsInvalidValues() throws {
        let suite = "reader-typography-tests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }

        #expect(ReadingTypography(store: store) == .defaults)
        let customized = ReadingTypography(fontScale: 1.3, lineHeight: 1.8, columnWidth: 760)
        customized.save(to: store)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(ReadingTypography(store: reopened) == customized)

        store.set(-1.0, forKey: ReadingTypography.fontKey)
        store.set(Double.infinity, forKey: ReadingTypography.lineKey)
        store.set(2000.0, forKey: ReadingTypography.widthKey)
        let clamped = ReadingTypography(store: reopened)
        #expect(clamped.fontScale == ReadingTypography.fontRange.lowerBound)
        #expect(clamped.lineHeight == ReadingTypography.defaults.lineHeight)
        #expect(clamped.columnWidth == ReadingTypography.widthRange.upperBound)
    }

    private func item(_ title: String, kind: ReaderItem.Kind = .file, mime: String? = nil,
                      at time: TimeInterval = 0, folder: UUID? = nil) -> ReaderItem {
        let date = Date(timeIntervalSince1970: time)
        return ReaderItem(id: UUID(), kind: kind, title: title, mime: mime, byteCount: 0,
                          createdAt: date, updatedAt: date, listenPosition: 0, folderID: folder)
    }

    private func zip(_ entries: [(String, Data)]) -> Data {
        func word(_ value: Int) -> Data {
            Data(withUnsafeBytes(of: UInt16(value).littleEndian, Array.init))
        }
        func long(_ value: Int) -> Data {
            Data(withUnsafeBytes(of: UInt32(value).littleEndian, Array.init))
        }

        var files = Data()
        var directory = Data()
        for (path, content) in entries {
            let name = Data(path.utf8)
            let offset = files.count
            var fields = word(20) + Data(count: 12)
            fields += long(content.count) + long(content.count) + word(name.count) + word(0)
            files += long(0x0403_4B50) + fields + name + content
            directory += long(0x0201_4B50) + word(20) + fields + Data(count: 10) + long(offset) + name
        }
        let end = long(0x0605_4B50) + Data(count: 4) + word(entries.count) + word(entries.count)
        return files + directory + end + long(directory.count) + long(files.count) + word(0)
    }
}
