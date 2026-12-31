#if DEBUG
import CoreText
import Foundation
import PDFKit
import TotalityUI

extension ReaderModel {
    /// Seeds the approved mockup's sample book (`The Living Mountain`) in memory only.
    public func applyDebugSample(at route: String?, showsFrontPage: Bool = false, bookState: String = "sample") {
        debugBookRoute = nil
        debugBookState = bookState
        applyDebugSample()
        if showsFrontPage { applyDebugFrontPage() }
        if let route { applyDebugRoute(route) }
    }

    /// What the Reader's front page and folder mockups list.
    func applyDebugFrontPage() {
        let now = Date()
        var opened: [UUID: Date] = [:]
        var items: [ReaderItem] = []
        var folders: [ReaderItem] = []
        func id(_ number: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number))! }
        @discardableResult func add(
            _ number: Int, _ title: String, _ mime: String?, daysAgo: Int, kind: ReaderItem.Kind = .file,
            in folder: UUID? = nil, scene: String? = nil, detail: String? = nil
        ) -> UUID {
            let date = now.addingTimeInterval(-86_400 * Double(daysAgo))
            let item = ReaderItem(id: id(number), kind: kind, title: title, mime: mime, byteCount: 1_000,
                                  createdAt: date, updatedAt: date, listenPosition: 0, folderID: folder)
            if kind == .folder { folders.append(item) } else { items.append(item) }
            if kind != .folder { opened[item.id] = date }
            if let scene { DebugSampleAssets.sceneOverrides[item.id.uuidString] = scene }
            sampleDetails[item.id] = detail
            return item.id
        }
        let trip = Self.debugFolderID
        folders.append(ReaderItem(id: trip, kind: .folder, title: "Uintas trip", mime: nil, byteCount: 0,
                                  createdAt: now.addingTimeInterval(-86_400 * 3), updatedAt: now.addingTimeInterval(-86_400 * 3),
                                  listenPosition: 0))
        sampleDetails[trip] = "596 files"
        add(110, "Packing notes", nil, daysAgo: 1, kind: .note)
        add(105, "Backcountry permit", "application/pdf", daysAgo: 2, detail: "PDF · 4 marks")
        opened[id(105)] = nil
        sampleDriveIDs = [add(111, "Budget 2027", ReadableText.wordMime, daysAgo: 4,
                              detail: "Google Drive · Not end-to-end encrypted")]
        add(112, "Avalanche Essentials", ReadableText.epubMime, daysAgo: 5, scene: "storm1")
        opened[id(112)] = nil
        add(101, "The Living Mountain", ReadableText.epubMime, daysAgo: 6, scene: "dawn1")
        add(113, "Desert Solitaire", ReadableText.epubMime, daysAgo: 7, scene: "pine1")
        add(114, "Arctic Dreams", ReadableText.epubMime, daysAgo: 8, scene: "night1")
        add(115, "The Snow Leopard", ReadableText.epubMime, daysAgo: 9, scene: "lake4")
        add(120, "Maps", nil, daysAgo: 1, kind: .folder, in: trip, detail: "41 files")
        add(121, "Backcountry permit", "application/pdf", daysAgo: 2, in: trip)
        add(122, "Packing notes", nil, daysAgo: 3, kind: .note, in: trip)
        add(123, "naomi-ridge.jpg", "image/jpeg", daysAgo: 4, in: trip)
        add(124, "costs.xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", daysAgo: 5, in: trip)
        // Files in the trip folder aren't books to put on the shelf.
        for number in 121...124 { opened[id(number)] = nil }
        library = ReaderLibrary(items: items, folders: folders, opened: opened)
        sampleDetails[Self.sampleJournalID] = "Today, 214 words"
        journalLoaded = true
        isSynced = true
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

    init(locked: Bool, drawing: Bool = false) {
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
        if let start = mark("Store food", .red)?.spots.first?.rects.first?.rect,
           let end = mark("trailhead.", .red)?.spots.first?.rects.last?.rect {
            let bounds = CGRect(x: 22, y: end.minY - 6, width: 316, height: start.maxY - end.minY + 12)
            let oval = (0...64).map { step in
                let angle = Double(step) * .pi / 32
                return CGPoint(x: bounds.midX + bounds.width / 2 * cos(angle), y: bounds.midY + bounds.height / 2 * sin(angle))
            }
            _ = marks.add(.ink(InkStroke(points: oval, width: InkStroke.thin), on: drawing ? 0 : 3, color: .red))
        }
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
