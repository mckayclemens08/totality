import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import TotalityReader

@MainActor
struct MarkedCopyTests {
    private func blank() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private func version(_ mark: ReaderMark) -> ReaderMarks.Version {
        var marks = ReaderMarks(item: UUID())
        marks.add(mark)
        return marks.shown[0]
    }

    @Test func aCopyCarriesTheMarksAndTheOriginalIsUnchanged() throws {
        let original = blank()
        let kept = Data(original)
        let spot = PageSpot(page: 0, rects: [MarkRect(CGRect(x: 20, y: 20, width: 80, height: 14))])
        let mark = version(ReaderMark(kind: .highlight, spots: [spot], passage: "words"))
        let copy = try #require(MarkedCopyMaker.pdf(original, marks: [mark], password: nil))
        #expect(original == kept)
        #expect(copy != original)
        let page = try #require(PDFDocument(data: copy)?.page(at: 0))
        #expect(page.annotations.contains { $0.type == "Highlight" })
    }

    @Test func readingTextBecomesAPDFWithItsHighlightAndItsLostNotes() throws {
        let text = "The north ridge is the easier way up."
        let anchor = try #require(TextAnchor(NSRange(location: 4, length: 11), in: text))
        let held = version(ReaderMark(kind: .highlight, spots: [], passage: anchor.quote, anchor: anchor))
        let gone = version(ReaderMark(
            kind: .comment, spots: [], passage: "a sentence since removed", body: "ask about this",
            anchor: TextAnchor(NSRange(location: 0, length: 24), in: "a sentence since removed")))
        let copy = try #require(MarkedCopyMaker.pdf(reading: text, marks: [held, gone]))
        let document = try #require(PDFDocument(data: copy))
        #expect(document.page(at: 0)?.annotations.filter { $0.type == "Highlight" }.count == 1)
        #expect(document.string?.contains("ask about this") == true)
    }
}
