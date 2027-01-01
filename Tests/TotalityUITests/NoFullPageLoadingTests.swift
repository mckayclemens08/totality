import Foundation
import Testing

/// A page on its way shows its own shape (`PageShape`), never one card for the whole screen.
@Suite struct NoFullPageLoadingTests {
    /// Where `LoadingCard` may still appear: its own definition, the shared file sheet, and the screens
    /// that show it for work in progress (keys, adding, deleting) or have their own speed pass to come.
    private static let allowed = [
        "TotalityUI/StateCards.swift", "TotalityUI/ReaderFileSheet.swift",
        
        // Work in progress: making keys, checking a deletion, putting a page on the web.
        "TotalityAccount/BackupView.swift", "TotalityAccount/AccountPage.swift", "TotalityAccount/DeleteAccountView.swift",
        "TotalityAccount/ShareProfileView.swift",
        "TotalityGroups/", "TotalityMessages/", "TotalityPhotos/", "TotalityReader/",
    ]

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
