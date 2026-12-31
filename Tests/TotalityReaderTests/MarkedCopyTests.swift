import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import TotalityReader

@MainActor
struct MarkedCopyTests {
    private func blank(width: CGFloat = 200, height: CGFloat = 200) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: width, height: height)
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

extension MarkedCopyTests {
    @Test func largeCopyHonorsMemoryLimitAndKeepsPagesAndNotes() async throws {
        let original = try #require(PDFDocument(data: blank()))
        let second = try #require(PDFDocument(data: blank(width: 320, height: 420))?.page(at: 0))
        second.setBounds(CGRect(x: 0, y: 0, width: 200, height: 200), for: .cropBox)
        original.insert(second, at: 1)
        let bytes = try #require(original.dataRepresentation())
        let source = try #require(LargePDF(bytes))
        let spot = PageSpot(page: 1, rects: [MarkRect(CGRect(x: 10, y: 32, width: 70, height: 14))])
        let note = version(ReaderMark(kind: .comment, spots: [spot], passage: "Permits", body: "Bring two"))
        let limited = await MarkedCopyMaker.largePDF(source, marks: [note], password: nil, budget: 1)
        #expect(limited == nil)
        let result = await MarkedCopyMaker.largePDF(source, marks: [note], password: nil)
        let data = try #require(result)
        let copy = try #require(PDFDocument(data: data))
        #expect(copy.pageCount == 3)
        #expect(copy.page(at: 1)?.bounds(for: .mediaBox).width == 320)
        #expect(copy.page(at: 1)?.bounds(for: .mediaBox).height == 420)
        #expect(copy.page(at: 1)?.bounds(for: .cropBox).width == 200)
        #expect(copy.string?.contains("Bring two") == true)
        #expect(source.pageCount == 2)
    }

    @Test func menuExplainsWhenTheDestinationDoesNotFit() {
        let size = ReaderFile.wholeLimit + 1
        let file = ReaderItem(id: UUID(), kind: .file, title: "Permit", mime: "application/pdf",
                              byteCount: size, createdAt: Date(), updatedAt: Date(), listenPosition: 0)
        #expect(MarkedCopy.tooLarge(file, budget: size - 1))
        #expect(!MarkedCopy.tooLarge(file, budget: size))
        #expect(MarkedCopy.title(tooLarge: true).contains("Too large"))
        #expect(MarkedCopy.title(tooLarge: false) == "Save a copy with marks")
    }
}
