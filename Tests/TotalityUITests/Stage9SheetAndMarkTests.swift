import Foundation
import Testing
import TotalityCore
@testable import TotalityUI

/// The Mac test host doesn't present iPhone sheets. Guard the presentation sites here,
/// alongside SheetHeightTests' measurements for short, growing and full-height content.
@Suite struct Stage9SheetAndMarkTests {
    private func source(_ file: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Sources/Totality\(file).swift"), encoding: .utf8)
    }

    @Test(arguments: [
        "Clock/Views/AlarmEditor", "Messages/Views/BackupFixSheet", "Photos/Views/GoogleImportSheet",
        "Photos/Views/PhotoInfoSheet", "Photos/Views/SyncSheet", "Hiking/Views/RankedViews"
    ])
    func customSheetsMeasureTheirScrollView(_ file: String) throws {
        let code = try source(file)
        if file.hasPrefix("Photos/") {
            #expect(code.contains("PhotoSheetLayout("))
            let layout = try source("Photos/Views/PhotoSheetLayout")
            let normalized = layout.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            #expect(normalized.contains("ScrollView { VStack(alignment: .leading, spacing: Space.s3) { content }"))
        } else {
            #expect(code.contains("ScrollView {") || code.contains("PageScroll {"))
        }
        #expect(code.contains(".sheetFitsContent()"))
        #expect(!code.contains("fits: true"))
    }

    @Test func headersMeasureSheetsAndThePlayerIsAPage() throws {
        let mail = try source("Mail/Views/MailHomeView")
        let serving = try source("Health/Views/AddFoodSheet")
        let repeatSheet = try source("Calendar/Views/RepeatElseSheet")
        let player = try source("Music/Views/SpotifyPlaybackSheet")
        #expect(mail.contains(".sheetHeader(\"Mailboxes\""))
        #expect(serving.contains("content.sheetHeader(\"Edit\""))
        #expect(serving.contains("content.pushedHeader(\"Amount\")"))
        #expect(repeatSheet.contains(".sheetHeader(\"Repeat\""))
        #expect(player.contains(".fullSheet()"))
    }

    @Test func shareProfileHasNoOuterHeightOverride() throws {
        let share = try source("Account/ShareProfileView")
        #expect(share.contains("ProfileScreenHeader("))
        for file in ["Account/AccountPage", "Account/ProfileView", "Account/ProfileEditorSheet"] {
            let code = try source(file)
            for call in code.components(separatedBy: "ShareProfileView(").dropFirst() {
                let presentation = call.components(separatedBy: "\n        }").first ?? ""
                #expect(!presentation.contains(".presentationDetents("))
            }
        }
    }

    @MainActor @Test func activityAndRecentResultsUseHomeMarks() throws {
        for module in [ModuleID.reader, .calendar, .player, .tasks, .weather] {
            #expect(ActivityView.pillIcon(.module(module)) == ModuleMark.icon(module))
        }
        for file in ["UI/ActivityView", "UI/Search/SearchView"] {
            let code = try source(file)
            #expect(code.contains("TileIconSquare(ModuleMark.icon("))
            #expect(code.contains("ModuleMark.color("))
        }
    }

    @Test func savedRowBackAndRenameKeepTheEditorSavePath() throws {
        let code = try source("Tasks/Database/DatabaseSheets")
        #expect(code.contains("backTitle: \"Back\""))
        #expect(code.contains("isBackDisabled: isBusy, onBack: { close() }"))
        #expect(code.contains("fields.pageHeader(onBack: swipeBack)"))
        #expect(code.contains("return { close() }"))
        #expect(code.contains("if await save() { dismiss() } else { confirmingDiscard = true }"))
        #expect(code.contains("text(nameProperty).wrappedValue = newName"))
    }
}
