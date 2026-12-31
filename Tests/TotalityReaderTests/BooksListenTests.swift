import Foundation
import Testing
@testable import TotalityReader

struct BooksListenTests {
    @MainActor @Test func contentsListsNamedChaptersAndBoldsTheOneBeingRead() {
        let rows = BookContentsSheet.rows([nil, "One", nil, "Two"], current: 2)
        #expect(rows.map(\.title) == ["One", "Two"])
        #expect(rows.map(\.index) == [1, 3])
        #expect(rows.map(\.isCurrent) == [true, false])
    }

    @Test func aPhoneWidthCanBeNarrowed() {
        #expect(ReadingTypography(fontScale: 1, lineHeight: 1.6, columnWidth: 280).columnWidth == 280)
    }

    @MainActor @Test func theWordBeingSpokenIsFound() {
        let sentence = "By the time the cloud lifted."
        #expect(ListenBar.word(in: sentence, at: 16).map { String(sentence[$0]) } == "cloud")
        #expect(ListenBar.word(in: sentence, at: 18).map { String(sentence[$0]) } == "cloud")
        #expect(ListenBar.word(in: sentence, at: 2) == nil)
        #expect(ListenBar.word(in: sentence, at: 500) == nil)
    }

    @MainActor @Test func aWaitingItemCanBePlayedOrRemovedAndTheRestKeepTheirOrder() throws {
        let listen = ListenController(engine: FakeSpeechEngine())
        let tracks = ["Book", "Article", "Notes", "Storm"].compactMap {
            ListenTrack(id: UUID(), title: $0, script: ListenScript(text: "One. Two."), startOffset: 0)
        }
        try #require(tracks.count == 4)
        for track in tracks { listen.enqueue(track) }
        #expect(listen.current?.title == "Book")
        listen.playQueued(at: 1)
        #expect(listen.current?.title == "Notes")
        #expect(listen.queue.map(\.title) == ["Article", "Storm"])
        listen.removeQueued(at: 0)
        listen.removeQueued(at: 9)
        #expect(listen.queue.map(\.title) == ["Storm"])
    }
}
