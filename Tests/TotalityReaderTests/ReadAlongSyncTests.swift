import CoreGraphics
import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@MainActor
@Suite(.serialized) struct ReadAlongSyncTests {
    // MARK: 1. Note / Plain-Text Read-Along Consistency

    @Test("Content fingerprint invalidates on text, same-length, heading, and omitHeadings changes")
    func fingerprintInvalidation() {
        let base = ReadAlongPage.contentFingerprint(text: "Take the cat.", headings: ["Intro"], omitHeadings: false)
        let sameLength = ReadAlongPage.contentFingerprint(text: "Take the dog.", headings: ["Intro"], omitHeadings: false)
        let omitChanged = ReadAlongPage.contentFingerprint(text: "Take the cat.", headings: ["Intro"], omitHeadings: true)
        let headingChanged = ReadAlongPage.contentFingerprint(text: "Take the cat.", headings: ["Chapter 1"], omitHeadings: false)

        #expect(base != sameLength)
        #expect(base != omitChanged)
        #expect(base != headingChanged)
        #expect(base == ReadAlongPage.contentFingerprint(text: "Take the cat.", headings: ["Intro"], omitHeadings: false))
    }

    @Test("ReadAlongPage rejects a stale same-length script and honors omitHeadings")
    func staleSameLengthScriptRejected() {
        let staleScript = ListenScript(text: "Take the cat.")
        let page = ReadAlongPage(text: "Take the dog.", headings: [], omitHeadings: false, script: staleScript)
        #expect(!ReadAlongPage.scriptMatches(staleScript, text: "Take the dog."))
        #expect(page.script.sentences.map(\.text) == ["Take the dog."])
        #expect(page.script.fingerprint != staleScript.fingerprint)

        let withHeadings = ReadAlongPage(
            text: "Chapter One\nWalk down the street.",
            headings: ["Chapter One"],
            omitHeadings: false
        )
        let withoutHeadings = ReadAlongPage(
            text: "Chapter One\nWalk down the street.",
            headings: ["Chapter One"],
            omitHeadings: true
        )
        #expect(withHeadings.script.sentences.count == 2)
        #expect(withoutHeadings.script.sentences.map(\.text) == ["Walk down the street."])
        #expect(withHeadings.script.fingerprint != withoutHeadings.script.fingerprint)
    }

    @Test("Read-along only activates when the active track matches the open item")
    func activeTrackMatchesOpenItem() async throws {
        let engine = FakeSpeechEngine()
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: engine))
        let first = try #require(await model.newNote())
        await model.saveNote(first.id, title: "First", body: "Take the tram.")
        let second = try #require(await model.newNote())
        await model.saveNote(second.id, title: "Second", body: "Cross the bridge.")

        await model.startListening(to: first.id)
        #expect(ReaderItemView.appliesReadAlong(isOn: true, listen: model.listen, for: first.id))
        #expect(!ReaderItemView.appliesReadAlong(isOn: true, listen: model.listen, for: second.id))
        #expect(!ReaderItemView.appliesReadAlong(isOn: false, listen: model.listen, for: first.id))
    }

    @Test("Live unsaved note edits build and play a matching live script")
    func unsavedLiveTextCoordination() async throws {
        let engine = FakeSpeechEngine()
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: engine))
        let note = try #require(await model.newNote())
        await model.saveNote(note.id, title: "Draft", body: "Saved sentence one.")

        let unsavedText = "Heading\nLive edited sentence two."
        let liveScript = await model.readAlongScript(
            of: note.id,
            liveText: unsavedText,
            headings: ["Heading"],
            omitHeadings: true
        )
        #expect(liveScript.sentences.map(\.text) == ["Live edited sentence two."])

        await model.listenFromReadAlong(to: note.id, title: "Draft", from: 8, on: liveScript)
        #expect(model.listen.current?.id == note.id)
        #expect(model.listen.current?.script.fingerprint == liveScript.fingerprint)
        #expect(engine.spoken.last == "Live edited sentence two.")
    }

    // MARK: 2. EPUB & HTML Read-Along Fallback

    @Test("EPUB alignment failure triggers for unavailable highlights, unmapped text, low coverage, and missed highlight")
    func epubFallbackThresholds() {
        #expect(BookPage.alignmentFailure(
            isReady: true, readAlong: true, textLength: 200, hasListenSentences: true,
            hasChapterMap: true, coverage: 0.92, supportsHighlights: true, highlightFailed: false
        ) == nil)

        #expect(BookPage.alignmentFailure(
            isReady: true, readAlong: true, textLength: 200, hasListenSentences: true,
            hasChapterMap: true, coverage: 0.50, supportsHighlights: true, highlightFailed: false
        ) == nil)

        #expect(BookPage.alignmentFailure(
            isReady: true, readAlong: true, textLength: 200, hasListenSentences: true,
            hasChapterMap: true, coverage: 0.49, supportsHighlights: true, highlightFailed: false
        ) == .lowCoverage(0.49))

        #expect(BookPage.alignmentFailure(
            isReady: true, readAlong: true, textLength: 200, hasListenSentences: true,
            hasChapterMap: true, coverage: 0.95, supportsHighlights: false, highlightFailed: false
        ) == .highlightsUnavailable)

        #expect(BookPage.alignmentFailure(
            isReady: true, readAlong: true, textLength: 200, hasListenSentences: true,
            hasChapterMap: false, coverage: 0.0, supportsHighlights: true, highlightFailed: false
        ) == .unmappedText)

        #expect(BookPage.alignmentFailure(
            isReady: true, readAlong: true, textLength: 200, hasListenSentences: true,
            hasChapterMap: true, coverage: 0.85, supportsHighlights: true, highlightFailed: true
        ) == .highlightMissed)

        // Suppressed when read-along is off or the page has no words.
        #expect(BookPage.alignmentFailure(
            isReady: true, readAlong: false, textLength: 200, hasListenSentences: true,
            hasChapterMap: true, coverage: 0.1, supportsHighlights: false, highlightFailed: true
        ) == nil)
        #expect(BookPage.alignmentFailure(
            isReady: true, readAlong: true, textLength: 0, hasListenSentences: true,
            hasChapterMap: true, coverage: 0.0, supportsHighlights: false, highlightFailed: true
        ) == nil)
    }

    #if os(macOS)
    @Test("BookPageController reports alignment coverage and detects unmapped text fallback")
    func bookPageControllerAlignment() async throws {
        let data = GutenbergBook.epub()
        let text = try ReadableText.extract(data, mime: ReadableText.epubMime)

        let rulesGood = WritingRules(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("BookSyncGood-\(UUID())"),
            identifier: "book",
            rules: BookPage.rules
        )
        let good = BookPageController(rules: rulesGood)
        await good.start(try #require(BookSource(data: data, mime: ReadableText.epubMime, text: text)))
        good.webView?.frame = CGRect(x: 0, y: 0, width: 393, height: 700)
        for _ in 0..<200 where good.phase != .ready {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(good.phase == .ready)
        #expect(good.supportsHighlights)
        #expect(good.alignmentCoverage > 0.9)
        #expect(good.alignmentFailure(readAlong: true, hasListenSentences: true) == nil)

        let rulesBad = WritingRules(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("BookSyncBad-\(UUID())"),
            identifier: "book",
            rules: BookPage.rules
        )
        let mismatched = BookPageController(rules: rulesBad)
        await mismatched.start(try #require(BookSource(data: data, mime: ReadableText.epubMime, text: "Unrelated text")))
        mismatched.webView?.frame = CGRect(x: 0, y: 0, width: 393, height: 700)
        for _ in 0..<200 where mismatched.phase != .ready {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(mismatched.phase == .ready)
        #expect(mismatched.alignmentFailure(readAlong: true, hasListenSentences: true) == .unmappedText)
    }
    #endif

    // MARK: 3. LargePDF Viewport Page Calculation

    @Test("LargePDF viewport calculation picks the dominant visible page, not preloaded edge cells")
    func largePDFViewportFrames() {
        // Page 0 mostly off-screen (100pt visible), Page 1 fills 688pt, Page 2 peeks in by 12pt.
        let frames: [(index: Int, minY: CGFloat, maxY: CGFloat)] = [
            (0, -700, 100),
            (1, 112, 800),
            (2, 812, 1612),
        ]
        #expect(LargePDF.visiblePage(frames: frames, viewportHeight: 800) == 1)

        // Equal visible overlap breaks tie toward the page closer to viewport center.
        let tied: [(index: Int, minY: CGFloat, maxY: CGFloat)] = [
            (3, -100, 200),
            (4, 300, 600),
        ]
        #expect(LargePDF.visiblePage(frames: tied, viewportHeight: 800) == 4)

        // Empty or invalid viewport yields nil.
        #expect(LargePDF.visiblePage(frames: [], viewportHeight: 800) == nil)
        #expect(LargePDF.visiblePage(frames: frames, viewportHeight: 0) == nil)
        #expect(LargePDF.visiblePage(frames: [(1, -300, 0), (2, 800, 1200)], viewportHeight: 800) == nil)
    }

    @Test("LargePDF keeps a fully visible short final page as the reading position")
    func largePDFShortFinalPage() {
        let atEnd: [(index: Int, minY: CGFloat, maxY: CGFloat)] = [(8, -50, 640), (9, 652, 780)]
        let approachingEnd: [(index: Int, minY: CGFloat, maxY: CGFloat)] = [(8, 0, 740), (9, 752, 880)]
        #expect(LargePDF.visiblePage(frames: atEnd, viewportHeight: 800, lastPage: 9) == 9)
        #expect(LargePDF.visiblePage(frames: approachingEnd, viewportHeight: 800, lastPage: 9) == 8)
    }

    @Test("LargePDF geometry calculation handles mixed page sizes and scroll offsets")
    func largePDFViewportScrollOffset() {
        let sizes = [
            CGSize(width: 600, height: 800), // height at width 300 = 400
            CGSize(width: 800, height: 400), // height at width 300 = 150
            CGSize(width: 600, height: 900), // height at width 300 = 450
        ]
        // Page 0: [12, 412], Page 1: [424, 574], Page 2: [586, 1036]
        #expect(LargePDF.visiblePage(
            scrollOffset: 0, viewportHeight: 500, pageSizes: sizes, width: 300, spacing: 12, topPadding: 12
        ) == 0)
        #expect(LargePDF.visiblePage(
            scrollOffset: 520, viewportHeight: 500, pageSizes: sizes, width: 300, spacing: 12, topPadding: 12
        ) == 2)
    }

    // MARK: 4. ReadingPlaces Anchor Migration & Restore

    @Test("ReadingAnchor restores exact revisions, relocates across small edits, and falls back gracefully")
    func anchorRestoreAndEdits() throws {
        let original = """
        First paragraph sets the scene in Lisbon with yellow trams climbing steep hills.
        Second paragraph describes the river Tagus shimmering below the old castle walls at dawn.
        Third paragraph concludes the morning walk near the harbor.
        """
        let targetPhrase = "river Tagus shimmering"
        let range = try #require(original.range(of: targetPhrase))
        let offset = range.lowerBound.utf16Offset(in: original)
        let anchor = try #require(ReadingAnchor.capture(in: original, offset: offset))

        // Unchanged text -> exact revision.
        let exact = anchor.resolve(in: original)
        #expect(exact.strategy == .exactRevision)
        #expect(exact.offset == offset)

        // Leading insertion shifts offsets -> snippet anchor relocates onto the same phrase.
        let prepended = "Added preface that shifts all downstream character offsets by many bytes.\n" + original
        let shifted = anchor.resolve(in: prepended)
        #expect(shifted.strategy == .snippetAnchor)
        let newRange = try #require(prepended.range(of: targetPhrase))
        let expectedShiftedOffset = newRange.lowerBound.utf16Offset(in: prepended)
        #expect(abs(shifted.offset - expectedShiftedOffset) <= 2)

        // Small edit inside the tail of the snippet -> half-snippet matching still relocates.
        let lightlyEdited = original.replacingOccurrences(of: "castle walls at dawn", with: "stone battlements")
        let partial = anchor.resolve(in: lightlyEdited)
        #expect(partial.strategy == .snippetAnchor)
        #expect(abs(partial.offset - offset) <= 2)

        // Total rewrite -> bounded fallback.
        let rewritten = "Completely different short text."
        let fallback = anchor.resolve(in: rewritten, fallbackFraction: 0.5)
        #expect(fallback.strategy == .fallback)
        #expect((0...rewritten.utf16.count).contains(fallback.offset))
    }

    @Test("Legacy ReadingPlaces checkpoints decode cleanly and migrate to revision-aware anchors")
    func legacyMigrationAndFileReaderRestore() async throws {
        let docText = "Alpha opening line.\nBeta middle passage that we want to return to later.\nGamma closing line."
        let betaOffset = try #require(docText.range(of: "Beta middle passage")).lowerBound.utf16Offset(in: docText)
        let itemID = UUID()

        // Legacy JSON encoded without `anchor` (`[UUID: ReadingPlace]` encodes as alternating JSON array).
        let legacyJSON = """
        {
          "places": [
            "\(itemID.uuidString)",
            {
              "spot": { "doc": { "scroll": 0.25, "cursor": \(betaOffset) } },
              "at": 700000000
            }
          ]
        }
        """
        var places = try JSONDecoder().decode(ReadingPlaces.self, from: Data(legacyJSON.utf8))
        #expect(places.places[itemID]?.anchor == nil)
        #expect(places.places[itemID]?.resolve(in: docText).offset == betaOffset)

        let maybeMigrated = places.migrate(itemID, text: docText)
        let migrated = try #require(maybeMigrated)
        #expect(migrated.anchor != nil)
        #expect(migrated.anchor?.contentHash == ReadingAnchor.hash(docText))

        // After migrating, editing earlier text still lands on "Beta middle passage".
        let editedDoc = "New intro paragraph.\n" + docText
        let relocated = migrated.resolve(in: editedDoc)
        #expect(relocated.strategy == .snippetAnchor)
        let editedBeta = try #require(editedDoc.range(of: "Beta middle passage")).lowerBound.utf16Offset(in: editedDoc)
        #expect(abs(relocated.offset - editedBeta) <= 2)

        // End-to-end FileReader checkpoint persistence & restore via ReaderModel+Checkpoints.
        let store = MemoryBlobStore()
        let key = try ContentRootKey.generate()
        let vault = ReaderVault(store: store, rootKey: key)
        let model = ReaderModel(vault: vault, listen: ListenController(engine: FakeSpeechEngine()))
        model.places = ReadingPlaceBook(store: store, rootKey: key)

        let fileItem = try await vault.importFile(Data(docText.utf8), filename: "Notes.txt")
        let document = try await model.document(of: fileItem.id)
        model.rememberFilePlace(
            itemID: fileItem.id,
            document: document,
            listenText: docText,
            offset: betaOffset,
            fraction: Double(betaOffset) / Double(docText.utf16.count)
        )
        // Wait briefly for the background Task in remember(_:listen:anchor:for:) to write to held store.
        for _ in 0..<40 {
            if await model.places?.place(of: fileItem.id) != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let opening = try #require(await model.fileOpening(for: fileItem, document: document, listenText: docText))
        #expect(opening.strategy == .exactRevision)
        #expect(opening.offset == betaOffset)
    }
}
