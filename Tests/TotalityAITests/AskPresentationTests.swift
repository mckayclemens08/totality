import SwiftUI
import Testing
import TotalityCore
import TotalityUI
@testable import TotalityAI

@MainActor @Suite struct AskPresentationTests {
    @Test func dictationProblemUsesTheSharedFittedHeaderAtTheSheetRoot() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/TotalityAI/Views/AIHomeView.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "private var dictationProblemSheet: some View {"))
        let body = source[start.upperBound...]
        let end = try #require(body.range(of: "\n    }"))
        let sheet = body[..<end.lowerBound]
        #expect(sheet.contains("ScrollView {"))
        #expect(sheet.contains(".sheetHeader(\"Can’t hear you\")"))
        #expect(!sheet.contains("NavigationStack"))
        #expect(!sheet.contains(".presentationDetents"))
        #expect(!sheet.contains(".fullSheet"))
    }

    @Test func promptGrowsToFitNarrowFields() throws {
        func height(_ width: CGFloat) throws -> Int {
            let renderer = ImageRenderer(content: AIHomeView.entryPlaceholder
                .frame(width: width).dynamicTypeSize(.accessibility5))
            return try #require(renderer.cgImage).height
        }
        let narrow = try height(80)
        let wide = try height(600)
        #expect(narrow > wide)
    }

    @Test func introductionOnlyBeforeTheFirstChoice() {
        let missing = LocalModelStatus.notDownloaded(modelName: "Local", sizeLabel: "1.1 GB")
        func shown(_ status: LocalModelStatus, dismissed: Bool = false, access: Bool = false, history: Bool = false) -> Bool {
            AIHomeView.needsIntroduction(status: status, dismissed: dismissed, hasAccess: access, hasHistory: history)
        }
        #expect(shown(missing))
        #expect(!shown(missing, dismissed: true))
        #expect(!shown(missing, access: true))
        #expect(!shown(missing, history: true))
        #expect(!shown(.downloading(progress: 0.3)))
        #expect(!shown(.failed("Interrupted")))
        #expect(!shown(.ready(modelName: "Local", sizeLabel: "1.1 GB")))
        #expect(AIHomeView.starters == ["What’s my day?", "Reply to…", "Find…"])
    }

    @Test func readerPromptsKeepTheExistingCommands() {
        let titles = AIHomeView.quickPrompts(for: .reader)
        #expect(titles == ["Sum it up", "What do we need to bring?", "Make tasks"])
        let questions = titles.map { AIHomeView.question(for: $0) }
        #expect(questions == ["Summarize this", "What do we need to bring?", "Add task from this"])
    }

    @Test func grantMenuOnlyOffersAllowedChoices() {
        let all = AIHomeView.grantChoices(modes: AIAccessMode.allCases, canAllowOnce: true)
        #expect(all.map(\.title) == ["Off", "Read", "Read and suggest", "Just this once"])
        #expect(all.map(\.icon) == ["xmark", "eye", "checkmark", "clock"])
        let restricted = AIHomeView.grantChoices(modes: [.off, .read], canAllowOnce: false)
        #expect(restricted == [.mode(.off), .mode(.read)])
    }

    @Test func accessRowFitsWithItsFullValue() throws {
        let row = AIAccessView.Row(id: .calendar, name: "Calendar", value: "Read and suggest", choices: AIAccessMode.allCases)
        let renderer = ImageRenderer(content: AIAccessView.partLabel(row, typeSize: .large)
            .frame(width: 336).dynamicTypeSize(.large))
        let image = try #require(renderer.cgImage)
        #expect(image.height >= 44 && image.height <= 60)
    }

    #if DEBUG
    @Test func savedEntryPictures() {
        defer { AIHomeView.useDebugSample(page: nil) }
        let titles = ["Which layers for 18 degrees?", "Dentist before noon"]
        for state in ["empty", "failed", "offline"] {
            AIHomeView.useDebugSample(page: "ask", state: state)
            let expected: AIWebSearchProblem? = state == "failed" ? .down : state == "offline" ? .offline : nil
            #expect(AIHomeView.samplePage == (state == "empty" ? "ask-new" : "ask"))
            #expect(AIHomeView.sampleEntryProblem == expected)
            #expect(AIHomeView.sampleEarlier?.map(\.title) == titles)
            #expect(AIHomeView.sampleSuggestions?.count == 3)
        }
        AIHomeView.useDebugSample(page: "ask-new")
        #expect(AIHomeView.sampleEarlier?.map(\.title) == titles)
        #expect(AIHomeView.sampleEntryProblem == nil)
    }

    @Test func permitOpensAboveThePendingSearch() {
        #expect(AIScroll.startsAtTop(empty: false, permitPreview: true))
        #expect(AIScroll.startsAtTop(empty: true, permitPreview: false))
        #expect(!AIScroll.startsAtTop(empty: false, permitPreview: false))
    }

    @Test func firstTimeAndPermitSamples() {
        defer { AIHomeView.useDebugSample(page: nil) }
        AIHomeView.useDebugSample(page: "ask", state: "empty")
        #expect(AIHomeView.samplePage == "ask-new")
        #expect(AIHomeView.sampleThreads?.isEmpty == true)
        #expect(AIHomeView.sampleSuggestions?.map(\.title) == ["What’s my day?", "Reply to Dana", "Find the permit"])
        AIHomeView.useDebugSample(page: "ask-here")
        let search = AIHomeView.sampleThread?.last?.webSearch
        #expect(search?.status == .pending)
        #expect(search?.query == "uinta wilderness fire order")
    }
    #endif
}
