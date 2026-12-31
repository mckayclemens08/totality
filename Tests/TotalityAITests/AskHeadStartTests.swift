import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

@Suite("Ask gets a head start")
@MainActor
struct AskHeadStartTests {
    private let answer = "Water boils at a hundred degrees. It freezes at zero, as you would expect of water."
    private let question = "Why is the sea salty?"

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ask-head-\(UUID().uuidString)")
    }

    private func start(_ model: AIModel, _ words: String) async throws {
        model.draftChanged(words)
        await model.draftTask?.value
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func made(_ gate: AskGate, _ folder: URL) async throws -> AIModel {
        let model = try await askModel(gate, answer: answer, key: try .generate(), folder: folder)
        model.phone = { AskPhone() }
        return model
    }

    @Test func theSameWordsAreAnsweredOnceAndNothingShowsBeforeSend() async throws {
        let gate = AskGate(), folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await made(gate, folder)
        gate.release()
        try await start(model, question)
        #expect(gate.calls == 1)
        #expect(model.partial == nil)
        #expect(model.messages.isEmpty)
        await model.ask(question)
        #expect(gate.calls == 1)
        #expect(model.messages.map(\.text) == [question, answer])
    }

    @Test func changedWordsAreNeverReused() async throws {
        let gate = AskGate(), folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await made(gate, folder)
        gate.release()
        try await start(model, question)
        await model.ask("Why is the sky blue?")
        #expect(gate.calls == 2)
        #expect(gate.prompts[1].contains("sky blue"))
        #expect(!gate.prompts[1].contains("sea salty"))
    }

    @Test func anEditCancelsAndAPhoneShortOnAnythingStartsNothing() async throws {
        let gate = AskGate(), folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await made(gate, folder)
        model.draftChanged("Why is the sea")
        model.draftChanged("")
        try await Task.sleep(for: .milliseconds(900))
        #expect(gate.calls == 0)
        model.phone = { AskPhone(lowPower: true) }
        try await start(model, question)
        model.phone = { AskPhone(hot: true) }
        try await start(model, question)
        model.phone = { AskPhone(freeBytes: 100_000_000) }
        try await start(model, question)
        #expect(gate.calls == 0)
    }

    /// Only a plain question starts early, so no action or card can come of typing.
    @Test func anActionStartsNothing() async throws {
        let gate = AskGate(), folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await made(gate, folder)
        try await start(model, "Add a task to buy milk")
        #expect(gate.calls == 0)
        #expect(model.messages.isEmpty)
    }

    private func withTasks(_ gate: AskGate, _ bridge: FakeAIBridge, _ folder: URL) async throws -> AIModel {
        bridge.itemsByModule[.tasks] = [AIContextItem(id: "1", module: .tasks, title: "Renew passport", detail: "Open",
                                                      body: "", date: nil)]
        let model = try await askModel(gate, answer: answer, key: try .generate(), bridge: bridge, folder: folder)
        model.phone = { AskPhone() }
        await model.setGrant(.tasks, scope: .read, to: true)
        return model
    }

    private let taskQuestion = "Which tasks are about travel?"

    @Test func aSourceIsReadWithoutARecordAndAChangeToItMissesTheHeadStart() async throws {
        let gate = AskGate(), bridge = FakeAIBridge(), folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await withTasks(gate, bridge, folder)
        gate.release()
        let activity = try await model.activityPage(before: nil).entries.count
        try await start(model, taskQuestion)
        #expect(gate.calls == 1)
        #expect(try await model.activityPage(before: nil).entries.count == activity)
        #expect(model.grants[.tasks]?.lastUsed == nil)
        bridge.itemsByModule[.tasks] = [AIContextItem(id: "2", module: .tasks, title: "Water plants", detail: "Open",
                                                      body: "", date: nil)]
        await model.ask(taskQuestion)
        #expect(gate.calls == 2)
        #expect(gate.prompts[1].contains("Water plants"))
        #expect(!gate.prompts[1].contains("Renew passport"))
    }

    @Test(arguments: [false, true]) func accessTakenBackThrowsTheHeadStartAway(midDraft: Bool) async throws {
        let gate = AskGate(), bridge = FakeAIBridge(), folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await withTasks(gate, bridge, folder)
        if !midDraft { gate.release() }
        try await start(model, taskQuestion)
        #expect(gate.calls == 1)
        await model.setGrant(.tasks, scope: .read, to: false)
        gate.release()
        await model.ask(taskQuestion)
        #expect(!gate.prompts.dropFirst().contains { $0.contains("Renew passport") })
        #expect(model.messages.last?.text.contains("Renew passport") == false)
    }

    @Test func aSourceThatMayNeedTheNetworkIsLeftForSend() async throws {
        let gate = AskGate(), bridge = FakeAIBridge(), folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await withTasks(gate, bridge, folder)
        await model.setGrant(.mail, scope: .read, to: true)
        try await start(model, "What did the landlord email about?")
        #expect(gate.calls == 0)
        #expect(bridge.fetchedModules.isEmpty && bridge.listedModules.isEmpty)
    }
}
