import Foundation
import Testing
@testable import TotalityReader

@MainActor @Suite struct WritingLookTests {
    private func doc(_ kind: ReaderItem.Kind = .note) -> ReaderItem {
        ReaderItem(id: UUID(), kind: kind, title: "Packing notes", mime: MarkdownText.mime, byteCount: 1,
                   createdAt: Date(), updatedAt: Date(), listenPosition: 0)
    }

    @Test func linkedFromShowsOnlyWithSomething() {
        #expect(LinkedFromCard.label(links: 0, sameTitled: 0) == nil)
        #expect(LinkedFromCard.label(links: 2, sameTitled: 0) == "2 docs")
        #expect(LinkedFromCard.label(links: 1, sameTitled: 3) == "1 doc")
        #expect(LinkedFromCard.label(links: 0, sameTitled: 1) == "1 doc with this title")
    }

    @Test func onlyYourOwnDocIsShared() {
        #expect(DocShareSheet.offered(doc(), isBorrowed: false, isMine: true))
        #expect(!DocShareSheet.offered(doc(), isBorrowed: true, isMine: true))
        #expect(!DocShareSheet.offered(doc(), isBorrowed: false, isMine: false))
        #expect(!DocShareSheet.offered(doc(.file), isBorrowed: false, isMine: true))
        #expect(DocShareSheet.whoCanOpen(published: false) == "Only you")
        #expect(DocShareSheet.whoCanOpen(published: true) != "Only you")
    }

    @Test func sampleDocHasWhatTheScreensShow() {
        #expect(!WikiLinks.tags(in: ReaderModel.writingSampleText).isEmpty)
        #expect(ReaderModel.writingSampleBacklinks().count == 2)
        #expect(ReaderModel.writingSampleVersions().count == 2)
        #expect(ReaderModel.writingRoutes.count == 6)
    }
}
