import CoreText
import Foundation
import PDFKit
import SwiftUI
import TotalityUI
import UniformTypeIdentifiers
#if os(iOS)
import Darwin
#endif

/// A new PDF carrying this person's marks, for saving outside Totality. The kept file isn't touched.
struct MarkedCopy: FileDocument, Equatable {
    static var outputBudget: Int {
        #if os(iOS)
        // Leave room for Quartz, the exporter and the visible reader.
        min(Int(os_proc_available_memory() / 4), 512 * 1024 * 1024)
        #else
        512 * 1024 * 1024
        #endif
    }

    static func tooLarge(_ item: ReaderItem, budget: Int = outputBudget) -> Bool {
        item.mime == "application/pdf" && item.byteCount > ReaderFile.wholeLimit && item.byteCount > budget
    }

    static func title(tooLarge: Bool) -> String {
        tooLarge ? "Too large to save a copy with marks" : "Save a copy with marks"
    }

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

    /// Flatten each page and its marks directly into the destination. A PDF note icon by itself
    /// loses the conversation when flattened, so include the complete threads as text at the end.
    static func largePDF(_ source: LargePDF, marks: [ReaderMarks.Version], password: String?,
                         budget: Int = MarkedCopy.outputBudget, exceeded: () -> Void = {}) async -> Data? {
        guard !source.isLocked, !source.encrypted || password != nil, budget > 0 else { return nil }
        let info = password.map {
            [kCGPDFContextUserPassword as String: $0, kCGPDFContextOwnerPassword as String: $0] as CFDictionary
        }
        let output = PDFExporter.Output(limit: budget)
        defer { if output.exceedsLimit { exceeded() } }
        var box = page
        guard let consumer = output.consumer(),
              let context = CGContext(consumer: consumer, mediaBox: &box, info) else { return nil }
        let threads = whole(marks)
        let byPage = Dictionary(grouping: threads.flatMap { version in
            version.mark.spots.map { (version.mark, $0) }
        }, by: { $0.1.page })
        for index in 0..<source.pageCount {
            guard !Task.isCancelled, !output.exceedsLimit else { return nil }
            #if os(iOS)
            guard os_proc_available_memory() > ReaderFile.wholeLimit else {
                exceeded()
                return nil
            }
            #endif
            let drawn = autoreleasepool {
                guard var boxes = source.copyBoxes(of: index) else { return false }
                context.beginPDFPage([
                    kCGPDFContextMediaBox as String: Data(bytes: &boxes.media, count: MemoryLayout<CGRect>.size),
                    kCGPDFContextCropBox as String: Data(bytes: &boxes.crop, count: MemoryLayout<CGRect>.size),
                ] as CFDictionary)
                defer { context.endPDFPage() }
                guard source.drawForCopy(index, into: context) else { return false }
                for (mark, spot) in byPage[index] ?? [] {
                    draw(mark, at: spot, into: context)
                }
                return true
            }
            guard drawn else { return nil }
            await Task.yield()
        }
        let notes = threads.listed.compactMap { version -> String? in
            let mark = version.mark
            guard mark.kind == .comment, let body = mark.body else { return nil }
            return "Page \((mark.spots.first?.page ?? 0) + 1) · \(mark.passage.readerQuote)\n\(body)"
        }
        if !notes.isEmpty {
            guard let appendix = pdf(reading: notes.joined(separator: "\n\n"), marks: []),
                  let document = PDFDocument(data: appendix) else { return nil }
            for index in 0..<document.pageCount {
                guard let sheet = document.page(at: index), !output.exceedsLimit else { return nil }
                context.beginPDFPage(nil)
                sheet.draw(with: .mediaBox, to: context)
                context.endPDFPage()
            }
        }
        context.closePDF()
        guard !output.exceedsLimit, !Task.isCancelled else { return nil }
        return output.data
    }

    /// The range-backed PDF has no PDFKit page to attach annotations to.
    private static func draw(_ mark: ReaderMark, at spot: PageSpot, into context: CGContext) {
        guard mark.parent == nil else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let ink = PDFMarks.ink(mark.color).platformColor.cgColor
        switch mark.kind {
        case .ink:
            guard let stroke = mark.stroke, !stroke.points.isEmpty else { return }
            context.setStrokeColor(ink)
            context.setLineWidth(stroke.width)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addLines(between: stroke.points)
            context.strokePath()
        case .text:
            guard let box = spot.rects.first?.rect, let body = mark.body else { return }
            let words = NSAttributedString(string: body, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Geist-Regular" as CFString, 14, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
            ])
            let setter = CTFramesetterCreateWithAttributedString(words)
            context.textMatrix = .identity
            CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box, transform: nil), nil), context)
        case .highlight, .comment, .underline:
            context.setBlendMode(.multiply)
            context.setFillColor(PDFMarks.token(mark.color, kind: mark.kind).platformColor.cgColor)
            for rect in spot.rects {
                var box = rect.rect
                if mark.kind == .underline { box.size.height = InkStroke.thin }
                context.fill(box)
            }
        }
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
