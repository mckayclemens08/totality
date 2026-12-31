import CoreText
import Foundation
import PDFKit
import SwiftUI
import TotalityUI
import UniformTypeIdentifiers

/// A new PDF carrying this person's marks, for saving outside Totality. The kept file isn't touched.
struct MarkedCopy: FileDocument, Equatable {
    static let readableContentTypes = [UTType.pdf]
    var data: Data
    var name: String

    init(data: Data, title: String) {
        self.data = data
        name = (title as NSString).deletingPathExtension + " (with marks).pdf"
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        name = ""
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
enum MarkedCopyMaker {
    /// A note and its replies are one note in the copy.
    private static func whole(_ marks: [ReaderMarks.Version]) -> [ReaderMarks.Version] {
        marks.map { version in
            var version = version
            let replies = marks.replies(to: version.mark.id).compactMap(\.mark.body)
            if version.mark.parent == nil, !replies.isEmpty {
                version.mark.body = ([version.mark.body ?? ""] + replies).joined(separator: "\n\n")
            }
            return version
        }
    }

    /// The PDF with the marks added. A locked one stays locked with the same password.
    static func pdf(_ original: Data, marks: [ReaderMarks.Version], password: String?) -> Data? {
        guard let document = PDFDocument(data: original) else { return nil }
        let locked = document.isEncrypted && document.isLocked
        if locked, !(password.map { document.unlock(withPassword: $0) } ?? false) { return nil }
        PDFMarks.show(whole(marks), on: document)
        guard locked, let password else { return document.dataRepresentation() }
        return document.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: password, PDFDocumentWriteOption.ownerPasswordOption: password,
        ])
    }

    private static let page = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let margin: CGFloat = 54

    /// A doc or book set out as PDF pages, with its highlights and notes on the words. Notes whose words are
    /// gone are written out at the end.
    static func pdf(reading text: String, marks: [ReaderMarks.Version]) -> Data? {
        let marks = whole(marks).filter { $0.mark.parent == nil }
        let lost = marks.filter { $0.mark.anchor?.locate(in: text) == nil }
        var all = text
        if !lost.isEmpty {
            all += "\n\nMarks whose words are gone\n"
            all += lost.map { [$0.mark.passage, $0.mark.body ?? ""].filter { !$0.isEmpty }.joined(separator: "\n") }
                .joined(separator: "\n\n")
        }
        let styled = NSAttributedString(string: all, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("GeistSerif-Regular" as CFString, 12, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): pdfHighlightTheme.textPrimary.platformColor.cgColor,
        ])
        let setter = CTFramesetterCreateWithAttributedString(styled)
        let output = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: output), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        var lines: [(page: Int, range: NSRange, line: CTLine, origin: CGPoint)] = []
        var from = 0
        var number = 0
        repeat {
            let area = page.insetBy(dx: margin, dy: margin)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: from, length: 0), CGPath(rect: area, transform: nil), nil)
            context.beginPDFPage(nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
            let set = CTFrameGetLines(frame) as? [CTLine] ?? []
            var origins = [CGPoint](repeating: .zero, count: set.count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            for (line, origin) in zip(set, origins) {
                let range = CTLineGetStringRange(line)
                lines.append((number, NSRange(location: range.location, length: range.length), line,
                              CGPoint(x: area.minX + origin.x, y: area.minY + origin.y)))
            }
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { break }
            from += visible.length
            number += 1
        } while from < styled.length
        context.closePDF()

        guard let document = PDFDocument(data: output as Data) else { return nil }
        let placed = marks.compactMap { version -> ReaderMarks.Version? in
            guard let range = version.mark.anchor?.locate(in: text) else { return nil }
            var spots: [PageSpot] = []
            for line in lines {
                let part = NSIntersectionRange(line.range, range)
                guard part.length > 0 else { continue }
                var ascent: CGFloat = 0, descent: CGFloat = 0
                _ = CTLineGetTypographicBounds(line.line, &ascent, &descent, nil)
                let start = CTLineGetOffsetForStringIndex(line.line, part.location, nil)
                let end = CTLineGetOffsetForStringIndex(line.line, NSMaxRange(part), nil)
                let rect = MarkRect(CGRect(x: line.origin.x + start, y: line.origin.y - descent,
                                           width: end - start, height: ascent + descent))
                if let at = spots.firstIndex(where: { $0.page == line.page }) {
                    spots[at].rects.append(rect)
                } else {
                    spots.append(PageSpot(page: line.page, rects: [rect]))
                }
            }
            var version = version
            version.mark.spots = spots
            return version
        }
        PDFMarks.show(placed, on: document)
        return document.dataRepresentation()
    }
}
