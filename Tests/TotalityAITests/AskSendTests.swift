import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

/// Ruling 32: nothing that reached somebody, or may have, is ever offered to send again.
@MainActor
@Suite("Ask sends once")
struct AskSendTests {
    private static let send = AIProposedAction(
        kind: .sendMessage, module: .messages, title: "Send this message?", recipientOrTarget: "Jules",
        body: "Leaving at 7", metadata: ["chat": "!jules"])

    private func opened(store: AIMemoryStore, key: ContentRootKey, bridge: FakeAIBridge = FakeAIBridge(),
                       engine: RecordingAIEngine? = nil) -> AIModel {
        AIModel(vault: AIVault(store: store, rootKey: key),
                engine: engine ?? RecordingAIEngine(reply: AIEngineReply(answer: "Draft", proposal: Self.send)),
                modelStore: LocalOpenModelStore(directory: nil), bridge: bridge)
    }

    private func asked(store: AIMemoryStore = AIMemoryStore(),
                       key: ContentRootKey? = nil) async throws -> (AIModel, FakeAIBridge, UUID) {
        let bridge = FakeAIBridge()
        let engine = RecordingAIEngine(reply: AIEngineReply(answer: "Draft", proposal: Self.send))
        let model = opened(store: store, key: try key ?? ContentRootKey.generate(), bridge: bridge, engine: engine)
        await model.load()
        await model.setAccessMode(.messages, to: .act)
        await model.ask("Tell Jules I’m leaving at 7")
        let id = try #require(model.messages.last?.id)
        try #require(model.messages.last?.proposal?.status == .pending)
        return (model, bridge, id)
    }

    @Test func aSendThatReachedOneOfTwoPeopleIsSentAndNeverGoesAgain() async throws {
        let (model, bridge, id) = try await asked()
        bridge.sendReport = {
            try AskSendReport.mail([("ana@example.com", .reached), ("bo@example.com", .missed)])
        }
        await model.approve(messageID: id)
        await model.approve(messageID: id)
        let card = try #require(model.messages.last?.proposal)
        #expect(card.status == .approved && card.failure == nil && card.outcome == "Sent")
        #expect(card.note == "Not to bo@example.com" && card.opens == .mail)
        #expect(bridge.executedActions.count == 1)
    }

    @Test func aSendThatMayHaveGoneIsNeverOfferedAgain() async throws {
        let (model, bridge, id) = try await asked()
        bridge.sendReport = { AskSendReport.message(mayHaveSent: true) }
        await model.approve(messageID: id)
        await model.approve(messageID: id)
        let card = try #require(model.messages.last?.proposal)
        #expect(card.status == .approved && card.failure == nil && card.outcome == "May have sent")
        #expect(card.opens == .messages && bridge.executedActions.count == 1)

        let mail = try AskSendReport.mail([("ana@example.com", .maybe), ("bo@example.com", .offline)])
        #expect(mail.result == AskSendReport.maybeSent)
        #expect(mail.note == "Not to bo@example.com\nMay have sent to ana@example.com. Check Mail before sending again.")
    }

    @Test func aSendThatReachedNobodyStaysToBeTriedAgain() async throws {
        let (model, bridge, id) = try await asked()
        bridge.sendReport = { try AskSendReport.mail([("ana@example.com", .missed), ("bo@example.com", .offline)]) }
        await model.approve(messageID: id)
        let card = try #require(model.messages.last?.proposal)
        #expect(card.status == .pending && card.note == nil)
        #expect(card.failure == "Mail didn’t send it to ana@example.com, bo@example.com. Open Mail to see why.")
        bridge.sendReport = { try AskSendReport.mail([("ana@example.com", .reached), ("bo@example.com", .reached)]) }
        await model.approve(messageID: id)
        #expect(model.messages.last?.proposal?.outcome == "Sent" && model.messages.last?.proposal?.note == nil)
        #expect(bridge.executedActions.count == 2)
        #expect(throws: AISourceBridgeError.failed("You’re offline, so it wasn’t sent.")) {
            try AskSendReport.mail([("ana@example.com", .offline)])
        }
    }

    @Test func photosThatWentInPartOrMayHaveGoneAreClosed() throws {
        let part = try AskSendReport.photos(sent: 1, unconfirmed: 0, of: 3, problem: "2 items weren't sent.")
        #expect(part.result == "Approved · 1 of 3 sent" && part.note == "2 items weren't sent.")
        let unsure = try AskSendReport.photos(sent: 0, unconfirmed: 1, of: 2, problem: "2 items weren't sent.")
        #expect(unsure.result == AskSendReport.maybeSent)
        #expect(unsure.note == "1 of 2 may have been sent. 1 of 2 not sent. Check the chat before sending again.")
        #expect(throws: AISourceBridgeError.failed("That chat couldn't be started.")) {
            try AskSendReport.photos(sent: 0, unconfirmed: 0, of: 2, problem: "That chat couldn't be started.")
        }
        #expect(try AskSendReport.photos(sent: 2, unconfirmed: 0, of: 2, problem: nil).result == AskSendReport.sent)
    }

    /// Ruling 16: what Ask keeps, Apple Health numbers it read among them, stays on this iPhone.
    @Test func noAskRecordEntersSync() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/Totality/ContentSetup.swift")
        let uses = try String(contentsOf: app, encoding: .utf8).split(separator: "\n")
            .filter { $0.contains("stores.ai") || $0.contains("aiVault") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        // Its own files, listed for key rotation on this device, and Ask's vault. Nothing that uploads.
        #expect(uses.first == "SealedArea(store: stores.ai, purposes: AIVault.sealedPurposes),")
        #expect(uses.count == 3 && uses.allSatisfy { !$0.contains("Sync") })
    }

    // Ruling 34: what leaves the phone is saved as "Sending" before it starts.

    @Test func nothingIsSentWhenTheCardCannotBeSaved() async throws {
        let store = AIMemoryStore()
        let (model, bridge, id) = try await asked(store: store)
        store.failWrites(endingIn: [AIVault.memorySuffix])
        await model.approve(messageID: id)
        let card = try #require(model.messages.last?.proposal)
        #expect(bridge.executedActions.isEmpty)
        #expect(card.status == .pending && !card.isSending && card.failure == "Couldn’t save, so nothing was sent.")
    }

    @Test func aSendTheAppClosedOnBeforeTheAnswerIsNeverOfferedAgain() async throws {
        let store = AIMemoryStore()
        let key = try ContentRootKey.generate()
        let (model, bridge, id) = try await asked(store: store, key: key)
        var reopened: AIModel?
        // What the next start finds while the sender has not answered yet.
        bridge.duringPerform = {
            let next = self.opened(store: store, key: key, bridge: bridge)
            await next.load()
            reopened = next
        }
        await model.approve(messageID: id)
        let next = try #require(reopened)
        let card = try #require(next.messages.last?.proposal)
        #expect(card.status == .approved && card.outcome == "May have sent")
        #expect(card.note == "Check Messages" && card.opens == .messages && !card.isSending)
        await next.approve(messageID: id)
        #expect(bridge.executedActions.count == 1)
    }

    @Test func aSendThatWasAnsweredStaysSentAfterTheAppOpensAgain() async throws {
        let store = AIMemoryStore()
        let key = try ContentRootKey.generate()
        let (model, bridge, id) = try await asked(store: store, key: key)
        bridge.sendReport = { AIExecution(result: AskSendReport.sent) }
        await model.approve(messageID: id)
        let next = self.opened(store: store, key: key)
        await next.load()
        let card = try #require(next.messages.last?.proposal)
        #expect(card.status == .approved && card.outcome == "Sent" && card.note == nil)
    }

    // Ruling 36: a search that didn't run says why.

    @Test func aFailedSearchSaysWhyAndCanBeTriedAgain() async throws {
        let (model, bridge, _) = try await asked()
        await model.setAccessMode(.web, to: .read)
        await model.ask("Search the web for trail conditions")
        let id = try #require(model.messages.last { $0.webSearch != nil }?.id)
        bridge.searchError = AIWebSearchProblem.down
        await model.runWebSearch(messageID: id, query: "trail conditions")
        var search = try #require(model.messages.first { $0.id == id }?.webSearch)
        #expect(search.status == .failed && search.problem == .down && model.notice == "Search is down")
        bridge.searchError = CancellationError()
        model.notice = nil
        await model.runWebSearch(messageID: id, query: "trail conditions")
        search = try #require(model.messages.first { $0.id == id }?.webSearch)
        // A search cut short is offered again, never left as done with nothing to show.
        #expect(search.status == .pending && search.problem == nil && model.notice == nil)
        #expect(!AIWebSearchProblem.signedOut.canRetry && AIWebSearchProblem.limitReached.canRetry)
    }

    @Test func aSourceWhoseAccessWasTakenBackOpensNothingAndSaysSo() async throws {
        let (model, _, _) = try await asked()
        let hit = SearchHit(module: .tasks, itemID: UUID().uuidString, title: "Pack the stove")
        #expect(!model.mayOpenSource(hit))
        #expect(model.notice == "Ask can’t read that anymore, so it wasn’t opened.")
    }

    // Ruling 16: Ask's history and activity stay on this iPhone.

    @Test func noAIRecordEntersSync() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var uses: [String] = []
        for folder in ["App", "Sources"] {
            let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(folder),
                                                                    includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" && !file.path.contains("/TotalityAI/") {
                for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                where line.contains("stores.ai") || line.contains("aiVault") || line.contains("AIVault.") {
                    uses.append(line.trimmingCharacters(in: .whitespaces))
                }
            }
        }
        #expect(!uses.isEmpty)
        // The only places it may go: re-sealing when the key changes, and Ask's own model.
        let allowed = ["SealedArea(", "let aiVault = AIVault(", "AIModel(vault: aiVault", "ai: stores.ai", "AIVault(store:"]
        #expect(uses.filter { line in !allowed.contains { line.contains($0) } } == [])
    }
}

@MainActor
@Suite("Ask's receipts and reviewed asks")
struct AskReceiptTests {
    private func model(_ proposals: [AIProposedAction], _ modules: [ModuleID]) async throws -> (AIModel, FakeAIBridge) {
        let bridge = FakeAIBridge()
        let engine = RecordingAIEngine(reply: AIEngineReply(answer: "Plan", proposal: proposals.first, proposals: proposals))
        let model = AIModel(vault: AIVault(store: AIMemoryStore(), rootKey: try ContentRootKey.generate()), engine: engine,
                            modelStore: LocalOpenModelStore(directory: nil), bridge: bridge)
        await model.load()
        for module in modules { await model.setAccessMode(module, to: .act) }
        return (model, bridge)
    }

    @Test func eachReceiptRowUndoesOnlyItself() async throws {
        let add = AIProposedAction(kind: .createTask, module: .tasks, title: "Add task?", body: "Bring the stove")
        let note = AIProposedAction(kind: .saveReaderNote, module: .reader, title: "Save note?", body: "No fires",
                                    metadata: ["title": "Cabin rules"])
        let (model, bridge) = try await model([add, note], [.tasks, .reader])
        await model.ask("Add a task to bring the stove and save a note of the cabin rules")
        let id = try #require(model.messages.last?.id)
        await model.approvePlan(messageID: id)
        await model.undoStep(messageID: id, stepID: add.id)
        #expect(bridge.undoneActions.map(\.id) == [add.id])
        #expect(model.messages.last?.plan?.status == .applied)
        await model.undoStep(messageID: id, stepID: add.id)
        #expect(bridge.undoneActions.count == 1)
        await model.undoStep(messageID: id, stepID: note.id)
        #expect(bridge.undoneActions.count == 2 && model.messages.last?.plan?.status == .undone)
        #expect(note.receipt(result: "Approved · saved").title == "Saved note: Cabin rules")
    }

    /// DO-05: sharing a doc asks by itself, and nothing runs before its yes.
    @Test func sharingADocAsksFirst() {
        let kind = AIProposedActionKind.shareDoc
        #expect(kind.isOutward && !kind.isReversible && kind.approveLabel == "Share")
    }

    /// DO-12: only the words approved go to the group, and nothing before the yes.
    @Test func aGroupAskSendsOnlyWhatWasApproved() async throws {
        let ask = AIProposedAction(kind: .askGroupSources, module: .groups, title: "Ask the group?", recipientOrTarget: "Trail",
                                   body: "Which route, and what did the doctor say?", metadata: ["group": "Trail"])
        let (model, bridge) = try await model([ask], [.groups])
        await model.ask("Ask Trail group sources which route")
        #expect(bridge.executedActions.isEmpty)
        await model.approve(messageID: try #require(model.messages.last?.id), editedBody: "Which route?")
        #expect(bridge.executedActions.count == 1)
        #expect(bridge.executedActions.first?.0.body == "Which route?")
        #expect(bridge.executedActions.first?.0.metadata["question"] == "Which route?")
    }

    /// DO-13: the receipt names the folder.
    @Test func aBookmarkReceiptNamesItsFolder() {
        let save = AIProposedAction(kind: .saveBookmark, module: .web, title: "Bookmark?", body: "Route")
        #expect(save.receipt(result: "Approved · bookmarked in Trip planning").title == "Bookmarked in Trip planning")
    }
}
