import Foundation
import Testing
import TotalityUI

/// A page on its way shows its own shape (`PageShape`), never one card for the whole screen.
@Suite struct NoFullPageLoadingTests {
    /// Where `LoadingCard` may still appear: its own definition, the shared file sheet, and the screens
    /// that show it for work in progress (keys, adding, deleting) or have their own speed pass to come.
    private static let allowed = [
        "TotalityUI/StateCards.swift", "TotalityUI/ReaderFileSheet.swift",
        
        // Work in progress: making keys, checking a deletion, putting a page on the web.
        "TotalityAccount/BackupView.swift", "TotalityAccount/AccountPage.swift", "TotalityAccount/DeleteAccountView.swift",
        "TotalityAccount/ShareProfileView.swift",
        "TotalityMessages/", "TotalityPhotos/",
        // The Reader’s document host has its own opening and comment states.
        "TotalityReader/Sharing/ReaderGroupDocHost.swift",
    ]

    @Test("Groups and Reader use the shared delay and reserve their covers before the picture arrives")
    func groupsAndReaderFirstDraw() throws {
        #expect(Motion.shapeWait == .milliseconds(150))
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        func view(_ module: String, _ name: String) throws -> String {
            try String(contentsOf: sources.appendingPathComponent("Totality\(module)/Views/\(name).swift"), encoding: .utf8)
        }
        for name in ["AddDocToGroupSheet", "AddToGroupSheet", "ForumView", "GroupAvailabilityView",
                     "GroupCalendarView", "GroupDocsView", "GroupRolesView", "GroupUpdateViews", "GroupView", "WikiView"] {
            let source = try view("Groups", name)
            #expect(source.contains("PageShape("), "Missing shape in \(name)")
        }
        let library = try view("Reader", "ReaderFolderView")
        let journal = try view("Reader", "JournalView")
        let group = try view("Groups", "GroupView")
        #expect(library.contains("PageShape(") && library.contains(".reportsAtTop("))
        #expect(journal.contains("PageShape(") && journal.contains("loading && hits.isEmpty"))
        #expect(group.contains("SteadyTop("))
        let shelf = try view("Reader", "ReaderFrontParts")
        let tile = try view("Reader", "ReaderHomeTile")
        #expect(shelf.contains("FadingPicture(") && shelf.contains(".overlay { art }"))
        #expect(tile.contains("FadingPicture(") && tile.contains(".frame(width:"))
    }

    @Test("No front page falls back to a full-page loading card")
    func pagesUseShapes() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: [String] = []
        var scanned = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            scanned += 1
            let path = file.path.components(separatedBy: "/Sources/").last ?? file.path
            guard !Self.allowed.contains(where: path.hasPrefix) else { continue }
            if try String(contentsOf: file, encoding: .utf8).contains("LoadingCard(") { found.append(path) }
        }
        #expect(scanned > 100, "The scan found too few files, so it isn't looking in the right place.")
        #expect(found.isEmpty, "Use PageShape instead of LoadingCard in: \(found.joined(separator: ", "))")
    }
}
