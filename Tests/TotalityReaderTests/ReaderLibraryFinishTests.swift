import Foundation
import PDFKit
import Testing
import SwiftUI
import TotalityCore
import TotalityUI
@testable import TotalityReader

@MainActor
struct ReaderLibraryFinishTests {
    @Test func openingAndReturningRestoreTheLibraryBarOnlyForTheCurrentReader() throws {
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        let first = UUID(), second = UUID()
        #expect(model.showsLibraryBar)
        model.beginReading(UUID(), token: first)
        #expect(!model.showsLibraryBar)
        model.beginReading(UUID(), token: second)
        model.endReading(token: first)
        #expect(!model.showsLibraryBar)
        model.endReading(token: second)
        #expect(model.showsLibraryBar)
    }

    @Test func pageTitlesUseTheVisiblePage() {
        #expect(ReaderSectionTitle.pdf(page: 0, count: 4) == "Page 1 of 4")
        #expect(ReaderSectionTitle.pdf(page: 3, count: 4) == "Page 4 of 4")
        #expect(ReaderSectionTitle.pdf(page: 0, count: 0) == nil)
    }

    @Test func readerControlsAndRowsKeepTheirHeight() throws {
        let actions = BookActions(count: 4, listen: {}, marks: {})
        #expect(actions.marksTitle == "4 marks")
        #expect(BookActions(count: 1, listen: nil, marks: {}).marksTitle == "1 mark")
        let actionImage = try #require(ImageRenderer(content: actions.frame(width: 350)).cgImage)
        #expect(actionImage.height >= Int(Metric.headerButton))
        let row = Text("Packing notes").frame(width: 300).readerFrontRow(divider: true)
        let rowImage = try #require(ImageRenderer(content: row).cgImage)
        #expect(rowImage.height >= Int(Space.s7))
        let copy = HeaderPill(MarkedCopy.title(tooLarge: false), expands: true, primaryText: true) {}
        let buttonImage = try #require(ImageRenderer(content: copy.frame(width: 350)).cgImage)
        #expect(buttonImage.height >= Int(Metric.headerButton))
    }

    #if DEBUG
    @Test func permitShowsFourMarksAndDrawingUsesTheFirstPage() {
        let permit = DebugPDF(locked: false)
        #expect(permit.marks.shown.listed.count == 4)
        let drawing = DebugPDF(locked: false, drawing: true)
        #expect(drawing.marks.shown.contains { $0.mark.color == .red && $0.mark.stroke != nil && $0.mark.spots.first?.page == 0 })
    }
    #endif

    @Test func passwordMustBeEnteredAndOpeningCannotRepeat() {
        #expect(!PDFLockView.canOpen("", opening: false))
        #expect(PDFLockView.canOpen(" ", opening: false))
        #expect(!PDFLockView.canOpen(" ", opening: true))
    }

    @Test func quoteWrapsAreOnlyRemovedForDisplay() throws {
        let passage = "Use a\r\n stove in all\nother areas"
        let mark = ReaderMark(kind: .comment, color: .blue, spots: [], passage: passage)
        var record = ReaderMarks(item: UUID())
        record.add(mark)
        let version = try #require(record.shown.first)
        let draft = NoteDraft.note(on: mark)
        #expect(version.title == "Use a stove in all other areas")
        #expect(draft.quote.readerQuote == version.title)
        #expect(NoteDraft.reply(to: version).quote.readerQuote == version.title)
        #expect(draft.make("Check restrictions").passage == passage)
        #expect(draft.color == .blue)
    }

    @Test func readingColorsFollowThePaperAndInkStaysRed() {
        for theme in [Theme.light, Theme.dark] {
            #expect(PDFMarks.highlight(.yellow, theme: theme) == theme.highlightYellow)
            #expect(PDFMarks.highlight(.blue, theme: theme) == theme.highlightBlue)
            #expect(theme.accentOn != theme.accent)
        }
        #expect(PDFMarks.ink(.red) == ContentTone.redInk)
        #expect(PDFMarks.token(.red, kind: .ink) == ContentTone.redInk)
        #expect(PDFMarks.token(.yellow, kind: .highlight) == Theme.light.highlightYellow)
    }

    @Test func singleFileLinksOpenOnlyThatFileAndDisappearOnUnlink() async throws {
        let fake = FakeDrive()
        fake.children["root"] = [
            driveFile("research", "Research", mime: DriveEntry.folderMime),
            driveFile("budget", "Budget 2027.txt", mime: "text/plain", size: 4),
            driveFile("other", "Other.txt", mime: "text/plain", size: 5)
        ]
        fake.contents["budget"] = Data("Gear".utf8)
        let setup = try makeDrive(fake)
        let vault = try newVault()
        let drive = DriveModel(drive: setup.drive, vault: vault)
        let reader = ReaderModel(vault: vault, listen: ListenController(engine: FakeSpeechEngine()))
        reader.drive = drive
        let choices = try await setup.drive.choices(in: .myDrive, account: driveOwner)
        #expect(choices.map(\.id) == ["research", "budget", "other"])
        let entry = try #require(choices.first { $0.id == "budget" })
        await drive.setLinked(true, folder: entry, account: driveOwner)
        #expect(drive.isLinked(entry, account: driveOwner))
        #expect(drive.links.first?.detail(multipleAccounts: false) == "File")
        #expect(try await setup.drive.searchNames("Budget").map(\.entry.id) == ["budget"])
        #expect(try await setup.drive.searchNames("Other").isEmpty)
        #expect(drive.files.map(\.entry.id) == ["budget"])
        let row = try #require(reader.frontEntries(sortedBy: .opened).first)
        #expect(reader.entries(matching: .docs, sortedBy: .opened).map(\.id) == [row.id])
        guard case .driveFile(let route) = reader.route(for: row) else {
            Issue.record("A single file must open directly")
            return
        }
        let opened = try await drive.openFile(route.entry, in: route.location.folderID, account: route.location.account)
        #expect(opened.file.data == Data("Gear".utf8))
        #expect(reader.frontEntries(sortedBy: .opened).count == 1)
        let refreshed = try await setup.drive.refresh("budget", account: driveOwner)
        #expect(refreshed.entries == [entry])
        #expect(fake.listedFolders == ["root"])
        await #expect(throws: DriveProblem.notFound) {
            try await setup.drive.file("other", in: "budget", account: driveOwner, limit: DriveCacheLimit.standard)
        }
        await drive.setLinked(false, folder: entry, account: driveOwner)
        #expect(drive.files.isEmpty && drive.recent.isEmpty)
        #expect(try await setup.drive.keptCopy("budget", account: driveOwner) == nil)
    }

    @Test func offlineTogglePersistsAndDoesNotForgetTheChosenLimit() async throws {
        let suite = UUID().uuidString
        let settings = try #require(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let fake = FakeDrive()
        let setup = try makeDrive(fake)
        let drive = DriveModel(drive: setup.drive, settings: settings)
        let file = DriveEntry(id: "budget", name: "Budget.txt", mime: "text/plain", size: 4)
        fake.contents[file.id] = Data("Gear".utf8)
        await drive.setLinked(true, folder: file, account: driveOwner)
        await drive.setCacheLimit(DriveCacheLimit.choices[0])
        _ = try await setup.drive.file(file.id, in: file.id, account: driveOwner, limit: drive.effectiveLimit)
        #expect(try await setup.drive.cachedBytes() == 4)
        await drive.setKeepOffline(false)
        let reopened = DriveModel(drive: setup.drive, settings: settings)
        #expect(!reopened.keepOffline && reopened.effectiveLimit == 0)
        _ = try await setup.drive.file(file.id, in: file.id, account: driveOwner, limit: reopened.effectiveLimit)
        #expect(try await setup.drive.cachedBytes() == 0)
        await reopened.setKeepOffline(true)
        #expect(reopened.effectiveLimit == DriveCacheLimit.choices[0])
    }
}
