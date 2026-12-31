import Foundation
import Testing
import TotalityCore
@testable import TotalityReader

@Suite("Your own writing on its way into a group")
struct GroupWritingTests {
    private let shown = NotePhoto(data: Data("a picture of the camp".utf8), isPNG: true)
    private let removed = NotePhoto(data: Data("a picture taken out".utf8), isPNG: true)

    @Test func privateLinksBecomeWordsAndCodeStays() {
        let text = "See [[Gear list|the list]] and ![[Map]] and [the book](totality-book:abc).\n`[[kept]]` [site](https://example.com)\n```\n[[also kept]]\n```"
        let out = GroupDocText.ofWriting(title: "Trip plan", text: text, photos: []).text
        #expect(out == "See the list and Map and the book.\n`[[kept]]` [site](https://example.com)\n```\n[[also kept]]\n```")
    }

    @Test func onlyShownPhotosGoAndWhatCannotIsSaid() {
        let gone = NotePhoto(data: Data(), isPNG: true)
        let out = GroupDocText.ofWriting(title: "T", text: "\(shown.markdown)\n\n\(gone.markdown) [@smith]", photos: [shown, removed])
        #expect(out.photos.map(\.id) == [shown.id])
        #expect(out.leftOut == ["1 photo can’t come along.", "1 citation stays as its key."])
    }
}
