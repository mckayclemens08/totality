import Testing
@testable import TotalityReader

@MainActor
struct AskPassageTests {
    @Test func passageFollowsTheReadingPosition() {
        let text = String(repeating: "A long trail. ", count: 900) + "Summit"
        #expect(ReaderModel.askPassage(text, progress: 1).hasSuffix("Summit"))
        #expect(!ReaderModel.askPassage(text, progress: .nan).contains("Summit"))
        #expect(ReaderModel.askPassage(text, progress: 0, offset: text.utf16.count).hasSuffix("Summit"))
    }

    @Test func askSearchQueryRequiresAnExplicitSearchPhrase() {
        #expect(ReaderModel.askSearchQuery("Summarize this book") == nil)
        #expect(ReaderModel.askSearchQuery("Find articles about winter trails.") == "winter trails")
        #expect(ReaderModel.askSearchQuery("Search reader for “Alpine Lakes”") == "Alpine Lakes")
    }
}
