import Foundation
import Testing
@testable import TotalityReader

@Suite("One bar and one Insert list")
struct WritingPlaceTests {
    @Test func slashAndPlusOpenTheSameList() {
        for place in [WritingPlace.note, .group, .doc] {
            #expect(place.slash("", synced: place == .group) == place.insert(synced: place == .group))
            #expect(place.insert(synced: false).contains(.task) && place.insert(synced: false).contains(.quote))
        }
        #expect(WritingPlace.note.insert(synced: false)
            == [.photo, .task, .callout, .quote, .codeBlock, .table, .footnote, .divider])
        #expect(WritingPlace.group.insert(synced: true).contains(.synced) && !WritingPlace.group.insert(synced: true).contains(.photo))
        #expect(WritingPlace.note.slash("h2", synced: false) == [.h2])
    }

    @Test func plainTextOffersOnlyWhatItKeeps() {
        #expect(WritingPlace.plainFile.insert(synced: true).isEmpty)
        #expect(WritingPlace.plainFile.slash("", synced: false) == [.bullet, .numbered])
        #expect(DriveText.isPlain(name: "list.txt", mime: "text/plain"))
        #expect(!DriveText.isPlain(name: "Plan.MD", mime: "text/plain"))
        #expect(!DriveText.isPlain(name: "Plan", mime: "text/markdown"))
    }

    @Test func aDriveFileKeepsItsBytesWhereNothingChanged() {
        for original in ["\u{FEFF}# A\r\n\r\n<x y=1>\r\nlast", "a\nb\r\nc\rd\n", "one", "", "tail  \n\n"] {
            var page = original.replacingOccurrences(of: "\r\n", with: "\n")
            page = page.replacingOccurrences(of: "\r", with: "\n")
            #expect(DriveText.data(page, keeping: Data(original.utf8)) == Data(original.utf8))
        }
        let original = Data("a\r\nb\nc\r\nd\r\n".utf8)
        #expect(DriveText.data("a\nb\nnew\nc\nd\n", keeping: original) == Data("a\r\nb\nnew\r\nc\r\nd\r\n".utf8))
        #expect(DriveText.data("a\nB\nc\nd\n", keeping: original) == Data("a\r\nB\r\nc\r\nd\r\n".utf8))
    }
}
