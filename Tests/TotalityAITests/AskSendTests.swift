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

    private func asked() async throws -> (AIModel, FakeAIBridge, UUID) {
        let bridge = FakeAIBridge()
        let engine = RecordingAIEngine(reply: AIEngineReply(answer: "Draft", proposal: Self.send))
        let model = AIModel(vault: AIVault(store: AIMemoryStore(), rootKey: try ContentRootKey.generate()), engine: engine,
                            modelStore: LocalOpenModelStore(directory: nil), bridge: bridge)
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
