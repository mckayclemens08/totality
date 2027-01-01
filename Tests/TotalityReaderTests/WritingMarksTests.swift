import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@Suite("Marks on the writing page")
@MainActor
struct WritingMarksTests {
    private let text = "Bring the rope and the spare stove to the trailhead."

    private func held(_ words: String, _ kind: ReaderMark.Kind = .highlight) throws -> ReaderMarks.Version {
        let range = (text as NSString).range(of: words)
        let mark = try #require(ReaderMark.held(kind, over: range, in: text))
        var marks = ReaderMarks(item: UUID())
        marks.add(mark)
        return try #require(marks.shown.first)
    }

    @Test("A mark stays on its words as others write around them, and one whose words are gone isn't painted")
    func placed() throws {
        let rope = try held("rope"), stove = try held("spare stove", .comment)
        let edited = "Saturday. " + text.replacingOccurrences(of: "spare stove", with: "tent")
        let spans = WritingMarkSpan.placed([rope, stove], in: edited)
        #expect(spans.map(\.id) == [rope.mark.id])
        #expect(spans.first.map { (edited as NSString).substring(with: NSRange(location: $0.from, length: $0.to - $0.from)) } == "rope")
        #expect(stove.detail(replies: 0, text: edited) != stove.detail(replies: 0, text: text))
        #expect(WritingMarkSpan.placed([stove], in: text).first?.isComment == true)
    }

    @Test("A tap on a comment says which, and nothing else gets through")
    func tapped() {
        let id = UUID()
        #expect(WritingMessage.parse(["type": "mark", "id": id.uuidString]) == .mark(id))
        #expect(WritingMessage.parse(["type": "mark", "id": "x"]) == nil)
    }
}

@Suite("A private doc's web page")
struct PrivateWebPageTests {
    @Test("Only words go public: links read as words, mentions lose where they pointed, photos stay private")
    func words() {
        let body = "For the [[Uintas trip|trip]]. Ask @[dana](totality:person/dana).\n![tent](totality-photo:1)\n"
        let out = WebPageText.public(body)
        #expect(out == "For the trip. Ask @dana.")
        #expect(!out.contains("totality"))
    }

    @Test("Its address starts with the publisher's username")
    func address() {
        #expect(Publishing.slug(group: "dana", name: "Packing notes").hasPrefix("dana/packing-notes"))
    }
}
