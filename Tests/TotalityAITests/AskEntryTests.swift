import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

@Suite struct AskClaimTests {
    private let permit = AIContextItem(id: "p", module: .reader, title: "Backcountry permit",
                                       body: "Camp at least 200 feet from lakes, streams and trails.",
                                       reference: SearchHit(module: .reader, itemID: "p", title: "Backcountry permit"))
    private let food = AIContextItem(id: "f", module: .reader, title: "Food list", body: "Bring oats and coffee for breakfast.")

    @Test func aClaimNamesOnlyTheThingThatSaysIt() {
        let claims = AskClaims.match("Camp at least 200 feet from lakes and streams. Dogs are welcome on every trail in Utah.",
                                     items: [food, permit])
        #expect(claims.count == 2)
        #expect(claims.first?.source?.title == "Backcountry permit")
        #expect(claims.last?.source == nil)
    }

    @Test func aWrongNumberHasNoSource() {
        #expect(AskClaims.match("Camp at least 500 feet from lakes and streams.", items: [permit]).first?.source == nil)
    }

    @Test func twoThingsThatFitAsWellMeanNoSource() {
        let copy = AIContextItem(id: "c", module: .reader, title: "Old permit", body: permit.body)
        #expect(AskClaims.match("Camp at least 200 feet from lakes and streams.", items: [permit, copy]).first?.source == nil)
    }

    @MainActor @Test func theDayCardCountsTasksAndLeadsWithTheForecast() {
        let brief = AIBrief(date: Date(), rows: [
            .init(time: "10:00", text: "Dentist", module: .calendar),
            .init(time: "Today", text: "One", module: .tasks),
            .init(time: "Today", text: "Two", module: .tasks),
            .init(time: "Weather", text: "Snow", module: .weather),
        ], note: nil)
        #expect(AskDayCard.lines(brief).map(\.title) == ["Snow", "10:00 Dentist", "2 tasks left"])
    }
}

@MainActor
@Suite struct AskThreadTests {
    private final class Ticks: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_795_000_000)
        func next() -> Date { lock.withLock { date += 0.01; return date } }
    }

    private func make() async throws -> (AIModel, AIVault) {
        let ticks = Ticks()
        let vault = AIVault(store: AIMemoryStore(), rootKey: try ContentRootKey.generate())
        let model = AIModel(vault: vault, modelStore: LocalOpenModelStore(directory: nil), clock: { ticks.next() })
        await model.load()
        return (model, vault)
    }

    @Test func aDeletedThreadLeavesWhatIsSavedAtOnceAndUndoBringsItBack() async throws {
        let (model, vault) = try await make()
        let first = UUID(), second = UUID()
        await model.ask("First question", conversationID: first)
        await model.ask("Second question", conversationID: second)
        #expect(model.threads.map(\.title) == ["Second question", "First question"])

        #expect(await model.deleteThread(first))
        #expect(model.threads.map(\.conversation) == [second])
        #expect(await vault.messages()?.contains { $0.conversationID == first } == false)

        await model.undoThreadDelete()
        #expect(model.threads.map(\.conversation) == [second, first])
        #expect(await vault.messages()?.contains { $0.conversationID == first } == true)
    }

    @Test func onceUndoIsOverItIsGone() async throws {
        let (model, _) = try await make()
        let first = UUID()
        await model.ask("First question", conversationID: first)
        await model.deleteThread(first)
        if let id = model.deletedThread?.id { model.forgetDeleted(id) }
        await model.undoThreadDelete()
        #expect(model.threads.isEmpty)
    }

    @Test func nothingIsSuggestedWithoutAccess() async throws {
        let (model, _) = try await make()
        #expect(await model.suggestions().isEmpty)
    }
}
