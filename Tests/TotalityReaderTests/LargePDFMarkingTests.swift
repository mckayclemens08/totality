import CoreText
import Foundation
import PDFKit
import Testing
import TotalityCore
@testable import TotalityReader

@MainActor
struct LargePDFMarkingTests {
    private let password = "made-up-pdf-word"

    /// One page with a line of words, locked when asked.
    private func pdf(locked: Bool = false) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let info = locked
            ? [kCGPDFContextUserPassword as String: password, kCGPDFContextOwnerPassword as String: password] as CFDictionary
            : nil
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, info))
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 20, y: 100)
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
            string: "Keep the canister shut",
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])), context)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    @Test func draggingOverALargePagesWordsMarksThemOnThatPage() async throws {
        let large = try #require(LargePDF(try pdf()))
        let text = try #require(large.textPage(0))
        var record = ReaderMarks(item: UUID())
        let session = MarkingSession { change in
            change(&record)
            return record.shown
        }
        session.isMarking = true
        session.tool = .highlight
        let drag = [CGPoint(x: 21, y: 104), CGPoint(x: 190, y: 104)]
        await session.dragged(drag, page: 7, words: text.page)
        session.underlines = true
        await session.dragged(drag, page: 7, words: text.page)
        #expect(session.marks.map(\.mark.kind) == [.highlight, .underline])
        #expect(session.marks.allSatisfy { $0.mark.passage.contains("canister") && $0.mark.spots.map(\.page) == [7] })
    }

    @Test func marksSitOnALargePageAsItIsShown() throws {
        let large = try #require(LargePDF(try pdf()))
        let spot = PageSpot(page: 0, rects: [MarkRect(CGRect(x: 20, y: 100, width: 50, height: 10))])
        var record = ReaderMarks(item: UUID())
        _ = record.add(ReaderMark(kind: .underline, color: .blue, spots: [spot], passage: "Keep"))
        _ = record.add(.ink(InkStroke(points: [CGPoint(x: 0, y: 200), CGPoint(x: 100, y: 200)], width: 2), on: 0, color: .red))
        _ = record.add(.typed("Bring it", at: CGRect(x: 10, y: 10, width: 80, height: 20), on: 0, color: .red))
        _ = record.add(ReaderMark(kind: .comment, color: .yellow, spots: [spot], passage: "Keep", body: "Why"))
        // Twice as wide as the page, so everything doubles and is measured from the top.
        let shown = LargePageMarks(record.shown, page: 0, to: large.viewTransform(page: 0, width: 400))
        #expect(shown.fills.map(\.rect) == [CGRect(x: 40, y: 198, width: 100, height: 2), CGRect(x: 40, y: 180, width: 100, height: 20)])
        #expect(shown.lines.map(\.points) == [[CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 0)]])
        #expect(shown.lines.first?.width == 4)
        #expect(shown.words.map(\.text) == ["Bring it"] && shown.words.first?.size == 28)
        #expect(shown.notes.count == 1)
        #expect(LargePageMarks(record.shown, page: 1, to: .identity).fills.isEmpty)
    }

    @Test func aLockedPDFsWordsAreReadOnlyOnceItIsOpened() async throws {
        let vault = ReaderVault(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        let data = try pdf(locked: true)
        let id = try await vault.importFile(data, filename: "permit.pdf").id
        await #expect(throws: ReaderError.passwordProtected) { try await vault.text(of: id) }
        await vault.keepOpen(password, for: id)
        #expect(try await vault.text(of: id).contains("canister"))
        #expect(PDFSource.open(try await vault.file(of: id), wholeLimit: 1)?.isLocked == false)
        await vault.close()
    }
}

@MainActor
struct MarkingSampleTests {
    @Test func marksOpensTheSharedPermitAndExportsItsAnnotations() throws {
        #expect(!ReaderModel.writingRoutes.contains("marks"))
        #expect(ReaderModel.writingRoutes.contains("doc-marks"))
        #expect(DebugPDF.routes.contains("marks"))
        let sample = DebugPDF(locked: false, shared: true)
        let marks = sample.marks.shown
        let rows = marks.listed
        #expect(rows.map { $0.mark.color } == [.yellow, .blue, .red])
        #expect(rows.map { sample.author($0) } == [.person("Dana"), .mine, .person("Sam")])
        #expect(rows.map { sample.byline($0) } == ["Dana, 9:14 AM", "You · just me", "Sam, yesterday"])
        let first = try #require(rows.first)
        #expect(marks.replies(to: first.mark.id).count == 2)
        #expect(rows.last?.title == "Drawing, page 3")
        let original = try ReadableText.whole(sample.file)
        let data = try #require(MarkedCopyMaker.pdf(original, marks: marks, password: nil))
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.page(at: 0)?.annotations.isEmpty == false)
        #expect(pdf.page(at: 2)?.annotations.isEmpty == false)
    }

    @Test func theSamplesMarksAreOnItsWordsAndItsLockedCopyStaysShut() throws {
        let sample = DebugPDF(locked: false)
        #expect(sample.marks.shown.listed.map(\.title).contains(DebugPDF.words))
        // A passage keeps the page's line breaks.
        #expect(sample.marks.shown.contains { $0.mark.passage.split(whereSeparator: \.isWhitespace).joined(separator: " ").hasPrefix("Use a stove") })
        #expect(sample.marks.shown.contains { $0.mark.stroke != nil && $0.mark.spots.map(\.page) == [2] })
        #expect(PDFSource.open(DebugPDF(locked: true).file)?.isLocked == true)
    }
}

extension LargePDFMarkingTests {
    @Test func aPageAtATimeCopyKeepsThePDFPassword() async throws {
        let bytes = try pdf(locked: true)
        let source = try #require(LargePDF(bytes))
        #expect(source.unlock(password))
        let missing = await MarkedCopyMaker.largePDF(source, marks: [], password: nil)
        #expect(missing == nil)
        let result = await MarkedCopyMaker.largePDF(source, marks: [], password: password)
        let data = try #require(result)
        let copy = try #require(PDFDocument(data: data))
        #expect(copy.isLocked)
        #expect(copy.unlock(withPassword: password))
        #expect(copy.string?.contains("canister") == true)
    }
}
