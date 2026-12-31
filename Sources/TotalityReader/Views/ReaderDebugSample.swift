#if DEBUG
import CoreText
import Foundation
import PDFKit
import TotalityUI

extension ReaderModel {
    /// Seeds the approved mockup's sample book (`The Living Mountain`) in memory only.
    public func applyDebugSample(at route: String?) {
        applyDebugSample()
        if let route { applyDebugRoute(route) }
    }

    public func applyDebugSample() {
        skipsAutomaticLoad = true
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000101")!
        let item = ReaderItem(
            id: id,
            kind: .file,
            title: "The Living Mountain",
            mime: "application/epub+zip",
            byteCount: 1_240_000,
            createdAt: Date(),
            updatedAt: Date(),
            listenPosition: 0
        )
        library = ReaderLibrary(items: [item], folders: [])
        isHomeSample = true
        homePlace = "Page 41 of 114"
        homePlaceID = id
        homeReadingFraction = 41.0 / 114
        showingSavedCopy = false
        libraryRefreshFailed = false
        phase = .ready
        DebugSampleAssets.readerHeroBackground = "pine4"
        DebugSampleAssets.readerCoverScene = "dawn1"
    }
}

/// The permit the marking mockups show, with invented marks.
@MainActor
struct DebugPDF {
    static let routes: Set<String> = ["pdf", "pdf-lock", "draw", "marks", "note", "m-sel"]
    static let camp = "Camp at least 200 feet from lakes, streams and trails."
    static let stove = "Use a stove in all other areas"
    static let words = "The spot by Naomi is too close. Let’s use the bench above it."

    let item: ReaderItem
    let file: ReaderFile
    var marks: ReaderMarks

    init(locked: Bool) {
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000105")!
        let now = Date()
        item = ReaderItem(
            id: id, kind: .file, title: "Backcountry permit", mime: "application/pdf", byteCount: 1_000,
            createdAt: now, updatedAt: now, listenPosition: 0)
        let data = Self.pdf(password: locked ? "sample" : nil)
        file = ReaderFile(data: data)
        marks = ReaderMarks(item: id)
        guard !locked, let document = PDFDocument(data: data) else { return }
        func mark(_ phrase: String, _ color: ReaderMark.Color) -> ReaderMark? {
            // A phrase can wrap, so it's found by its first and last words on the page.
            guard let page = document.page(at: 0), let text = page.string else { return nil }
            guard let range = DebugPDF.range(of: phrase, in: text), let selection = page.selection(for: range) else { return nil }
            return PDFMarks.mark(.highlight, color, of: selection, in: document)
        }
        if var note = mark(Self.camp, .yellow) {
            note.kind = .comment
            note.body = Self.words
            _ = marks.add(note, as: UUID())
            for reply in ["Agreed, the bench is flatter.", "I’ll mark it on the map."] {
                _ = marks.add(ReaderMark(
                    kind: .comment, color: note.color, spots: note.spots, passage: note.passage, body: reply,
                    parent: note.id), as: UUID())
            }
        }
        if let stove = mark(Self.stove, .blue) { _ = marks.add(stove, as: UUID()) }
        let ring = (0...40).map { step in
            let turn = Double(step) / 40 * 2 * .pi
            return CGPoint(x: 180 + 90 * cos(turn), y: 440 + 30 * sin(turn))
        }
        _ = marks.add(.ink(InkStroke(points: ring, width: InkStroke.thin), on: 2, color: .red), as: UUID())
    }

    /// Where a phrase is in a page's words, however its lines wrapped.
    static func range(of phrase: String, in text: String) -> NSRange? {
        let pattern = phrase.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: "\\s+")
        return text.range(of: pattern, options: .regularExpression).map { NSRange($0, in: text) }
    }

    private static func pdf(password: String?) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 360, height: 500)
        let info = password.map {
            [kCGPDFContextUserPassword as String: $0, kCGPDFContextOwnerPassword as String: $0] as CFDictionary
        }
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, info)
        else { return Data() }
        let rules = """
            Groups are limited to 14 people. \(camp)

            Fires are not allowed above 10,000 feet. \(stove) when a fire order is in effect.

            Store food in a hard-sided canister or hang it 12 feet up. Rangers may check at the trailhead.

            This permit covers the dates shown. Carry a copy and show it when asked.
            """
        for page in 1...4 {
            context.beginPDFPage(nil)
            let words = NSAttributedString(
                string: page == 1 ? "Backcountry permit\nHigh Uintas Wilderness · 6 people · 3 nights\n\n" + rules : rules,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String):
                    CTFontCreateWithName("GeistSerif-Regular" as CFString, 14, nil)])
            let setter = CTFramesetterCreateWithAttributedString(words)
            let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box.insetBy(dx: 28, dy: 28), transform: nil), nil)
            CTFrameDraw(frame, context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
#endif
