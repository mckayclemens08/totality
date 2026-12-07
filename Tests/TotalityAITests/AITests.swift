import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

private final class AIMemoryStore: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]

    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { blobs.removeValue(forKey: name) } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
    func exists(_ name: String) throws -> Bool { lock.withLock { blobs[name] != nil } }
}

@MainActor
private final class FakeAIBridge: AISourceBridge {
    var itemsByModule: [ModuleID: [AIContextItem]] = [:]
    private(set) var fetchedModules: [ModuleID] = []
    private(set) var listedModules: [ModuleID] = []
    var selectionError: AISourceBridgeError?
    var beforeSelection: (@MainActor () async -> Void)?
    var beforeExecution: (@MainActor () async -> Void)?
    var executionError: AISourceBridgeError?
    private(set) var executedActions: [(AIProposedAction, String?)] = []

    func fetchItems(for module: ModuleID, limit: Int) async throws -> [AIContextItem] {
        fetchedModules.append(module)
        listedModules.append(module)
        return Array((itemsByModule[module] ?? []).prefix(limit))
    }

    func fetchItem(_ selection: AIAskContext) async throws -> AIContextItem? {
        fetchedModules.append(selection.module)
        await beforeSelection?()
        if let selectionError { throw selectionError }
        return itemsByModule[selection.module]?.first { $0.id == selection.id }
    }

    func execute(_ action: AIProposedAction, editedBody: String?) async throws -> String {
        executedActions.append((action, editedBody))
        await beforeExecution?()
        if let executionError { throw executionError }
        return action.kind == .replyEmail ? "Approved · sent" : "Approved · done"
    }
}

private actor RecordingAIEngine: AIInferenceEngine {
    private(set) var answerCount = 0
    private(set) var selected: [AIContextItem] = []
    private(set) var broadReads: [ModuleID] = []
    private(set) var proposalModules: Set<ModuleID> = []
    private let reply: AIEngineReply

    init(reply: AIEngineReply = AIEngineReply(answer: "Done")) { self.reply = reply }

    func answer(question: String, about: AIContextItem?, grantedRead: Set<ModuleID>, grantedPropose: Set<ModuleID>,
                context: [ModuleID: [AIContextItem]], now: Date) async throws -> AIEngineReply {
        answerCount += 1
        if let about { selected.append(about) }
        broadReads += context.keys
        proposalModules = grantedPropose
        return reply
    }
}

@MainActor
@Suite("Ask Totality AI")
struct AITests {
    private func makeModel(
        store: AIMemoryStore = AIMemoryStore(),
        key: ContentRootKey? = nil,
        bridge: FakeAIBridge = FakeAIBridge(),
        engine: (any AIInferenceEngine)? = nil,
        clock: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_795_000_000) }
    ) throws -> (AIModel, AIMemoryStore, ContentRootKey, FakeAIBridge) {
        let rootKey = try key ?? ContentRootKey.generate()
        let vault = AIVault(store: store, rootKey: rootKey)
        let model = AIModel(vault: vault, engine: engine, modelStore: LocalOpenModelStore(directory: nil), bridge: bridge, clock: clock)
        return (model, store, rootKey, bridge)
    }

    @Test func startsWithAccessToNothingAndNeverReadsUngrantedModules() async throws {
        let bridge = FakeAIBridge()
        bridge.itemsByModule[.calendar] = [
            AIContextItem(id: "e1", module: .calendar, title: "Dinner with Sam", detail: "6:30 PM"),
        ]
        let (model, _, _, _) = try makeModel(bridge: bridge)
        await model.load()

        #expect(!model.hasAnyGrant)
        #expect(model.orderedGrants.allSatisfy { !$0.read && !$0.propose })

        await model.ask("What's on my calendar Saturday?")
        #expect(bridge.fetchedModules.isEmpty)
        #expect(model.missingGrant == .calendar)
        let reply = try #require(model.messages.last)
        #expect(reply.role == .assistant)
        #expect(reply.text.contains("calendar"))
    }

    @Test func enablingReadReadsOnlyGrantedModulesAndLogsActivity() async throws {
        let bridge = FakeAIBridge()
        bridge.itemsByModule[.calendar] = [
            AIContextItem(id: "e1", module: .calendar, title: "Dinner with Sam", detail: "Sat 6:30 PM"),
        ]
        bridge.itemsByModule[.mail] = [
            AIContextItem(id: "m1", module: .mail, title: "Re: Saturday plans", detail: "Marco Ruiz", metadata: ["sender": "Marco Ruiz", "email": "marco@usetotality.com"]),
        ]
        let (model, _, _, _) = try makeModel(bridge: bridge)
        await model.load()

        await model.setGrant(.calendar, scope: .read, to: true)
        await model.ask("What is on my calendar?")

        #expect(bridge.fetchedModules == [.calendar])
        #expect(!bridge.fetchedModules.contains(.mail))
        let last = try #require(model.messages.last)
        #expect(last.text.contains("Dinner with Sam"))
        #expect(last.sourcesRead.map(\.module) == [.calendar])
        #expect(model.activity.contains { $0.kind == .read && $0.module == .calendar })
    }

    @Test func proposeScopeRulesAndWeatherHasNoPropose() async throws {
        let (model, _, _, _) = try makeModel()
        await model.load()

        // Propose automatically turns on Read.
        await model.setGrant(.mail, scope: .propose, to: true)
        #expect(model.grants[.mail]?.read == true)
        #expect(model.grants[.mail]?.propose == true)

        // Turning Read off revokes Propose as well.
        await model.setGrant(.mail, scope: .read, to: false)
        #expect(model.grants[.mail]?.read == false)
        #expect(model.grants[.mail]?.propose == false)

        // Weather is read-only (no Propose switch).
        await model.setGrant(.weather, scope: .propose, to: true)
        #expect(model.grants[.weather]?.propose == false)
        #expect(model.grants[.weather]?.read == false)
    }

    @Test func outboundEmailReplyRequiresExplicitApprovalAndSupportsEditingAndDeclining() async throws {
        let bridge = FakeAIBridge()
        bridge.itemsByModule[.mail] = [
            AIContextItem(
                id: "m1",
                module: .mail,
                title: "Saturday plans",
                detail: "Marco Ruiz",
                body: "Does Saturday work?",
                metadata: ["sender": "Marco Ruiz", "email": "marco@usetotality.com"]
            ),
        ]
        let (model, _, _, _) = try makeModel(bridge: bridge)
        await model.load()
        await model.setGrant(.mail, scope: .propose, to: true)

        await model.ask("Draft a reply to Marco's email")
        let replyMessage = try #require(model.messages.last)
        let proposal = try #require(replyMessage.proposal)
        #expect(proposal.kind == .replyEmail)
        #expect(proposal.status == .pending)
        // Nothing executed automatically before explicit approval.
        #expect(bridge.executedActions.isEmpty)

        await model.approve(messageID: replyMessage.id, editedBody: "Saturday morning works at 8!")
        #expect(bridge.executedActions.count == 1)
        #expect(bridge.executedActions[0].1 == "Saturday morning works at 8!")
        #expect(model.messages.last?.proposal?.status == .approved)
        #expect(model.activity.contains { $0.id == proposal.id && $0.outcome == .ok })

        await model.approve(messageID: replyMessage.id)
        #expect(bridge.executedActions.count == 1)

        // Declining a second proposal never executes it.
        await model.ask("Draft another reply to Marco")
        let second = try #require(model.messages.last)
        let secondProp = try #require(second.proposal)
        await model.decline(messageID: second.id)
        #expect(bridge.executedActions.count == 1)
        #expect(model.messages.last?.proposal?.status == .declined)
        #expect(model.activity.contains { $0.id == secondProp.id && $0.outcome == .declined })
    }

    @Test func sealedVaultPersistsGrantsActivityAndTurnEverythingOffAcrossReload() async throws {
        let store = AIMemoryStore()
        let key = try ContentRootKey.generate()
        let (first, _, _, _) = try makeModel(store: store, key: key)
        await first.load()
        await first.setGrant(.tasks, scope: .propose, to: true)
        await first.setGrant(.calendar, scope: .read, to: true)

        let (second, _, _, _) = try makeModel(store: store, key: key)
        await second.load()
        #expect(second.grants[.tasks]?.propose == true)
        #expect(second.grants[.calendar]?.read == true)
        #expect(!second.activity.isEmpty)

        await second.turnEverythingOff()
        let (third, _, _, _) = try makeModel(store: store, key: key)
        await third.load()
        #expect(!third.hasAnyGrant)
    }

    @Test func clearsActivityOlderThan30DaysAndPreparesLocalOpenModel() async throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        final class Clock: @unchecked Sendable {
            var now: Date
            init(_ now: Date) { self.now = now }
        }
        let clock = Clock(now.addingTimeInterval(-35 * 86_400))
        let (model, _, _, _) = try makeModel(clock: { clock.now })
        await model.load()
        await model.setGrant(.calendar, scope: .read, to: true)
        clock.now = now
        await model.setGrant(.reader, scope: .read, to: true)

        #expect(model.activity.count == 2)
        await model.clearActivityOlderThan30Days()
        #expect(model.activity.count == 1)
        #expect(model.activity.first?.module == .reader)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("ai-model-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let localStore = LocalOpenModelStore(directory: tempDir, minimumValidBytes: 4)
        let localModel = AIModel(vault: AIVault(store: AIMemoryStore(), rootKey: try ContentRootKey.generate()), modelStore: localStore)
        await localModel.load()
        #expect(!localModel.localModelStatus.isReady)
        await localModel.downloadLocalModel()
        #expect(localModel.localModelStatus.isReady)
        #expect(localStore.readyModelURL != nil)
        await localModel.removeLocalModel()
        #expect(!localModel.localModelStatus.isReady)
    }

    @Test func summaryCanRetryTheSameItemAfterReadIsGranted() async throws {
        let bridge = FakeAIBridge()
        let selected = AIAskContext(id: "selected", module: .mail)
        bridge.itemsByModule[.mail] = [
            AIContextItem(id: selected.id, module: .mail, title: "Timetable", detail: "", body: "The train leaves at noon."),
        ]
        let (model, _, _, _) = try makeModel(bridge: bridge)
        await model.load()
        let conversationID = UUID()
        await model.summarize(selected, conversationID: conversationID)
        #expect(model.missingGrant == .mail)
        #expect(bridge.fetchedModules.isEmpty)

        await model.retryWithAccess(to: .mail, once: false, conversationID: conversationID)
        #expect(model.grants[.mail]?.read == true)
        #expect(model.missingGrant == nil)
        #expect(bridge.fetchedModules == [.mail])
        #expect(model.messages.last?.conversationID == conversationID)
        #expect(model.messages.last?.text.contains("train leaves at noon") == true)
    }

    @Test func selectedSummaryDoesNotUseOtherGrantedMail() async throws {
        let bridge = FakeAIBridge()
        bridge.itemsByModule[.mail] = [
            AIContextItem(id: "different", module: .mail, title: "Unrelated test invitation", detail: ""),
            AIContextItem(id: "selected", module: .mail, title: "Rail timetable", detail: "", body: "The train leaves at noon."),
        ]
        let (model, _, _, _) = try makeModel(bridge: bridge)
        await model.load()
        await model.setGrant(.mail, scope: .read, to: true)
        let conversationID = UUID()
        await model.summarize(AIAskContext(id: "selected", module: .mail),
                              conversationID: conversationID)

        #expect(bridge.fetchedModules == [.mail])
        let reply = try #require(model.messages.last)
        #expect(reply.conversationID == conversationID)
        #expect(reply.text.contains("train leaves at noon"))
        #expect(!reply.text.contains("Unrelated test invitation"))
        #expect(reply.sourcesRead.map(\.module) == [.mail])
    }

    @Test func aDismissedAccountModelIgnoresALateSummaryCallback() async throws {
        let bridge = FakeAIBridge()
        let (model, _, _, _) = try makeModel(bridge: bridge)
        await model.load()
        await model.setGrant(.mail, scope: .read, to: true)
        await model.close()
        await model.summarize(AIAskContext(id: "message:late", module: .mail))
        #expect(model.messages.isEmpty)
        #expect(bridge.fetchedModules.isEmpty)
    }

    @Test func exactSelectionReadsPastTheFirstPageAndIgnoresDuplicateTitles() async throws {
        let bridge = FakeAIBridge()
        bridge.itemsByModule[.tasks] = (0..<30).map {
            AIContextItem(id: "task-\($0)", module: .tasks, title: "Trail supplies", body: "Pick up poles.")
        } + [AIContextItem(id: "selected", module: .tasks, title: "Trail supplies", body: "Pack the repaired stove.")]
        let (model, _, _, _) = try makeModel(bridge: bridge)
        await model.load()
        await model.setGrant(.tasks, scope: .read, to: true)
        await model.summarize(AIAskContext(id: "selected", module: .tasks))

        #expect(model.messages.last?.text.contains("repaired stove") == true)
        #expect(model.messages.last?.text.contains("poles") == false)
        #expect(bridge.listedModules.isEmpty)
    }

    @Test func exactSelectionRecordsOnlyItsModuleRead() async throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let bridge = FakeAIBridge()
        bridge.itemsByModule[.tasks] = [
            AIContextItem(id: "selected", module: .tasks, title: "Pack for the hike", body: "Bring the repaired stove.")
        ]
        let (model, store, key, _) = try makeModel(bridge: bridge, clock: { now })
        await model.load()
        await model.setGrant(.tasks, scope: .read, to: true)
        await model.setGrant(.mail, scope: .read, to: true)
        await model.summarize(AIAskContext(id: "selected", module: .tasks))

        #expect(bridge.fetchedModules == [.tasks])
        #expect(bridge.listedModules.isEmpty)
        #expect(model.grants[.tasks]?.lastUsed == now)
        #expect(model.grants[.mail]?.lastUsed == nil)
        let reads = model.activity.filter { $0.kind == .read }
        #expect(reads.map(\.module) == [.tasks])
        #expect(reads.first?.what == "Pack for the hike")
        let reply = try #require(model.messages.last)
        #expect(reply.sourcesRead.map(\.module) == [.tasks])
        #expect(reply.sourcesRead.map(\.count) == [1])

        let vault = AIVault(store: store, rootKey: key)
        #expect(await vault.grants()?.first { $0.module == .tasks }?.lastUsed == now)
        #expect(await vault.activity()?.filter { $0.kind == .read } == reads)
    }

    @Test func unavailableUnreadableAndUnsupportedSelectionsGetDistinctReplies() async throws {
        let bridge = FakeAIBridge()
        let (model, _, _, _) = try makeModel(bridge: bridge)
        await model.load()
        await model.setGrant(.mail, scope: .read, to: true)
        let selected = AIAskContext(id: "message:selected", module: .mail)
        await model.summarize(selected)
        #expect(model.messages.last?.text.contains("no longer available") == true)

        bridge.selectionError = .unreadable
        await model.summarize(selected)
        #expect(model.messages.last?.text.contains("no readable text") == true)

        bridge.selectionError = .notSupported
        await model.summarize(selected)
        #expect(model.messages.last?.text.contains("can’t summarize this kind") == true)
        #expect(bridge.listedModules.isEmpty)
    }

    @Test func anUnloadedForecastExplainsWhatIsMissing() async throws {
        let bridge = FakeAIBridge()
        let message = "The forecast for Provo hasn't loaded yet."
        bridge.selectionError = .unavailable(message)
        let (model, _, _, _) = try makeModel(bridge: bridge)
        await model.load()
        await model.setGrant(.weather, scope: .read, to: true)
        await model.summarize(AIAskContext(id: "provo", module: .weather))

        #expect(bridge.fetchedModules == [.weather])
        #expect(model.messages.last?.text == message)
        #expect(model.messages.last?.sourcesRead.isEmpty == true)
        #expect(model.grants[.weather]?.lastUsed == nil)
        #expect(!model.activity.contains { $0.kind == .read })
    }

    @Test func itemConsentKeepsContentOutOfInferenceAndTheVaultUntilTheTap() async throws {
        let bridge = FakeAIBridge()
        let selected = AIContextItem(id: "mail-42", module: .mail, title: "Project launch", detail: "Elena Vance",
                                     body: "Confirm the rollout window.", metadata: ["filename": "launch-plan.pdf"])
        bridge.itemsByModule[.mail] = [
            AIContextItem(id: "other", module: .mail, title: "Other message", body: "Other context"), selected
        ]
        let engine = RecordingAIEngine()
        let (model, store, key, _) = try makeModel(bridge: bridge, engine: engine)
        let vault = AIVault(store: store, rootKey: key)
        let about = AIAskContext(id: selected.id, module: .mail)
        let conversationID = UUID()
        await model.ask("Summarize what she needs", about: about, conversationID: conversationID)

        #expect(model.missingGrant(in: conversationID) == .mail)
        #expect(model.canAllowOnce(for: .mail, in: conversationID))
        #expect(!model.canAllowOnce(for: .mail, in: UUID()))
        #expect(await engine.answerCount == 0)
        #expect(bridge.fetchedModules.isEmpty)
        #expect(model.activity.isEmpty)
        #expect(await vault.activity() == nil)
        let saved = try #require(await vault.messages())
        for message in saved {
            #expect(message.aboutLabel == nil)
            #expect(!message.text.contains(selected.title))
            #expect(!message.text.contains(selected.detail))
            #expect(!message.text.contains("launch-plan.pdf"))
        }

        await model.retryWithAccess(to: .mail, once: true, conversationID: conversationID)
        await model.retryWithAccess(to: .mail, once: true, conversationID: conversationID)
        #expect(bridge.fetchedModules == [.mail])
        #expect(bridge.listedModules.isEmpty)
        #expect(await engine.selected == [selected])
        #expect(await engine.answerCount == 1)
        #expect(await engine.broadReads.isEmpty)
        #expect(await engine.proposalModules.isEmpty)
        #expect(model.grants[.mail] == AIAccessGrant.emptyGrants[.mail])
        #expect(await vault.grants() == nil)

        await model.ask("What else does she need?", about: about, conversationID: conversationID)
        #expect(model.missingGrant == .mail)
        #expect(await engine.selected == [selected])
    }

    @Test func revokingReadWhileTheItemIsLoadingDiscardsTheResult() async throws {
        let bridge = FakeAIBridge()
        bridge.itemsByModule[.mail] = [AIContextItem(id: "selected", module: .mail, title: "Timetable", body: "Noon")]
        let engine = RecordingAIEngine()
        let (model, _, _, _) = try makeModel(bridge: bridge, engine: engine)
        await model.load()
        await model.setGrant(.mail, scope: .read, to: true)
        bridge.beforeSelection = { await model.setGrant(.mail, scope: .read, to: false) }
        await model.summarize(AIAskContext(id: "selected", module: .mail))
        #expect(bridge.fetchedModules == [.mail])
        #expect(await engine.selected.isEmpty)
        #expect(model.messages.allSatisfy { $0.role == .user })
        #expect(!model.activity.contains { $0.kind == .read })
    }

    @Test func engineRejectsFocusedContentWithoutAuthorization() async throws {
        let item = AIContextItem(id: "reader-1", module: .reader, title: "Private filename", body: "Private text")
        let reply = try await LocalOpenModelEngine().answer(
            question: "Summarize this", about: item, grantedRead: [], grantedPropose: [], context: [:], now: Date()
        )
        #expect(reply.missingPermission == .reader)
        #expect(reply.readSummary.isEmpty)
        #expect(!reply.answer.contains(item.title))
        #expect(!reply.answer.contains(item.body))
    }

    @Test(arguments: [true, false])
    func focusedEmailOnlyAnnouncesAValidReplyDraft(_ hasSenderAddress: Bool) async throws {
        let address = "elena@example.com"
        let metadata = hasSenderAddress ? ["sender": "Elena Vance", "email": address] : [:]
        let item = AIContextItem(id: "mail-42", module: .mail, title: "Rollout window", detail: "From Elena Vance",
                                 body: "Can we start the rollout on Thursday?", metadata: metadata)
        let reply = try await LocalOpenModelEngine().answer(
            question: "Draft a reply to this email", about: item, grantedRead: [.mail], grantedPropose: [.mail],
            context: [:], now: Date()
        )

        #expect(reply.answer.contains("Here's what I drafted for your review:") == hasSenderAddress)
        if hasSenderAddress {
            let proposal = try #require(reply.proposal)
            #expect(proposal.isValid(body: proposal.body))
            #expect(proposal.recipientEmail == address)
            #expect(proposal.body.hasPrefix("Hi Elena Vance,"))
        }
    }

    @Test func appBridgePassesSenderMetadataForFocusedMessagesAndThreads() throws {
        // The app bridge lives outside the package test targets.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("App/Totality/AppAIToolBridge.swift"), encoding: .utf8)
        let fetch = try #require(source.components(separatedBy: "func fetchItem(").dropFirst().first)
        let mail = try #require(fetch.components(separatedBy: "case .mail:").dropFirst().first?.components(separatedBy: "case .tasks:").first)
        #expect(mail.contains("metadata: [\"sender\": message.from.displayName, \"email\": message.from.address]"))
        #expect(mail.contains("let latest = thread.latest"))
        #expect(mail.contains("metadata: [\"sender\": latest.from.displayName, \"email\": latest.from.address]"))
    }

    @Test(arguments: [ModuleID.web, .clock, .photos, .calls, .news, .social])
    func newAskSourcesOnlyReadAfterOptInAndExplainEmptySources(_ module: ModuleID) async throws {
        let bridge = FakeAIBridge()
        let (model, _, _, _) = try makeModel(bridge: bridge)
        let header = AIAskContext(module: module)
        await model.summarize(header)
        #expect(model.missingGrant == module)
        #expect(!model.canAllowOnce(for: module, in: nil))
        #expect(bridge.fetchedModules.isEmpty)

        await model.retryWithAccess(to: module, once: false, conversationID: nil)
        #expect(model.messages.last?.text.contains("no readable content") == true)
        #expect(bridge.fetchedModules == [module])
        bridge.itemsByModule[module] = [AIContextItem(id: "local", module: module, title: "Loaded summary", detail: "Available")]
        await model.summarize(header)
        #expect(model.grants[module]?.supportsPropose == false)
        #expect(model.messages.last?.text.contains("Loaded summary") == true)
        #expect(model.messages.last?.sourcesRead.map(\.module) == [module])
    }

    @Test func excludedItemsNeedAReadGrantAndCannotBeAllowedOnce() async throws {
        let (model, _, _, bridge) = try makeModel()
        for selection in [AIAskContext(id: "private", module: .web, allowsOneTimeRead: false),
                          AIAskContext(id: "journal", module: .reader, allowsOneTimeRead: false),
                          AIAskContext(id: "call", module: .calls)] {
            await model.summarize(selection)
            await model.retryWithAccess(to: selection.module, once: true, conversationID: nil)
            #expect(!model.canAllowOnce(for: selection.module, in: nil))
            #expect(bridge.fetchedModules.isEmpty)
        }
    }

    @Test func privatePageRequiresPersistentReadAndLeavesNoHistoryOrActivityContent() async throws {
        let bridge = FakeAIBridge()
        bridge.itemsByModule[.web] = [AIContextItem(id: "private", module: .web, title: "Private page", body: "Page words")]
        let (model, store, key, _) = try makeModel(bridge: bridge)
        let selection = AIAskContext(id: "private", module: .web, isEphemeral: true)
        let conversationID = UUID()
        await model.summarize(selection, conversationID: conversationID)
        #expect(!model.canAllowOnce(for: .web, in: conversationID))
        #expect(bridge.fetchedModules.isEmpty)
        await model.retryWithAccess(to: .web, once: false, conversationID: conversationID)
        #expect(model.messages.last?.text.contains("Page words") == true)
        #expect(bridge.fetchedModules == [.web])
        #expect(model.activity.allSatisfy { $0.kind == .grant })

        let vault = AIVault(store: store, rootKey: key)
        #expect(await vault.messages() == nil)
        model.discardEphemeralAnswers()
        #expect(model.messages.isEmpty)
    }

    @Test func wrongReceiverAndMalformedDraftsNeverReachTheProposalCard() async throws {
        let bad = [
            AIProposedAction(kind: .replyEmail, module: .tasks, title: "Send?", recipientOrTarget: "elena@example.com", body: "Yes"),
            AIProposedAction(kind: .replyEmail, module: .mail, title: "Send?", recipientOrTarget: "elena@example.com",
                             body: "Yes", metadata: ["to": "other@example.com"]),
            AIProposedAction(kind: .createCalendarEvent, module: .calendar, title: "Schedule?", body: "Train",
                             metadata: ["when": "nan"]),
            AIProposedAction(kind: .createTask, module: .tasks, title: "Add?", body: "  "),
        ]
        for proposal in bad {
            let engine = RecordingAIEngine(reply: AIEngineReply(answer: "Draft", proposal: proposal))
            let (model, _, _, bridge) = try makeModel(engine: engine)
            await model.load()
            for module in [ModuleID.tasks, .mail, .calendar] { await model.setGrant(module, scope: .propose, to: true) }
            await model.ask("Draft this")
            let message = try #require(model.messages.last)
            #expect(message.proposal == nil)
            #expect(!model.activity.contains { $0.kind == .proposed })
            await model.approve(messageID: message.id)
            #expect(bridge.executedActions.isEmpty)
        }
    }

    @Test func approvalRechecksAccessAndRejectsBlankEditsAndDuplicateTaps() async throws {
        let proposal = AIProposedAction(kind: .createTask, module: .tasks, title: "Add task?", body: "Pack the stove")
        let (model, _, _, bridge) = try makeModel(engine: RecordingAIEngine(reply: .init(answer: "Draft", proposal: proposal)))
        await model.load()
        await model.setGrant(.tasks, scope: .propose, to: true)
        await model.ask("Draft this")
        let message = try #require(model.messages.last)
        await model.setGrant(.tasks, scope: .read, to: false)
        await model.approve(messageID: message.id)
        await model.setGrant(.tasks, scope: .propose, to: true)
        await model.approve(messageID: message.id, editedBody: "\n  ")
        #expect(bridge.executedActions.isEmpty)
        bridge.beforeExecution = { await model.approve(messageID: message.id) }
        await model.approve(messageID: message.id)
        await model.approve(messageID: message.id)
        #expect(bridge.executedActions.count == 1)
        #expect(model.messages.last?.proposal?.status == .approved)
    }

    @Test func aFailedDraftStaysPendingUntilAnotherExplicitApproval() async throws {
        let proposal = AIProposedAction(kind: .createTask, module: .tasks, title: "Add task?", body: "Pack the stove")
        let (model, _, _, bridge) = try makeModel(engine: RecordingAIEngine(reply: .init(answer: "Draft", proposal: proposal)))
        await model.load()
        await model.setGrant(.tasks, scope: .propose, to: true)
        await model.ask("Draft this")
        let message = try #require(model.messages.last)
        bridge.executionError = .failed("Tasks couldn't add that right now.")
        await model.approve(messageID: message.id)
        #expect(model.messages.last?.proposal?.status == .pending)
        #expect(bridge.executedActions.count == 1)
        bridge.executionError = nil
        await model.approve(messageID: message.id)
        #expect(model.messages.last?.proposal?.status == .approved)
        #expect(bridge.executedActions.count == 2)
    }

    @Test func staleUnsupportedGrantsAndMisroutedSavedActionsAreDropped() async throws {
        let store = AIMemoryStore()
        let key = try ContentRootKey.generate()
        let vault = AIVault(store: store, rootKey: key)
        try await vault.saveGrants([AIAccessGrant(module: .messages, name: "Messages", read: true, propose: true)])
        let saved = AIMessage(role: .assistant, text: "Draft", proposal: .init(
            kind: .replyEmail, module: .messages, title: "Send?", recipientOrTarget: "elena@example.com", body: "Yes"
        ))
        try await vault.saveMessages([saved])
        let (model, _, _, bridge) = try makeModel(store: store, key: key)
        await model.load()
        #expect(model.grants[.messages]?.read == true)
        #expect(model.grants[.messages]?.supportsPropose == false)
        #expect(model.grantedProposeModules.isEmpty)
        #expect(model.messages.last?.proposal == nil)
        await model.approve(messageID: saved.id)
        #expect(bridge.executedActions.isEmpty)
    }
}

@Suite("Local model download")
struct ModelDownloadHashTests {
    @Test("A downloaded file's hash is read in pieces and matches SHA-256")
    func hashMatches() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        // Bigger than one 4 MB piece, so the loop runs more than once.
        try Data(repeating: 0x61, count: 5 * 1024 * 1024).write(to: url)
        #expect(GGUFDownloadTransfer.sha256Hex(of: url) == "a29968fad2e782aa9f2040a35f05adb97ed8979eb1f572c8c8ea78637e275f3c")
        try Data("abc".utf8).write(to: url)
        #expect(GGUFDownloadTransfer.sha256Hex(of: url) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test("The pinned model has a published hash to check against")
    func pinned() {
        #expect(LocalOpenModelStore.expectedSHA256.count == 64)
        #expect(LocalOpenModelStore.defaultDownloadURL.absoluteString.contains("/resolve/91cad51170dc346986eccefdc2dd33a9da36ead9/"))
    }
}

@Suite("Ask Totality scroll behavior")
struct AIScrollTests {
    @Test("Scroll follows at bottom or when sending own prompt, pauses when reading earlier messages")
    func followsAtBottomOrOwn() {
        #expect(AIScroll.follows(atBottom: true, newestIsOwn: false))
        #expect(AIScroll.follows(atBottom: false, newestIsOwn: true))
        #expect(!AIScroll.follows(atBottom: false, newestIsOwn: false))
    }
}
