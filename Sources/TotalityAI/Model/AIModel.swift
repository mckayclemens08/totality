import Foundation
import Observation
import TotalityCore

/// Ask Totality state (issue 252). Runs completely on the iPhone, starts with access to nothing,
/// seals all grants and activity on device, and always asks before executing outward or proposed changes.
@MainActor
@Observable
public final class AIModel {
    public enum Phase: Equatable {
        case idle, loading, ready, thinking
    }

    public private(set) var phase = Phase.idle
    public private(set) var grants: [ModuleID: AIAccessGrant] = AIAccessGrant.emptyGrants
    public private(set) var activity: [AIActivityEntry] = []
    public private(set) var messages: [AIMessage] = []
    public private(set) var localModelStatus: LocalModelStatus
    public var notice: String?
    public var missingGrant: ModuleID? {
        guard let request = permissionRequest, grants[request.module]?.read == false else { return nil }
        return request.module
    }
    private var permissionRequest: PermissionRequest?

    private struct PermissionRequest {
        let id = UUID()
        let module: ModuleID
        let question: String
        let about: AIAskContext?
        let summaryOnly: Bool
        let conversationID: UUID?
    }

    @ObservationIgnored public var bridge: (any AISourceBridge)?
    @ObservationIgnored private let vault: AIVault
    @ObservationIgnored private let engine: any AIInferenceEngine
    @ObservationIgnored private let modelStore: LocalOpenModelStore
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var currentTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var downloadID: UUID?
    @ObservationIgnored private var turnID: UUID?
    @ObservationIgnored private var activeReadModules: Set<ModuleID> = []
    @ObservationIgnored private var ephemeralMessageIDs: Set<UUID> = []
    @ObservationIgnored private var approving: Set<UUID> = []
    @ObservationIgnored private var closed = false

    public init(
        vault: AIVault,
        engine: (any AIInferenceEngine)? = nil,
        modelStore: LocalOpenModelStore = LocalOpenModelStore(),
        bridge: (any AISourceBridge)? = nil,
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        self.vault = vault
        self.modelStore = modelStore
        self.engine = engine ?? LocalOpenModelEngine(modelStore: modelStore)
        self.bridge = bridge
        self.clock = clock
        self.localModelStatus = modelStore.status()
    }

    /// Ordered grant rows for the Access screen, matching the design artboard.
    public var orderedGrants: [AIAccessGrant] {
        AIAccessGrant.defaultOrder.compactMap { grants[$0.module] }
    }

    public var hasAnyGrant: Bool {
        grants.values.contains { $0.isAnyGranted }
    }

    public var grantedReadModules: Set<ModuleID> {
        Set(grants.values.filter(\.read).map(\.module))
    }

    public var grantedProposeModules: Set<ModuleID> {
        Set(grants.values.filter { $0.read && $0.supportsPropose && $0.propose }.map(\.module))
    }

    public var glance: ModuleGlance? {
        guard phase == .ready || phase == .thinking else { return nil }
        if !hasAnyGrant {
            return ModuleGlance(lines: ["Choose what it can see"], isQuiet: true)
        }
        let grantedCount = grantedReadModules.count
        let label = grantedCount == 1 ? "1 module granted · On this iPhone" : "\(grantedCount) modules granted · On this iPhone"
        return ModuleGlance(lines: [label])
    }

    // MARK: Lifecycle

    public func load() async {
        guard !closed, phase == .idle || phase == .loading else { return }
        phase = .loading
        let savedGrants = await vault.grants()
        let savedActivity = await vault.activity()
        let savedMessages = await vault.messages()
        guard !closed, phase == .loading else { return }
        if let savedGrants {
            var merged = AIAccessGrant.emptyGrants
            for item in savedGrants {
                guard let supported = merged[item.module] else { continue }
                merged[item.module] = AIAccessGrant(
                    module: item.module,
                    name: supported.name,
                    supportsPropose: supported.supportsPropose,
                    read: item.read,
                    propose: item.read && item.propose,
                    lastUsed: item.lastUsed
                )
            }
            grants = merged
        } else {
            grants = AIAccessGrant.emptyGrants
        }
        activity = (savedActivity ?? []).sorted { $0.date > $1.date }
        messages = (savedMessages ?? []).map { saved in
            var message = saved
            if let proposal = message.proposal, !proposal.isValid(body: proposal.body) { message.proposal = nil }
            return message
        }
        localModelStatus = modelStore.status()
        phase = .ready
        if await modelStore.hasActiveDownload(), !closed { startDownload() }
    }

    public func close() async {
        closed = true
        stopThinking()
        discardEphemeralAnswers()
        cancelModelDownload()
        if let localEngine = engine as? LocalOpenModelEngine {
            await localEngine.unload()
        }
        await vault.close()
    }

    // MARK: Grants

    public func setGrant(_ module: ModuleID, scope: AIScope, to enabled: Bool) async {
        guard !closed, var current = grants[module] else { return }
        let now = clock()
        switch scope {
        case .read:
            current.read = enabled
            if !enabled { current.propose = false }
        case .propose:
            guard current.supportsPropose else { return }
            current.propose = enabled
            if enabled { current.read = true }
        }
        grants[module] = current
        if scope == .read, !enabled, activeReadModules.contains(module) { stopThinking() }
        let scopeName = scope == .read ? "Read" : "Propose"
        let actionWord = enabled ? "turned on" : "turned off"
        await appendActivity(AIActivityEntry(
            date: now,
            moduleName: "Settings",
            module: module,
            kind: .grant,
            what: "\(scopeName) \(actionWord) for \(current.name)",
            result: "By you",
            outcome: .info
        ))
        try? await vault.saveGrants(orderedGrants)
    }

    public func turnEverythingOff() async {
        stopThinking()
        let now = clock()
        for key in grants.keys {
            grants[key]?.read = false
            grants[key]?.propose = false
        }
        await appendActivity(AIActivityEntry(
            date: now,
            moduleName: "Settings",
            kind: .grant,
            what: "Turned everything off",
            result: "By you",
            outcome: .info
        ))
        try? await vault.saveGrants(orderedGrants)
    }

    // MARK: Local model setup

    public func downloadLocalModel() async {
        startDownload()
        await downloadTask?.value
    }

    private func startDownload() {
        guard downloadTask == nil, !localModelStatus.isReady else { return }
        let id = UUID()
        downloadID = id
        localModelStatus = .downloading(progress: 0)
        let store = modelStore
        let task = Task { @MainActor [weak self] in
            do {
                let status = try await store.prepareLocalEngine { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.downloadID == id else { return }
                        self.localModelStatus = .downloading(progress: progress)
                    }
                }
                guard let self, self.downloadID == id else { return }
                self.localModelStatus = status
            } catch is CancellationError {
                guard let self, self.downloadID == id else { return }
                self.localModelStatus = store.status()
            } catch {
                guard let self, self.downloadID == id else { return }
                self.localModelStatus = .failed(error.localizedDescription)
            }
            self?.downloadID = nil
            self?.downloadTask = nil
        }
        downloadTask = task
    }

    public func cancelModelDownload() {
        downloadID = nil
        downloadTask?.cancel()
        downloadTask = nil
        localModelStatus = modelStore.status()
    }

    public func removeLocalModel() async {
        stopThinking()
        cancelModelDownload()
        if let localEngine = engine as? LocalOpenModelEngine {
            await localEngine.unload()
        }
        if let updated = try? modelStore.removeDownloadedModel() {
            localModelStatus = updated
        }
    }

    // MARK: Asking and approving

    public func ask(_ question: String, about: AIAskContext? = nil, conversationID: UUID? = nil) async {
        await ask(question, about: about, summaryOnly: false, conversationID: conversationID)
    }

    public func summarize(_ about: AIAskContext?, conversationID: UUID? = nil) async {
        let question = about?.isItem == true ? "Summarize this." : "Summarize the information I can see."
        await ask(question, about: about, summaryOnly: true, conversationID: conversationID)
    }

    public func missingGrant(in conversationID: UUID?) -> ModuleID? {
        guard permissionRequest?.conversationID == conversationID else { return nil }
        return missingGrant
    }

    public func canAllowOnce(for module: ModuleID, in conversationID: UUID?) -> Bool {
        guard missingGrant(in: conversationID) == module, let about = permissionRequest?.about else { return false }
        return about.module == module && about.isItem && about.allowsOneTimeRead
    }

    public func retryWithAccess(to module: ModuleID, once: Bool, conversationID: UUID?,
                                canUse: @MainActor () -> Bool = { true }) async {
        guard !closed, canUse(), phase == .ready, missingGrant(in: conversationID) == module,
              let request = permissionRequest else { return }
        if once {
            guard canAllowOnce(for: module, in: conversationID) else { return }
        } else {
            await setGrant(module, scope: .read, to: true)
            guard canUse(), permissionRequest?.id == request.id, grants[module]?.read == true else { return }
        }
        await ask(request.question, about: request.about, summaryOnly: request.summaryOnly,
                  conversationID: conversationID, readOnce: once, retrying: true)
    }

    private func ask(_ rawQuestion: String, about: AIAskContext?, summaryOnly: Bool,
                     conversationID: UUID?, readOnce: Bool = false, retrying: Bool = false) async {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !closed, !Task.isCancelled, !question.isEmpty,
              about?.isEphemeral != true || conversationID != nil else { return }
        if phase == .idle || phase == .loading { await load() }
        guard !closed, !Task.isCancelled, phase == .ready || phase == .thinking else { return }
        stopThinking()
        let id = UUID()
        turnID = id
        let now = clock()
        let selected = about.flatMap { $0.isItem ? $0 : nil }
        let granted = grantedReadModules
        let readSet = about.map { granted.intersection([$0.module]) } ?? granted
        let proposeSet = summaryOnly || selected != nil ? [] : grantedProposeModules
        activeReadModules = readSet
        if readOnce, let selected { activeReadModules.insert(selected.module) }
        phase = .thinking
        if !retrying {
            await appendMessage(AIMessage(role: .user, text: question, date: now, conversationID: conversationID),
                                ephemeral: about?.isEphemeral == true)
        }
        guard turnID == id else { return }
        guard !Task.isCancelled else { finishThinking(); return }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.turnID == id { self.finishThinking() } }
            await self.runTurn(question: question, about: about, selected: selected, summaryOnly: summaryOnly,
                               readSet: readSet, proposeSet: proposeSet, readOnce: readOnce, id: id,
                               now: now, conversationID: conversationID)
        }
        currentTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func stopThinking() {
        finishThinking()
        permissionRequest = nil
    }

    private func finishThinking() {
        turnID = nil
        activeReadModules = []
        currentTask?.cancel()
        currentTask = nil
        if phase == .thinking { phase = .ready }
    }

    private func runTurn(question: String, about: AIAskContext?, selected: AIAskContext?, summaryOnly: Bool,
                         readSet: Set<ModuleID>, proposeSet: Set<ModuleID>, readOnce: Bool, id: UUID,
                         now: Date, conversationID: UUID?) async {
        do {
            let reply: AIEngineReply
            if let about, let grant = grants[about.module], !readSet.contains(about.module), !readOnce {
                reply = AIEngineReply(answer: "Allow Ask Totality to read \(grant.name) to use its content here.",
                                      missingPermission: about.module)
            } else if let about, grants[about.module] == nil {
                reply = AIEngineReply(answer: "Ask Totality isn’t available for this module.")
            } else if let selected {
                reply = try await answerAboutItem(selected, question: question, readOnce: readOnce, id: id, now: now)
            } else {
                var context: [ModuleID: [AIContextItem]] = [:]
                if let bridge {
                    for (module, _, _) in AIAccessGrant.defaultOrder where readSet.contains(module) {
                        guard turnID == id, !Task.isCancelled, grants[module]?.read == true else { return }
                        let items = (try? await bridge.fetchItems(for: module, limit: 25))?.filter { $0.module == module } ?? []
                        guard turnID == id, !Task.isCancelled, grants[module]?.read == true else { return }
                        if !items.isEmpty {
                            context[module] = items
                            await recordRead(for: module, items: items, at: now)
                        }
                    }
                }
                if !context.isEmpty { try? await vault.saveGrants(orderedGrants) }
                guard turnID == id, !Task.isCancelled else { return }
                if summaryOnly || about != nil, context.isEmpty {
                    reply = AIEngineReply(answer: "There’s no readable content available to summarize here.")
                } else {
                    reply = try await engine.answer(question: question, about: nil, grantedRead: readSet,
                                                    grantedPropose: proposeSet, context: context, now: now)
                }
            }
            guard turnID == id, !Task.isCancelled else { return }
            let allowedProposal = reply.proposal.flatMap { proposal in
                proposal.status == .pending && proposal.isValid(body: proposal.body)
                    && proposeSet.contains(proposal.kind.module)
                    && grantedProposeModules.contains(proposal.kind.module) ? proposal : nil
            }
            if let proposal = allowedProposal {
                await appendActivity(AIActivityEntry(
                    id: proposal.id, date: now, moduleName: grants[proposal.module]?.name ?? proposal.module.rawValue,
                    module: proposal.module, kind: .proposed, what: "\(proposal.title) \(proposal.body.prefix(80))",
                    result: "Waiting for you", outcome: .info
                ))
            }
            guard turnID == id, !Task.isCancelled else { return }
            if let missing = reply.missingPermission, grants[missing]?.read == false {
                permissionRequest = PermissionRequest(module: missing, question: question, about: about,
                                                      summaryOnly: summaryOnly, conversationID: conversationID)
            }
            await appendMessage(AIMessage(
                role: .assistant, text: reply.answer, date: now, conversationID: conversationID,
                sourcesRead: reply.readSummary, proposal: allowedProposal
            ), ephemeral: about?.isEphemeral == true)
        } catch {
            guard turnID == id, !Task.isCancelled else { return }
            notice = "Ask Totality couldn't finish answering on this iPhone. Nothing was sent or changed."
        }
    }

    private func answerAboutItem(_ selection: AIAskContext, question: String, readOnce: Bool,
                                 id: UUID, now: Date) async throws -> AIEngineReply {
        let module = selection.module
        guard turnID == id, !Task.isCancelled, readOnce || grants[module]?.read == true else {
            throw CancellationError()
        }
        let unavailable = "This item is no longer available to Ask Totality."
        let item: AIContextItem
        do {
            guard let fetched = try await bridge?.fetchItem(selection),
                  fetched.id == selection.id, fetched.module == module else {
                return AIEngineReply(answer: unavailable)
            }
            guard !fetched.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AISourceBridgeError.unreadable
            }
            item = fetched
        } catch let error as AISourceBridgeError {
            return AIEngineReply(answer: error.localizedDescription)
        } catch {
            return AIEngineReply(answer: unavailable)
        }
        guard turnID == id, !Task.isCancelled, readOnce || grants[module]?.read == true else {
            throw CancellationError()
        }
        if readOnce {
            await appendActivity(AIActivityEntry(
                date: now, moduleName: grants[module]?.name ?? module.rawValue, module: module,
                kind: .read, what: "Read one item with your approval", outcome: .info
            ))
        } else if !selection.isEphemeral {
            await recordRead(for: module, items: [item], at: now)
            try? await vault.saveGrants(orderedGrants)
        }
        guard turnID == id, !Task.isCancelled else { throw CancellationError() }
        return try await engine.answer(question: question, about: item, grantedRead: [module],
                                       grantedPropose: [], context: [:], now: now)
    }

    public func approve(messageID: UUID, editedBody: String? = nil) async {
        guard !closed, let index = messages.firstIndex(where: { $0.id == messageID }),
              var proposal = messages[index].proposal,
              proposal.status == .pending, !approving.contains(proposal.id) else { return }
        guard grantedProposeModules.contains(proposal.kind.module) else {
            notice = "Allow proposals for this module before approving this action."
            return
        }
        guard let bridge else {
            notice = "That module isn't ready right now."
            return
        }
        let body = (editedBody ?? proposal.body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard proposal.isValid(body: body) else {
            notice = "This draft is incomplete or has an invalid destination."
            return
        }
        proposal.body = body
        approving.insert(proposal.id)
        defer { approving.remove(proposal.id) }
        do {
            let resultText = try await bridge.execute(proposal, editedBody: body)
            proposal.status = .approved
            if let currentIndex = messages.firstIndex(where: { $0.id == messageID }) {
                messages[currentIndex].proposal = proposal
                await persistMessages()
            }
            updateActivity(id: proposal.id, result: resultText, outcome: .ok)
            try? await vault.saveActivity(activity)
        } catch {
            notice = error.localizedDescription
        }
    }

    public func decline(messageID: UUID) async {
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              var proposal = messages[index].proposal,
              proposal.status == .pending, !approving.contains(proposal.id) else { return }
        proposal.status = .declined
        messages[index].proposal = proposal
        await persistMessages()
        updateActivity(id: proposal.id, result: "Declined", outcome: .declined)
        try? await vault.saveActivity(activity)
    }

    public func clearActivityOlderThan30Days() async {
        let cutoff = clock().addingTimeInterval(-30 * 86_400)
        activity.removeAll { $0.date < cutoff }
        try? await vault.saveActivity(activity)
    }

    public func clearConversation() async {
        stopThinking()
        messages = []
        ephemeralMessageIDs = []
        await persistMessages()
    }

    public func discardEphemeralAnswers() {
        messages.removeAll { ephemeralMessageIDs.contains($0.id) }
        ephemeralMessageIDs = []
    }

    private func appendMessage(_ message: AIMessage, ephemeral: Bool) async {
        if ephemeral { ephemeralMessageIDs.insert(message.id) }
        messages.append(message)
        if !ephemeral { await persistMessages() }
    }

    private func persistMessages() async {
        try? await vault.saveMessages(messages.filter { !ephemeralMessageIDs.contains($0.id) })
    }

    private func recordRead(for module: ModuleID, items: [AIContextItem], at date: Date) async {
        grants[module]?.lastUsed = date
        let name = grants[module]?.name ?? module.rawValue.capitalized
        let previewTitles = items.prefix(2).map(\.title).joined(separator: ", ")
        await appendActivity(AIActivityEntry(
            date: date,
            moduleName: name,
            module: module,
            kind: .read,
            what: items.count == 1 ? previewTitles : "\(items.count) items (\(previewTitles))",
            outcome: .info
        ))
    }

    private func appendActivity(_ entry: AIActivityEntry) async {
        activity.insert(entry, at: 0)
        if activity.count > 500 { activity = Array(activity.prefix(500)) }
        try? await vault.saveActivity(activity)
    }

    private func updateActivity(id: UUID, result: String, outcome: AIActivityEntry.Outcome) {
        if let idx = activity.firstIndex(where: { $0.id == id }) {
            activity[idx].result = result
            activity[idx].outcome = outcome
        }
    }
}
