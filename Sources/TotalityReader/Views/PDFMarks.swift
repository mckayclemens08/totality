import PDFKit
import TotalityUI

/// Marks as they sit on PDF pages. They're drawn on the open copy in memory, which is never written back,
/// so the kept file stays byte for byte as it came.
@MainActor
enum PDFMarks {
    /// Marks our own annotations, so the file's are left alone.
    static let owner = "totality.mark"

    static func token(_ color: ReaderMark.Color, kind: ReaderMark.Kind) -> ColorToken {
        // Pages keep their own light colours in dark mode.
        let theme = pdfHighlightTheme
        return switch color {
        case .yellow: theme.highlightYellow
        case .blue: kind == .underline ? ContentTone.purple : theme.highlightBlue
        case .pink: theme.highlightPink
        case .green: kind == .underline ? ContentTone.green : theme.highlightGreen
        case .red: ContentTone.red
        case .purple: ContentTone.purple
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
                for rect in spot.rects {
                    let annotation = PDFAnnotation(
                        bounds: rect.rect, forType: version.mark.kind == .underline ? .underline : .highlight, withProperties: nil)
                    annotation.color = token(version.mark.color, kind: version.mark.kind).platformColor
                    annotation.userName = owner + version.revision.uuidString
                    page.addAnnotation(annotation)
                }
            }
        }
    }
}
