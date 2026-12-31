import Foundation
import Testing
import TotalityCore
@testable import TotalityUI

@Suite struct SharedScreensTests {
    @Test func commentControlsKeepDraftsAndOnlyOfferEditsToTheirAuthor() {
        let own = GroupDocComment(id: "mine", author: "Sam", date: .now, text: "Agreed")
        var copied = own
        copied.copiedBy = "Dana"
        #expect(DocumentCommentControls.owns(own, username: "sam"))
        #expect(!DocumentCommentControls.owns(own, username: "Dana"))
        #expect(!DocumentCommentControls.owns(copied, username: "sam"))
        let other = GroupDocComment(id: "other", author: "Dana", date: .now, text: "Bring water")
        let resolved = GroupDocComment(id: "done", author: "Sam", date: .now, text: "Done", resolved: true)
        #expect(DocumentCommentControls.firstOpenReply(in: [other, resolved, own], username: "sam") == "mine")
        #expect(DocumentCommentControls.firstOpenReply(in: [other, resolved, copied], username: "sam") == nil)
        #expect(DocumentCommentControls.addingMention(to: "") == "@")
        #expect(DocumentCommentControls.addingMention(to: "Ask") == "Ask @")
        #expect(DocumentCommentControls.addingMention(to: "Ask ") == "Ask @")
        #expect(DocumentCommentControls.showsMicrophone(draft: "", editing: false, listening: false))
        #expect(!DocumentCommentControls.showsMicrophone(draft: "Yes", editing: false, listening: false))
        #expect(DocumentCommentControls.showsMicrophone(draft: "Yes", editing: false, listening: true))
        #expect(!DocumentCommentControls.showsMicrophone(draft: "", editing: true, listening: false))
    }

    @Test func theChooserCountsWhatItAdds() {
        #expect(ChooserKinds.photos.addTitle(0) == "Add")
        #expect(ChooserKinds.photos.addTitle(1) == "Add 1 photo")
        #expect(ChooserKinds.photosAndVideos.addTitle(2) == "Add 2 items")
        #expect(ChooserKinds.videos.addTitle(3) == "Add 3 videos")
    }

    @Test func thePlayerShowsMinutesThenHours() {
        #expect(PlayerBar.time(0) == "0:00")
        #expect(PlayerBar.time(184) == "3:04")
        #expect(PlayerBar.time(3_729) == "1:02:09")
        #expect(PlayerBar.time(.nan) == "0:00")
    }

    @Test func undoStepsBackOneRunOfTypingAtATime() {
        let start = Date(timeIntervalSince1970: 0)
        var history = TextHistory()
        #expect(!history.canUndo)
        history.changed(from: "", to: "H", at: start)
        history.changed(from: "H", to: "Hi", at: start.addingTimeInterval(0.2))
        history.changed(from: "Hi", to: "Hi ", at: start.addingTimeInterval(5))
        history.changed(from: "Hi ", to: "Hi there everyone", at: start.addingTimeInterval(5.1))
        #expect(history.undo() == "Hi ")
        #expect(history.undo() == "Hi")
        #expect(history.undo() == "")
        #expect(history.undo() == nil)
    }

    @Test func onlyWebAddressesBecomeLinks() {
        #expect(PlainEditorBar.address(" usetotality.com ") == "https://usetotality.com")
        #expect(PlainEditorBar.address("http://example.org/a") == "http://example.org/a")
        for bad in ["", "two words.com", "javascript://x.y", "nothost"] { #expect(PlainEditorBar.address(bad) == nil) }
        #expect(PlainEditorBar.adding("@", to: "Hi") == "Hi @")
        #expect(PlainEditorBar.adding("@", to: "") == "@")
    }

    @Test func everyExportSaysTheSameThing() {
        #expect(ExportWarning.words("PDF") == "This makes an unencrypted PDF outside Totality.")
        #expect(AttachSource.allCases.map(\.title) == ["Camera", "Photos", "Files", "Reader", "Google Drive"])
    }
}
