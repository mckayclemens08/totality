import PDFKit
import TotalityUI

#if canImport(UIKit)
private typealias PlatformPath = UIBezierPath
#else
private typealias PlatformPath = NSBezierPath
#endif

/// Marks as they sit on PDF pages. They're drawn on the open copy in memory, which is never written back,
/// so the kept file stays byte for byte as it came.
@MainActor
enum PDFMarks {
    /// Marks our own annotations, so the file's are left alone.
    static let owner = "totality.mark"

    nonisolated static func token(_ color: ReaderMark.Color, kind: ReaderMark.Kind) -> ColorToken {
        // Pages keep their own light colours in dark mode.
        return highlight(color, kind: kind, theme: pdfHighlightTheme)
    }

    nonisolated static func highlight(_ color: ReaderMark.Color, kind: ReaderMark.Kind = .highlight, theme: Theme) -> ColorToken {
        return switch color {
        case .yellow: theme.highlightYellow
        case .blue: kind == .underline ? ContentTone.purple : theme.highlightBlue
        case .pink: theme.highlightPink
        case .green: kind == .underline ? ContentTone.green : theme.highlightGreen
        case .red: kind == .highlight || kind == .comment ? theme.highlightPink : ContentTone.redInk
        case .purple: kind == .highlight || kind == .comment ? theme.highlightBlue : ContentTone.purple
        }
    }

    /// The pen, bar and dot colour: stronger than a highlighter.
    static func ink(_ color: ReaderMark.Color) -> ColorToken {
        switch color {
        case .yellow: pdfHighlightTheme.highlightYellow
        case .blue: pdfHighlightTheme.highlightBlue
        case .pink: pdfHighlightTheme.highlightPink
        case .green: ContentTone.green
        case .red: ContentTone.redInk
        case .purple: ContentTone.purple
        }
    }

    /// The annotations that show one mark on one page. A note on words shows as a highlight with a small
    /// note beside it; replies show nothing of their own.
    static func annotations(for mark: ReaderMark, on spot: PageSpot) -> [PDFAnnotation] {
        guard mark.parent == nil else { return [] }
        let color = token(mark.color, kind: mark.kind).platformColor
        switch mark.kind {
        case .highlight, .underline:
            return spot.rects.map { rect in
                let annotation = PDFAnnotation(
                    bounds: rect.rect, forType: mark.kind == .underline ? .underline : .highlight, withProperties: nil)
                annotation.color = color
                return annotation
            }
        case .ink:
            guard let stroke = mark.stroke, let first = stroke.points.first else { return [] }
            let bounds = stroke.bounds
            let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
            // A path is measured from the annotation's own corner.
            let at = { (point: CGPoint) in CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY) }
            let path = PlatformPath()
            path.move(to: at(first))
            for point in stroke.points {
                #if canImport(UIKit)
                path.addLine(to: at(point))
                #else
                path.line(to: at(point))
                #endif
            }
            let border = PDFBorder()
            border.lineWidth = stroke.width
            annotation.border = border
            annotation.color = ink(mark.color).platformColor
            annotation.add(path)
            return [annotation]
        case .text:
            guard let rect = spot.rects.first else { return [] }
            let annotation = PDFAnnotation(bounds: rect.rect, forType: .freeText, withProperties: nil)
            annotation.contents = mark.body
            annotation.font = .systemFont(ofSize: 14)
            annotation.fontColor = ink(mark.color).platformColor
            annotation.color = .clear
            return [annotation]
        case .comment:
            var made = spot.rects.map { rect in
                let annotation = PDFAnnotation(bounds: rect.rect, forType: .highlight, withProperties: nil)
                annotation.color = color
                return annotation
            }
            if let first = spot.rects.first {
                let note = PDFAnnotation(
                    bounds: CGRect(x: first.rect.maxX, y: first.rect.maxY - 8, width: 16, height: 16),
                    forType: .text, withProperties: nil)
                note.contents = mark.body
                note.color = color
                made.append(note)
            }
            return made
        }
    }

    private static func distance(_ point: CGPoint, from start: CGPoint, to end: CGPoint) -> CGFloat {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = dx * dx + dy * dy
        let along = length > 0 ? min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / length)) : 0
        return hypot(point.x - start.x - along * dx, point.y - start.y - along * dy)
    }

    /// The marks at a point on a page, for the eraser and for opening a note.
    static func at(_ point: CGPoint, page: Int, in marks: [ReaderMarks.Version]) -> [ReaderMarks.Version] {
        marks.filter { version in
            version.mark.parent == nil && version.mark.spots.contains { spot in
                guard spot.page == page else { return false }
                if let stroke = version.mark.stroke {
                    let reach = stroke.width + 8
                    return zip(stroke.points, stroke.points.dropFirst()).contains { distance(point, from: $0, to: $1) <= reach }
                }
                return spot.rects.contains { $0.rect.insetBy(dx: -4, dy: -4).contains(point) }
            }
        }
    }

    static func mark(
        _ kind: ReaderMark.Kind, _ color: ReaderMark.Color, of selection: PDFSelection, in document: PDFDocument
    ) -> ReaderMark? {
        var spots: [PageSpot] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let index = document.index(for: page)
                guard (0..<document.pageCount).contains(index) else { continue }
                let rect = MarkRect(line.bounds(for: page))
                if let at = spots.firstIndex(where: { $0.page == index }) {
                    spots[at].rects.append(rect)
                } else {
                    spots.append(PageSpot(page: index, rects: [rect]))
                }
            }
        }
        guard !spots.isEmpty else { return nil }
        return ReaderMark(kind: kind, color: color, spots: spots, passage: selection.string ?? "")
    }

    /// A mark on the words between two points of one page copied on its own, numbered as `page` in its file.
    static func mark(
        _ kind: ReaderMark.Kind, _ color: ReaderMark.Color, on words: PDFPage, from start: CGPoint, to end: CGPoint, page: Int
    ) -> ReaderMark? {
        guard let selection = words.selection(from: start, to: end), let passage = selection.string, !passage.isEmpty
        else { return nil }
        let rects = selection.selectionsByLine().map { MarkRect($0.bounds(for: words)) }
        guard !rects.isEmpty else { return nil }
        return ReaderMark(kind: kind, color: color, spots: [PageSpot(page: page, rects: rects)], passage: passage)
    }

    /// The marks the selected words touch.
    static func under(_ selection: PDFSelection, marks: [ReaderMarks.Version], in document: PDFDocument) -> [UUID] {
        guard let selected = mark(.highlight, .yellow, of: selection, in: document) else { return [] }
        return marks.filter { version in
            version.mark.spots.contains { spot in
                selected.spots.contains { other in
                    other.page == spot.page && spot.rects.contains { one in
                        other.rects.contains { $0.rect.intersects(one.rect) }
                    }
                }
            }
        }.map(\.revision)
    }

    static func show(_ marks: [ReaderMarks.Version], on document: PDFDocument) {
        let wanted = Set(marks.map(\.revision.uuidString))
        var there = Set<String>()
        for index in 0..<document.pageCount {
            // Only look where something of ours could be.
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations where annotation.userName?.hasPrefix(owner) == true {
                let revision = String((annotation.userName ?? "").dropFirst(owner.count))
                if wanted.contains(revision) { there.insert(revision) } else { page.removeAnnotation(annotation) }
            }
        }
        for version in marks where !there.contains(version.revision.uuidString) {
            for spot in version.mark.spots {
                guard let page = document.page(at: spot.page) else { continue }
                for annotation in annotations(for: version.mark, on: spot) {
                    annotation.userName = owner + version.revision.uuidString
                    page.addAnnotation(annotation)
                }
            }
        }
    }
}
