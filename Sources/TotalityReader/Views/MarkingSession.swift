import Foundation
import Observation
import PDFKit

/// The marks on the file that's open, and what the person is doing to them.
@MainActor
@Observable
final class MarkingSession {
    typealias Change = @Sendable (inout ReaderMarks) -> Void
    /// Returns the marks to show, or nil when the change couldn't be saved.
    typealias Save = (@escaping Change) async -> [ReaderMarks.Version]?

    var marks: [ReaderMarks.Version] = []
    var isMarking = false
    var tool = MarkTool.draw
    var color = ReaderMark.Color.red
    var width = InkStroke.thin
    /// Words dragged over are underlined rather than highlighted.
    var underlines = false
    var draft: NoteDraft?
    private var history = MarkUndo()
    private let save: Save

    init(save: @escaping Save) { self.save = save }

    var canUndo: Bool { !history.isEmpty }

    func add(_ mark: ReaderMark) async {
        let revision = UUID()
        guard let shown = await save({ _ = $0.add(mark, as: revision) }) else { return }
        history.added(revision)
        marks = shown
    }

    func erase(_ revisions: [UUID]) async {
        for revision in revisions {
            guard let old = marks.first(where: { $0.revision == revision }) else { continue }
            let new = UUID()
            guard let shown = await save({ _ = $0.replace(revision, erased: true, as: new) }) else { return }
            history.replaced(old, with: new)
            marks = shown
        }
    }

    func undo() async {
        var next = history
        guard let change = next.undo(), let shown = await save(change) else { return }
        history = next
        marks = shown
    }

    /// A finger dragged across a page, in the page's own points.
    func dragged(_ points: [CGPoint], page: Int, words: PDFPage? = nil) async {
        guard isMarking, points.count > 1 else { return }
        switch tool {
        case .highlight:
            // Only where the page's words can't be selected, as on a large PDF.
            guard let words, let mark = PDFMarks.mark(
                underlines ? .underline : .highlight, color, on: words, from: points[0], to: points[points.count - 1], page: page)
            else { return }
            await add(mark)
        case .draw: await add(.ink(InkStroke(points: points, width: width), on: page, color: color))
        case .erase:
            let hit = Set(points.flatMap { PDFMarks.at($0, page: page, in: marks).map(\.revision) })
            await erase(marks.map(\.revision).filter(hit.contains))
        default: return
        }
    }

    /// A tap on a page. Says whether the marks took it.
    func tapped(_ point: CGPoint, page: Int) -> Bool {
        let here = PDFMarks.at(point, page: page, in: marks)
        if isMarking, tool == .erase {
            Task { await erase(here.map(\.revision)) }
            return true
        }
        if let note = here.last(where: { $0.mark.kind == .comment }) {
            draft = .reply(to: note)
            return true
        }
        guard isMarking else { return false }
        let color = color
        switch tool {
        case .note:
            let spot = PageSpot(page: page, rects: [MarkRect(CGRect(x: point.x, y: point.y, width: 8, height: 14))])
            draft = NoteDraft(color: color) {
                ReaderMark(kind: .comment, color: color, spots: [spot], passage: "", body: $0)
            }
        case .text:
            let rect = CGRect(x: point.x, y: point.y - 24, width: 220, height: 48)
            draft = NoteDraft(color: color, title: "Text") { .typed($0, at: rect, on: page, color: color) }
        default:
            return false
        }
        return true
    }
}
