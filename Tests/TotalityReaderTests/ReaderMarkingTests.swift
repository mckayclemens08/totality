import Foundation
import PDFKit
import Testing
import TotalityCore
@testable import TotalityReader

@MainActor
struct ReaderMarkingTests {
    private let item = UUID()

    private final class Kept {
        var record: ReaderMarks
        init(_ item: UUID) { record = ReaderMarks(item: item) }
    }

    private func session(_ kept: Kept) -> MarkingSession {
        MarkingSession { change in
            change(&kept.record)
            return kept.record.shown
        }
    }

    private func stroke(_ y: Double) -> [CGPoint] { [CGPoint(x: 10, y: y), CGPoint(x: 90, y: y)] }

    @Test func drawingErasingAndUndoWalkBackStepByStep() async {
        let kept = Kept(item), marking = session(kept)
        marking.isMarking = true
        await marking.dragged(stroke(20), page: 0)
        await marking.dragged(stroke(200), page: 0)
        marking.tool = .erase
        await marking.dragged([CGPoint(x: 50, y: 10), CGPoint(x: 50, y: 30)], page: 0)
        #expect(marking.marks.count == 1)
        await marking.undo()
        #expect(marking.marks.count == 2)
        await marking.undo()
        await marking.undo()
        #expect(marking.marks.isEmpty && !marking.canUndo && kept.record.shown.isEmpty)
    }

    @Test func undoReachesAMarkThatWasErasedAndBroughtBack() async {
        let marking = session(Kept(item))
        await marking.add(.typed("Bring the canister", at: CGRect(x: 0, y: 0, width: 80, height: 20), on: 2, color: .blue))
        await marking.erase(marking.marks.map(\.revision))
        await marking.undo()
        #expect(marking.marks.map(\.mark.body) == ["Bring the canister"])
        await marking.undo()
        #expect(marking.marks.isEmpty)
    }

    @Test func aTapWritesANoteAndARepliedNoteListsOnce() async throws {
        let marking = session(Kept(item))
        marking.isMarking = true
        marking.tool = .note
        #expect(marking.tapped(CGPoint(x: 40, y: 40), page: 1))
        let draft = try #require(marking.draft)
        await marking.add(draft.make("Too close to the lake"))
        let note = try #require(marking.marks.first)
        await marking.add(NoteDraft.reply(to: note).make("Use the bench above"))
        #expect(marking.marks.listed.map(\.title) == ["Too close to the lake"])
        #expect(marking.marks.replies(to: note.mark.id).map(\.mark.body) == ["Use the bench above"])
        #expect(note.detail(replies: 1, text: nil) == "You · just me · 1 reply · page 2")
    }

    @Test func wordsAreFoundAfterEditsAndSaidToBeGoneWhenTheyAre() throws {
        let text = "Groups are limited to 14. Camp at least 200 feet from lakes. Camp at least 200 feet from trails."
        let second = (text as NSString).range(of: "200 feet", options: .backwards)
        let anchor = try #require(TextAnchor(second, in: text))
        let edited = "A new first line.\n" + text
        #expect(anchor.locate(in: edited) == (edited as NSString).range(of: "200 feet", options: .backwards))
        #expect(anchor.locate(in: "Nothing of the sort here.") == nil)
        let mark = ReaderMark(kind: .highlight, spots: [], passage: anchor.quote, anchor: anchor)
        var record = ReaderMarks(item: item)
        record.add(mark)
        #expect(record.shown[0].detail(replies: 0, text: "gone").hasSuffix("These words are gone"))
        #expect(TextSpan.placed(record.shown, in: "gone").isEmpty)
        #expect(TextSpan.within(TextSpan.placed(record.shown, in: text), offset: second.location - 2, length: 6)
            == [TextSpan(range: NSRange(location: 2, length: 4), color: .yellow)])
    }

    @Test func aMarkOfANewerKindIsCarriedThroughSavingAndMerging() throws {
        var newer = ReaderMarks(item: item)
        newer.add(ReaderMark(kind: .highlight, spots: [], passage: "later"))
        let json = String(decoding: try JSONEncoder().encode(newer), as: UTF8.self)
            .replacingOccurrences(of: "\"highlight\"", with: "\"sticker\"")
        var old = try JSONDecoder().decode(ReaderMarks.self, from: Data(json.utf8))
        #expect(old.shown.isEmpty)
        old.add(ReaderMark(kind: .underline, spots: [], passage: "mine"))
        let saved = try JSONDecoder().decode(ReaderMarks.self, from: JSONEncoder().encode(old))
        let merged = ReaderMarks.merged(ReaderMarks(item: item), saved)
        let text = String(decoding: try JSONEncoder().encode(merged), as: UTF8.self)
        #expect(text.contains("\"sticker\"") && text.contains("later") && merged.shown.map(\.mark.passage) == ["mine"])
    }

    @Test func everyKindDrawsOnAPageAndComesOffAgain() throws {
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        var record = ReaderMarks(item: item)
        record.add(.ink(InkStroke(points: stroke(20), width: InkStroke.thick), on: 0, color: .red))
        record.add(.typed("words", at: CGRect(x: 5, y: 100, width: 80, height: 20), on: 0, color: .blue))
        PDFMarks.show(record.shown, on: document)
        #expect(Set(document.page(at: 0)?.annotations.compactMap(\.type) ?? []) == ["Ink", "FreeText"])
        PDFMarks.show([], on: document)
        #expect(document.page(at: 0)?.annotations.isEmpty == true)
    }
}
