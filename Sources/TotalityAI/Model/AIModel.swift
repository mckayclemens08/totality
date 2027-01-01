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

    public private(set) var alertRevision = 0
    public private(set) var phase = Phase.idle {
        didSet { if (phase == .ready) != (oldValue == .ready) { alertRevision += 1 } }
    }
    public private(set) var grants: [ModuleID: AIAccessGrant] = AIAccessGrant.emptyGrants {
        didSet { if Self.reaches(oldValue, grants) { forgetReady() } }
    }
    private(set) var activityRevision = 0
    public internal(set) var messages: [AIMessage] = [] {
        didSet {
            // A check adds a card before it's saved and takes it back if saving fails, so it counts once, at its end.
            if !checkingSchedules, Self.pendingOccurrences(messages) != Self.pendingOccurrences(oldValue) { alertRevision += 1 }
        }
    }
    /// The answer being written, as far as it's safe to show. The finished one takes its place and its id.
    public private(set) var partial: AIMessage?
    @ObservationIgnored private var turnEphemeral = false
    static let stoppedNote = "Stopped here."
    @ObservationIgnored var draftTask: Task<Void, Never>?
    @ObservationIgnored var draftQuestion: String?
    /// Tests replace how the phone is doing.
    @ObservationIgnored var phone: @MainActor () -> AskPhone = { AskPhone.current() }
    func now() -> Date { clock() }
    public private(set) var localModelStatus: LocalModelStatus {
        didSet { reportDownload() }
    }
    /// Where the model's download shows once Ask is left.
    @ObservationIgnored var jobs = ProgressJobs.shared
    @ObservationIgnored var downloadPercent: Int?
    public var notice: String?
    #if DEBUG
    public var debugOpenModel = false
    #endif
    public private(set) var isSavingAccess = false
    public private(set) var accessSaveFailed = false
    private var pendingGrantChange: AIGrantChange?
    public var canRetryGrantChange: Bool { pendingGrantChange != nil }
    public var missingGrant: ModuleID? {
        guard let request = permissionRequest, grants[request.module]?.read == false else { return nil }
        return request.module
    }
    private var failedRead: PermissionRequest?
    /// The thread last deleted, while it can still be put back.
    var deletedThread: AskDeletedThread?
    /// The conversation being answered, so deleting it stops the answer.
    @ObservationIgnored var turnConversation: UUID?
    @ObservationIgnored private var turnSources: [AIContextItem] = []
    @ObservationIgnored private var searching: UUID?
    @ObservationIgnored var suggestedReads: Set<ModuleID> = []
    private var checkingSchedules = false
    private var permissionRequest: PermissionRequest?

    private struct PermissionRequest {
        let id = UUID()
        let module: ModuleID
        let question: String
        let about: AIAskContext?
        let summaryOnly: Bool
        let conversationID: UUID?
        /// A second try is about the same things, never about more.
        var attached: [AskAttachment] = []
    }

    @ObservationIgnored public var bridge: (any AISourceBridge)?
    @ObservationIgnored private let vault: AIVault
    @ObservationIgnored let engine: any AIInferenceEngine
    /// Tests replace the model's free-text reply for answers from sources.
    @ObservationIgnored var passageGenerator: (@Sendable (String, String) async throws -> String?)?

    func passageText(_ system: String, _ user: String) async throws -> String? {
        if let passageGenerator { return try await passageGenerator(system, user) }
        guard let local = engine as? LocalOpenModelEngine else { return nil }
        return try await local.generateText(system: system, user: user)
    }
    @ObservationIgnored private let modelStore: LocalOpenModelStore
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored private var currentTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var downloadID: UUID?
    @ObservationIgnored private var turnID: UUID?
    @ObservationIgnored private var ephemeralMessageIDs: Set<UUID> = []
    @ObservationIgnored private var approving: Set<UUID> = []
    @ObservationIgnored private let reminders: (any AIReminderScheduling)?
    /// Scheduled reviews and follow-up watches, sealed in the vault.
    public private(set) var schedules = AISchedules() {
        didSet { if schedules != oldValue { alertRevision += 1 } }
    }
    @ObservationIgnored private var undoTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private(set) var closed = false

    public init(
        vault: AIVault,
        engine: (any AIInferenceEngine)? = nil,
        modelStore: LocalOpenModelStore = LocalOpenModelStore(),
        bridge: (any AISourceBridge)? = nil,
        reminders: (any AIReminderScheduling)? = nil,
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        self.reminders = reminders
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

    public var outsideMailboxes: [AIOutsideMailbox] { bridge?.outsideMailboxes ?? [] }
    var scoringStore: LocalOpenModelStore { modelStore }
    public var preferredModel: LocalOpenModel { modelStore.preferredModel }
    public var installedModel: LocalOpenModel? {
        // Download status invalidates the view after an install, a pause or a removal.
        _ = localModelStatus
        return modelStore.installedModel
    }

    public var hasAnyGrant: Bool {
        grants.values.contains { $0.isAnyGranted }
    }

    /// Module grants or any group that gets free/busy without asking, for Turn everything off.
    public var hasAnyAccess: Bool {
        hasAnyGrant || !groupSharing.isEmpty || !schedules.reviews.isEmpty || !schedules.followUps.isEmpty
    }

    /// Groups that get free/busy from this phone without asking each time.
    public var groupSharing: [AIGroupSharing] { bridge?.groupSharing ?? [] }

    public func revokeGroupSharing(_ id: String) {
        forgetReady()
        bridge?.revokeGroupSharing(id)
    }

    public var grantedReadModules: Set<ModuleID> {
        guard !accessIsPending else { return [] }
        return Set(grants.values.filter(\.read).map(\.module))
    }

    public var grantedProposeModules: Set<ModuleID> {
        guard !accessIsPending else { return [] }
        return Set(grants.values.filter { $0.read && $0.supportsPropose && $0.propose }.map(\.module))
    }

    var accessIsPending: Bool {
        isSavingAccess || accessSaveFailed || pendingGrantChange != nil
    }

    public var glance: ModuleGlance? {
        guard phase == .ready || phase == .thinking else { return nil }
        if accessSaveFailed { return ModuleGlance(lines: ["Access settings need attention"], isQuiet: true) }
        if !hasAnyGrant {
            return ModuleGlance(lines: ["Choose what it can see"], isQuiet: true)
        }
        let grantedCount = grantedReadModules.count
        let label = grantedCount == 1 ? "1 module granted · On this iPhone" : "\(grantedCount) modules granted · On this iPhone"
        return ModuleGlance(lines: [label])
    }

    // MARK: Lifecycle

    public func load() async {
        guard !closed, phase == .idle else { return }
        phase = .loading
        let savedGrants = await vault.grants()
        do {
            if let change = try await vault.pendingGrantChange() {
                pendingGrantChange = change
                await retryGrantChange()
            } else {
                restoreGrants(savedGrants ?? [])
            }
        } catch {
            accessSaveFailed = true
        }
        let savedMessages = await vault.messages()
        guard !closed, phase == .loading else { return }
        var unanswered: [UUID] = []
        messages = (savedMessages ?? []).map { saved in
            var message = saved
            message = message.redactingSecrets()
            // The app closed before the answer came: it may have gone, so it is never offered again.
            if let proposal = message.proposal, proposal.isSending, let check = proposal.kind.checkAfterSending {
                message.proposal?.metadata["sending"] = nil
                message.proposal?.metadata["result"] = AskSendReport.maybeSent
                message.proposal?.metadata["note"] = check.words
                message.proposal?.metadata["opens"] = check.module.rawValue
                message.proposal?.status = .approved
                unanswered.append(proposal.id)
            }
            if let proposal = message.proposal, !proposal.isValid(body: proposal.body) { message.proposal = nil }
            message.choices = message.choices?.filter { $0.status == .pending && $0.isValid(body: $0.body) }
            if message.choices?.isEmpty == true { message.choices = nil }
            if let plan = message.plan, plan.status == .pending, !plan.isValid { message.plan = nil }
            // A plan whose Undo window ended while Ask was closed keeps its changes; held-back sends are dropped.
            if message.plan?.status == .applied, message.plan?.undoUntil != nil {
                message.plan?.undoUntil = nil
                message.plan?.followUps = []
            }
            return message
        }
        // History saved before secrets were hidden is rewritten without them.
        if messages != (savedMessages ?? []) { await persistMessages() }
        for id in unanswered { await updateActivity(id: id, result: AskSendReport.maybeSent, outcome: .info) }
        schedules = await vault.schedules() ?? AISchedules()
        localModelStatus = modelStore.status()
        phase = .ready
        await checkSchedules()
        _ = await modelStore.verifiedModel()
        await modelStore.tidyReplacedModel()
        if !closed, downloadTask == nil { localModelStatus = modelStore.status() }
        if await modelStore.hasActiveDownload(), !closed { startDownload() }
    }

    /// A change in what Ask may reach; when something was last read doesn't count.
    static func reaches(_ old: [ModuleID: AIAccessGrant], _ new: [ModuleID: AIAccessGrant]) -> Bool {
        func bare(_ grants: [ModuleID: AIAccessGrant]) -> [ModuleID: AIAccessGrant] {
            grants.mapValues { var grant = $0; grant.lastUsed = nil; return grant }
        }
        return bare(old) != bare(new)
    }

    private func forgetReady() {
        dropDraft()
        (engine as? LocalOpenModelEngine)?.forget()
    }

    private func restoreGrants(_ saved: [AIAccessGrant]) {
        var merged = AIAccessGrant.emptyGrants
        for item in saved {
            guard let supported = merged[item.module] else { continue }
            var restored = AIAccessGrant(
                module: item.module, name: supported.name, supportsPropose: supported.supportsPropose,
                read: item.read, propose: item.supportsPropose && item.propose, lastUsed: item.lastUsed
            )
            restored.restoreSensitiveSources(from: item)
            merged[item.module] = restored
        }
        grants = merged
    }

    /// Gets the model ready when Ask opens.
    public func prepare() async {
        guard !closed, let local = engine as? LocalOpenModelEngine else { return }
        await local.prepare()
    }

    public func close() async {
        closed = true
        dropDraft()
        stopThinking()
        discardEphemeralAnswers()
        cancelModelDownload()
        if let localEngine = engine as? LocalOpenModelEngine {
            await localEngine.unload()
        }
        await vault.close()
        // Only once nothing more can be saved: the next account on this phone finds none of it.
        undoTasks.values.forEach { $0.cancel() }
        undoTasks.removeAll()
        messages = []
        schedules = AISchedules()
        grants = AIAccessGrant.emptyGrants
        notice = nil
        requestedReminder = nil
        pendingGrantChange = nil
        failedRead = nil
        permissionRequest = nil
        bridge = nil
    }

    /// The Notifications page changed: reminders already planned follow the switch and quiet hours.
    public func alertSwitchesChanged() async {
        guard !closed, phase == .ready || phase == .thinking else { return }
        await reminders?.replace(with: AIReminderPlanner.plan(schedules, now: clock()))
    }

    // MARK: Grants

    public func setGrant(_ module: ModuleID, scope: AIScope, to enabled: Bool) async {
        guard let grant = grants[module] else { return }
        switch scope {
        case .read:
            await setAccessMode(module, to: enabled ? (grant.mode == .act ? .act : .read) : .off)
        case .propose:
            guard grant.supportsPropose else { return }
            await setAccessMode(module, to: enabled ? .act : (grant.read ? .read : .off))
        }
    }

    public func setAccessMode(_ module: ModuleID, to mode: AIAccessMode) async {
        guard !closed, phase == .ready || phase == .thinking,
              !accessIsPending, var grant = grants[module], grant.mode != mode,
              mode != .act || grant.supportsPropose else { return }
        let oldMode = grant.mode
        grant.setMode(mode)
        let revokesAccess = mode == .off || (oldMode == .act && mode == .read)
        if revokesAccess { grants[module] = grant }
        await saveGrantChange(module, what: "\(grant.name) access set to \(mode.rawValue)",
                              replacing: grant, revokesAccess: revokesAccess)
    }

    public func setSensitiveSource(_ source: AISensitiveSource, enabled: Bool) async {
        guard !closed, phase == .ready || phase == .thinking,
              !accessIsPending, var grant = grants[source.module], grant.read,
              grant.allows(source) != enabled else { return }
        let label: String
        switch source {
        case .journal: label = "Journal Read"
        case .appleHealth: label = "Apple Health Read"
        case .outsideMailbox(let id):
            guard let mailbox = outsideMailboxes.first(where: { $0.id == id }) else { return }
            label = mailbox.label
        }
        grant.setSensitiveSource(source, enabled: enabled)
        if !enabled { grants[source.module] = grant }
        await saveGrantChange(source.module, what: "\(label) \(enabled ? "turned on" : "turned off")",
                              replacing: grant, revokesAccess: !enabled)
    }

    private func saveGrantChange(_ module: ModuleID?, what: String,
                                 replacing grant: AIAccessGrant? = nil, revokesAccess: Bool) async {
        // A turn can carry a Mail grant into its Tasks read. Cancel it on any grant change.
        finishThinking()
        let entry = AIActivityEntry(date: clock(), moduleName: "Settings", module: module,
                                    kind: .grant, what: what, result: "By you")
        let updated = orderedGrants.map { $0.module == grant?.module ? (grant ?? $0) : $0 }
        pendingGrantChange = AIGrantChange(grants: updated, entry: entry, revokesAccess: revokesAccess)
        await retryGrantChange()
    }

    public func retryGrantChange() async {
        guard !closed, !isSavingAccess, let change = pendingGrantChange else { return }
        isSavingAccess = true
        defer { isSavingAccess = false }
        do {
            try await vault.commitGrantChange(change)
            guard !closed else { return }
            if change.revokesAccess, change.entry.module == nil {
                for sharing in groupSharing { bridge?.revokeGroupSharing(sharing.id) }
            }
            restoreGrants(change.grants)
            pendingGrantChange = nil
            accessSaveFailed = false
            await appendActivity(change.entry)
        } catch {
            accessSaveFailed = true
        }
    }

    /// What happened with a group's free/busy or updates, kept in the same sealed log.
    public func noteGroupActivity(_ what: String, sent: Bool, at date: Date = Date()) async {
        await appendActivity(AIActivityEntry(date: date, moduleName: "Groups", kind: .grant, what: what,
                                             outcome: .ok, sent: sent))
    }

    public func turnEverythingOff() async {
        guard !closed, phase == .ready || phase == .thinking, !isSavingAccess, pendingGrantChange == nil else { return }
        stopThinking()
        for sharing in groupSharing { bridge?.revokeGroupSharing(sharing.id) }
        for key in grants.keys { grants[key]?.setMode(.off) }
        await endEverythingWaiting()
        await saveGrantChange(nil, what: "Turned everything off", revokesAccess: true)
    }

    /// Scheduled reviews, watches, their reminders and every card still waiting for a yes end with access, so
    /// nothing comes back when a part of the app is allowed again.
    private func endEverythingWaiting() async {
        requestedReminder = nil
        var ended: [UUID] = []
        var next = messages
        for index in next.indices {
            if let proposal = next[index].proposal, proposal.status == .pending, !proposal.isSending {
                next[index].proposal?.status = .declined
                ended.append(proposal.id)
            }
            if let plan = next[index].plan, plan.status == .pending {
                next[index].plan?.status = .declined
                ended += plan.steps.map(\.id)
            }
            next[index].plan?.followUps = []
            next[index].choices = nil
            next[index].choicePrompt = nil
            next[index].pendingSteps = nil
            if next[index].webSearch?.status == .pending { next[index].webSearch?.status = .cancelled }
        }
        messages = next
        await persistMessages()
        schedules = AISchedules()
        do {
            try await saveSchedules()
        } catch {
            await reminders?.replace(with: [])
            notice = "Couldn’t save that everything scheduled is off."
        }
        for id in ended { await updateActivity(id: id, result: "Turned off", outcome: .declined) }
    }

    // MARK: Local model setup

    public func downloadLocalModel() async {
        startDownload()
        await downloadTask?.value
    }

    private func startDownload() {
        guard downloadTask == nil, modelStore.needsPreferredDownload else { return }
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
        endDownloadReport()
        if let localEngine = engine as? LocalOpenModelEngine {
            await localEngine.unload()
        }
        do {
            _ = try modelStore.removeDownloadedModel()
            _ = await modelStore.verifiedModel()
            if !closed, downloadTask == nil { localModelStatus = modelStore.status() }
        } catch {
            localModelStatus = .failed(error.localizedDescription)
        }
    }

    // MARK: Asking and approving

    public func ask(_ question: String, about: AIAskContext? = nil, conversationID: UUID? = nil) async {
        await ask(question, about: about, summaryOnly: false, conversationID: conversationID)
    }

    /// A question about what the person attached. Nothing else is read for it, and nothing can be done from it.
    func ask(_ question: String, attached: [AskAttachment], about: AIAskContext? = nil,
             conversationID: UUID? = nil) async {
        await ask(question, about: about, summaryOnly: false, conversationID: conversationID,
                  attached: attached.filter { $0.problem == nil })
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
        guard !accessIsPending, missingGrant(in: conversationID) == module,
              let about = permissionRequest?.about else { return false }
        return about.module == module && about.isItem && about.allowsOneTimeRead
    }

    public func retryWithAccess(to module: ModuleID, once: Bool, conversationID: UUID?,
                                canUse: @MainActor () -> Bool = { true }) async {
        guard !closed, !accessIsPending, canUse(), phase == .ready, missingGrant(in: conversationID) == module,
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

    func canRetryRead(in conversation: UUID?) -> Bool {
        guard let failedRead else { return false }
        return failedRead.conversationID == conversation
    }

    func retryRead(in conversation: UUID?) async {
        guard let request = failedRead, request.conversationID == conversation else { return }
        await ask(request.question, about: request.about, summaryOnly: request.summaryOnly,
                  conversationID: conversation, retrying: true, attached: request.attached)
    }

    private func ask(_ rawQuestion: String, about: AIAskContext?, summaryOnly: Bool,
                     conversationID: UUID?, readOnce: Bool = false, retrying: Bool = false,
                     attached: [AskAttachment] = []) async {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !closed, !Task.isCancelled, !question.isEmpty,
              about?.isEphemeral != true || conversationID != nil else { return }
        if phase == .idle || phase == .loading { await load() }
        guard !closed, !Task.isCancelled, phase == .ready || phase == .thinking else { return }
        guard !accessIsPending else {
            notice = "Ask access is paused while your settings are pending. Try again in Access."
            return
        }
        stopThinking()
        // A head start on other words would only be in the way.
        if draftQuestion != question { dropDraft() }
        draftTask?.cancel()
        failedRead = nil
        let id = UUID()
        turnID = id
        turnConversation = conversationID
        turnSources = []
        let now = clock()
        let selected = about.flatMap { $0.isItem ? $0 : nil }
        var granted = grantedReadModules
        if readOnce, let selected, selected.allowsOneTimeRead { granted.insert(selected.module) }
        let scope = AIReadScope(question: question, focusedModule: about?.module, granted: granted)
        // A one-time read never leads to an action. With an item selected, Ask can act on it.
        let proposeSet = summaryOnly || (readOnce && selected != nil) ? [] : grantedProposeModules
        phase = .thinking
        let privateTurn = about?.isEphemeral == true || attached.contains(where: \.isEphemeral)
        turnEphemeral = privateTurn
        let answerID = UUID()
        let listener: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in
                self?.show(AIMessage(id: answerID, role: .assistant, text: text, date: now,
                                     conversationID: conversationID), turn: id)
            }
        }
        if !retrying {
            let label = attached.isEmpty ? nil : attached.map(\.title).joined(separator: ", ")
            await appendMessage(AIMessage(role: .user, text: question, date: now, aboutLabel: label,
                                          conversationID: conversationID), ephemeral: privateTurn)
        }
        guard turnID == id else { return }
        guard !Task.isCancelled else { finishThinking(); return }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.turnID == id { self.finishThinking() } }
            await AskStream.$listener.withValue(listener) {
                guard attached.isEmpty else {
                    await self.answerAttached(attached, question: question, about: about, id: id, now: now,
                                              conversationID: conversationID)
                    return
                }
                await self.runTurn(question: question, about: about, selected: selected, summaryOnly: summaryOnly,
                                   scope: scope, proposeSet: proposeSet, readOnce: readOnce, id: id,
                                   now: now, conversationID: conversationID)
            }
        }
        currentTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Only ever more of the same answer, so nothing shown is taken away.
    private func show(_ message: AIMessage, turn: UUID) {
        guard turnID == turn, !message.text.isEmpty, message.text.count > (partial?.text.count ?? 0),
              message.text.hasPrefix(partial?.text ?? "") else { return }
        partial = message
    }

    /// An answer cut short stays as it was shown, and says it was.
    private func keepPartial() {
        guard !closed, var message = partial else { return }
        partial = nil
        message.claims = AskClaims.match(message.text, items: turnSources)
        message.text += "\n\n" + Self.stoppedNote
        if turnEphemeral { ephemeralMessageIDs.insert(message.id) }
        messages.append(message)
        if !turnEphemeral {
            Task { [weak self] in
                guard let self, !self.closed else { return }
                await self.persistMessages()
            }
        }
    }

    public func stopThinking() {
        keepPartial()
        finishThinking()
        permissionRequest = nil
    }

    private func finishThinking() {
        partial = nil
        turnID = nil
        // A search cut short is offered again.
        if let searching {
            self.searching = nil
            if let index = messages.firstIndex(where: { $0.id == searching }) {
                messages[index].webSearch?.status = .pending
                Task { [weak self] in
                    guard let self, !self.closed else { return }
                    await self.persistMessages()
                }
            }
        }
        currentTask?.cancel()
        currentTask = nil
        if phase == .thinking { phase = .ready }
    }

    /// The module that one asked-for action changes, when Ask may read it but not suggest changes there.
    private func readOnlyModule(for question: String) -> String? {
        let instructions = AIIntentGuard.instructions(question)
        guard instructions.count == 1, let module = AIStepResolver.changedModule(by: instructions[0].tool),
              let grant = grants[module], grant.mode == .read, grant.supportsPropose else { return nil }
        return grant.name
    }

    private func runTurn(question: String, about: AIAskContext?, selected: AIAskContext?, summaryOnly: Bool,
                         scope: AIReadScope, proposeSet: Set<ModuleID>, readOnce: Bool, id: UUID,
                         now: Date, conversationID: UUID?) async {
        do {
            let reply: AIEngineReply
            var sources: [AIContextItem] = []
            var ephemeral = about?.isEphemeral == true
            if scope.denial == nil, selected == nil, scope.modules.contains(.web), grants[.web]?.read == true,
               let search = AIWebSearch.request(in: question) {
                // Nothing leaves the iPhone until the person approves the exact query.
                await appendMessage(AIMessage(role: .assistant, text: "Review the query before it goes to web search.",
                                              date: now, conversationID: conversationID, webSearch: search),
                                    ephemeral: about?.isEphemeral == true)
                return
            }
            if let denied = scope.denial {
                reply = denied
            } else if let selected {
                (reply, ephemeral, sources) = try await Self.withinTimeLimit {
                    try await self.answerAboutItem(selected, question: question, readOnce: readOnce,
                                                   propose: proposeSet, id: id, now: now)
                } ?? (AIEngineReply(answer: Self.tooSlow), selected.isEphemeral, [])
            } else if bridge == nil, scope.modules.contains(.calendar),
                      AIFindTime.request(in: question, now: now, calendar: .current) != nil {
                failedRead = PermissionRequest(module: .calendar, question: question, about: about,
                                               summaryOnly: summaryOnly, conversationID: conversationID)
                reply = AIEngineReply(answer: "I couldn’t read Calendar.")
            } else if about == nil, scope.modules.isEmpty, AIReadScope.pointsAtSomething(question) {
                // "What is this?" from Home: nothing is selected, so nothing is read.
                reply = AIEngineReply(answer: "Open the thing you mean, then tap Ask there, and I’ll look at just that.")
            } else if about == nil, let name = readOnlyModule(for: question) {
                // Reading alone can't do what was asked, and answering with what's there would look like a mistake.
                reply = AIEngineReply(answer: AIStepResolver.needsAct(name))
            } else if about == nil, let place = AIIntentGuard.placeToDelete(question) {
                reply = AIEngineReply(answer: "I can only delete events. Open \(place) to delete that.")
            } else {
                var context: [ModuleID: [AIContextItem]] = [:]
                if let bridge {
                    for (module, _, _) in AIAccessGrant.defaultOrder where scope.modules.contains(module) {
                        guard turnID == id, !Task.isCancelled, let grant = grants[module], grant.read else { return }
                        let access = AIReadAccess(grant: grant, mailGrant: grants[.mail], question: question)
                        let items: [AIContextItem]
                        do {
                            if module == .calendar, let request = AIFindTime.request(in: question, now: now, calendar: .current),
                               let day = Calendar.current.dateInterval(of: .day, for: request.day) {
                                items = try await bridge.calendarEvents(in: day, access: access)
                                guard items.allSatisfy({ item in
                                    guard item.module == .calendar, let start = item.date,
                                          let end = item.metadata["end"].flatMap(TimeInterval.init) else { return false }
                                    return end.isFinite && end > start.timeIntervalSince1970
                                }) else { throw AISourceBridgeError.notSupported }
                            } else {
                                items = try await bridge.fetchItems(for: module, limit: 25, access: access)
                                    .filter { $0.module == module }
                            }
                        } catch {
                            guard turnID == id, !Task.isCancelled else { return }
                            failedRead = PermissionRequest(module: module, question: question, about: about,
                                                           summaryOnly: summaryOnly, conversationID: conversationID)
                            await appendMessage(AIMessage(role: .assistant, text: "I couldn’t read \(grant.name).",
                                                          date: now, conversationID: conversationID), ephemeral: ephemeral)
                            return
                        }
                        guard turnID == id, !Task.isCancelled, grants[module]?.read == true else { return }
                        if !items.isEmpty {
                            sources += items
                            context[module] = items
                            ephemeral = ephemeral || items.contains { $0.isEphemeral == true }
                            turnEphemeral = ephemeral
                            turnSources = sources
                            await recordRead(for: module, items: items, at: now)
                        }
                    }
                }
                guard turnID == id, !Task.isCancelled else { return }
                if (summaryOnly || about != nil), context.isEmpty {
                    reply = AIEngineReply(answer: Self.nothingToRead(in: about?.module, names: grants))
                } else {
                    let proposals = ephemeral ? [] : proposeSet.intersection(scope.modules)
                    let engine = self.engine
                    let modules = scope.modules
                    let context = context
                    reply = try await Self.withinTimeLimit {
                        if let local = engine as? LocalOpenModelEngine {
                            return try await local.answerInScope(question: question, about: nil, grantedRead: modules,
                                                                 grantedPropose: proposals, context: context, now: now)
                        }
                        return try await engine.answer(question: question, about: nil, grantedRead: modules,
                                                       grantedPropose: proposals, context: context, now: now)
                    } ?? AIEngineReply(answer: Self.tooSlow)
                }
            }
            guard turnID == id, !Task.isCancelled else { return }
            turnEphemeral = ephemeral
            if reply.answer == Self.tooSlow {
                // Offers the same question again.
                failedRead = PermissionRequest(module: about?.module ?? .tasks, question: question, about: about,
                                               summaryOnly: summaryOnly, conversationID: conversationID)
            }
            // Out of time with words already shown: they stay.
            if reply.answer == Self.tooSlow, partial != nil {
                keepPartial()
                return
            }
            func allowed(_ proposal: AIProposedAction) -> Bool {
                let reachable = scope.modules.contains(proposal.module)
                    || (selected != nil && !readOnce && AIProposedActionKind.creating.contains(proposal.kind))
                return !ephemeral && proposal.status == .pending && proposal.isValid(body: proposal.body)
                    && proposeSet.contains(proposal.module) && reachable
                    && grantedProposeModules.contains(proposal.module)
            }
            func reviewed(_ action: AIProposedAction) -> AIProposedAction {
                var copy = action
                let accounts = Set(sources.flatMap { item in
                    (item.metadata["sourceAccounts"] ?? item.metadata["accountID"] ?? "").split(separator: ",").map(String.init)
                })
                if !accounts.isEmpty { copy.metadata["sourceAccounts"] = accounts.sorted().joined(separator: ",") }
                if sources.contains(where: { $0.metadata["journal"] == "1" }) { copy.metadata["journal"] = "1" }
                // Turning Read off for anything it came from stops it too.
                let modules = Set(sources.map(\.module)).filter { grants[$0]?.read == true }.map(\.rawValue)
                if !modules.isEmpty { copy.metadata["sourceModules"] = modules.sorted().joined(separator: ",") }
                if copy.kind == .newEmail { copy.metadata["mailbox"] = bridge?.defaultMailbox }
                return copy
            }
            let allowedChoices = reply.choices.filter(allowed).map(reviewed)
            let pending = reply.pendingSteps.isEmpty
                ? reply.proposals.map { [$0] } + [reply.choices]
                : reply.pendingSteps
            let steps = reply.choices.isEmpty ? reply.proposals.filter(allowed).map(reviewed) : []
            let reversible = steps.filter(\.kind.isReversible)
            let outward = steps.filter { !$0.kind.isReversible }
            // Two or more steps with something reversible become a plan; sends wait until it's approved.
            let plan = steps.count > 1 && !reversible.isEmpty ? AIPlan(steps: reversible, followUps: outward) : nil
            let allowedProposal = plan == nil ? steps.first : nil
            let separate = plan == nil ? Array(steps.dropFirst()) : []

            for proposal in plan?.steps ?? (allowedProposal.map { [$0] } ?? []) + separate {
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
            var message = AIMessage(
                id: partial?.id ?? UUID(), role: .assistant, text: reply.answer, date: now, conversationID: conversationID,
                sourcesRead: reply.readSummary, proposal: allowedProposal,
                choices: allowedChoices.isEmpty ? nil : allowedChoices,
                choicePrompt: allowedChoices.isEmpty ? nil : reply.choicePrompt,
                plan: plan, brief: reply.brief
            )
            let plain = allowedProposal == nil && plan == nil && allowedChoices.isEmpty && reply.brief == nil
            // A claim names the thing it came from; with none, the words are Ask's own.
            if plain, reply.answer != Self.tooSlow, !sources.isEmpty || (scope.modules.isEmpty && scope.denial == nil
                && selected == nil && reply.missingPermission == nil) {
                message.claims = AskClaims.match(AIAnswerCleaner.clean(reply.answer), items: sources)
            }
            if !allowedChoices.isEmpty {
                let safe = pending.map { $0.filter(allowed).map(reviewed) }
                guard !safe.contains(where: \.isEmpty) else {
                    notice = "A step is no longer available. Ask again after checking access."
                    return
                }
                message.pendingSteps = safe
            }
            await appendMessage(message, ephemeral: ephemeral)
            // Each further send gets its own card.
            for proposal in separate {
                await appendMessage(AIMessage(role: .assistant, text: "Also for your review:", date: now,
                                              conversationID: conversationID, proposal: proposal), ephemeral: ephemeral)
            }
        } catch {
            guard turnID == id, !Task.isCancelled else { return }
            keepPartial()
            notice = "Ask Totality couldn't finish answering on this iPhone. Nothing was sent or changed."
        }
    }

    /// The attached words are material and no more: no module is read for them, no search is offered, and
    /// whatever the model says back is only words, never a card that does something.
    private func answerAttached(_ attached: [AskAttachment], question: String, about: AIAskContext?, id: UUID,
                                now: Date, conversationID: UUID?) async {
        var material = attached
        // What the sheet was opened about, only if Ask may already read that part of the app.
        if let about, about.isItem, let grant = grants[about.module], grant.read, let bridge {
            let access = AIReadAccess(grant: grant, mailGrant: grants[.mail], question: question)
            if let item = try? await bridge.fetchItem(about, access: access), item.id == about.id {
                material.append(.make(module: about.module, title: item.title, text: item.body,
                                      isEphemeral: item.isEphemeral == true || about.isEphemeral))
            }
        }
        guard turnID == id, !Task.isCancelled else { return }
        let (item, cut) = AskAttachment.material(material.filter { $0.problem == nil })
        let ephemeral = about?.isEphemeral == true || item.isEphemeral == true
        turnEphemeral = ephemeral
        await appendActivity(AIActivityEntry(
            date: now, moduleName: grants[item.module]?.name ?? item.module.rawValue.capitalized, module: item.module,
            kind: .read, what: "Read what you attached", result: "This question only"
        ))
        guard turnID == id, !Task.isCancelled else { return }
        do {
            let engine = self.engine
            let reply = try await Self.withinTimeLimit {
                if let local = engine as? LocalOpenModelEngine {
                    return try await local.answerInScope(question: question, about: item, grantedRead: [item.module],
                                                         grantedPropose: [], context: [:], now: now)
                }
                return try await engine.answer(question: question, about: item, grantedRead: [item.module],
                                               grantedPropose: [], context: [:], now: now)
            }
            guard turnID == id, !Task.isCancelled else { return }
            var answer = reply?.answer ?? Self.tooSlow
            if reply == nil {
                failedRead = PermissionRequest(module: item.module, question: question, about: about,
                                               summaryOnly: false, conversationID: conversationID, attached: attached)
                if partial != nil {
                    keepPartial()
                    return
                }
            } else if cut, !answer.contains("only use part") {
                answer += "\n\nI could only use part of the available material."
            }
            await appendMessage(AIMessage(id: partial?.id ?? UUID(), role: .assistant, text: answer, date: now,
                                          conversationID: conversationID), ephemeral: ephemeral)
        } catch {
            guard turnID == id, !Task.isCancelled else { return }
            keepPartial()
            notice = "Ask Totality couldn't finish answering on this iPhone. Nothing was sent or changed."
        }
    }

    private func answerAboutItem(_ selection: AIAskContext, question: String, readOnce: Bool, propose: Set<ModuleID>,
                                 id: UUID, now: Date) async throws -> (AIEngineReply, Bool, [AIContextItem]) {
        let module = selection.module
        guard turnID == id, !Task.isCancelled, let grant = grants[module], readOnce || grant.read else {
            throw CancellationError()
        }
        let access = AIReadAccess(grant: grant, oneTimeSelection: readOnce ? selection : nil, mailGrant: grants[.mail], question: question)
        let unavailable = "This item is no longer available to Ask Totality."
        let item: AIContextItem
        do {
            guard let fetched = try await bridge?.fetchItem(selection, access: access),
                  fetched.id == selection.id, fetched.module == module else {
                return (AIEngineReply(answer: unavailable), selection.isEphemeral, [])
            }
            guard !fetched.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AISourceBridgeError.unreadable
            }
            item = fetched
        } catch let error as AISourceBridgeError {
            return (AIEngineReply(answer: error.localizedDescription), selection.isEphemeral, [])
        } catch {
            return (AIEngineReply(answer: unavailable), selection.isEphemeral, [])
        }
        guard turnID == id, !Task.isCancelled, readOnce || grants[module]?.read == true else {
            throw CancellationError()
        }
        if readOnce {
            await appendActivity(AIActivityEntry(
                date: now, moduleName: grants[module]?.name ?? module.rawValue, module: module,
                kind: .read, what: "Read one item", result: "One-time access ended",
                source: item.isEphemeral == true ? nil : item.reference
            ))
        } else if !selection.isEphemeral {
            await recordRead(for: module, items: [item], at: now)
        }
        guard turnID == id, !Task.isCancelled else { throw CancellationError() }
        let reply = try await engine.answer(question: question, about: item, grantedRead: [module],
                                            grantedPropose: readOnce ? [] : propose, context: [:], now: now)
        return (reply, selection.isEphemeral || item.isEphemeral == true, [item])
    }

    public func approve(messageID: UUID, editedBody: String? = nil) async {
        guard !closed, let index = messages.firstIndex(where: { $0.id == messageID }),
              var proposal = messages[index].proposal,
              proposal.status == .pending, !approving.contains(proposal.id) else { return }
        guard mayApprove(proposal) else {
            notice = grantedProposeModules.contains(proposal.module)
                ? "Ask can’t read something this came from anymore. Turn it back on in Access, or ask again."
                : "Allow proposals for this module before approving this action."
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
        proposal.metadata["failed"] = nil
        approving.insert(proposal.id)
        defer { approving.remove(proposal.id) }
        // Saved before it starts, so that closing the app part way never offers to send it again.
        if proposal.kind.checkAfterSending != nil {
            proposal.metadata["sending"] = "1"
            messages[index].proposal = proposal
            do { try await vault.saveMessages(messages.filter { !ephemeralMessageIDs.contains($0.id) }) }
            catch {
                proposal.metadata["sending"] = nil
                proposal.metadata["failed"] = "Couldn’t save, so nothing was sent."
                notice = proposal.metadata["failed"]
                if let current = messages.firstIndex(where: { $0.id == messageID }) { messages[current].proposal = proposal }
                return
            }
        }
        do {
            let execution = try await perform(proposal, editedBody: body, bridge: bridge)
            proposal.metadata["sending"] = nil
            if proposal.kind.isReversible {
                let applied = AIPlan.Applied(stepID: proposal.id, result: execution.result, undo: execution.undo)
                var plan = AIPlan(steps: [proposal], followUps: [])
                plan.applied = [applied]
                await complete(plan, messageID: messageID)
                return
            }
            let resultText = execution.result
            proposal.status = .approved
            proposal.metadata["result"] = resultText
            proposal.metadata["note"] = execution.note
            proposal.metadata["opens"] = execution.opens?.rawValue
            if let currentIndex = messages.firstIndex(where: { $0.id == messageID }) {
                messages[currentIndex].proposal = proposal
                await persistMessages()
            }
            await updateActivity(id: proposal.id, result: [resultText, execution.note].compactMap { $0 }.joined(separator: ". "), outcome: .ok)
        } catch {
            notice = error.localizedDescription
            proposal.metadata["sending"] = nil
            proposal.metadata["failed"] = error.localizedDescription
            if let currentIndex = messages.firstIndex(where: { $0.id == messageID }), messages[currentIndex].proposal != nil {
                messages[currentIndex].proposal = proposal
                await persistMessages()
            }
        }
    }

    // MARK: Schedules

    /// Scheduling stays inside Ask: it records what to review and when, and sends nothing.
    private func perform(_ action: AIProposedAction, editedBody: String?, bridge: any AISourceBridge) async throws -> AIExecution {
        let body = (editedBody ?? action.body).trimmingCharacters(in: .whitespacesAndNewlines)
        switch action.kind {
        case .findGroupTime, .requestGroupUpdate, .askGroupSources, .saveBookmark:
            var reviewed = action
            reviewed.body = body
            let field: String
            switch action.kind {
            case .findGroupTime: field = "when"
            case .requestGroupUpdate: field = "text"
            case .askGroupSources: field = "question"
            default: field = "title"
            }
            reviewed.metadata[field] = body
            return try await bridge.performGroupOrBookmark(reviewed, editedBody: body)
        case .scheduleReview:
            guard action.isValid(body: body), let when = action.metadata["when"].flatMap(TimeInterval.init) else {
                throw AISourceBridgeError.failed("This schedule is incomplete.")
            }
            var template = AIProposedAction(
                kind: .sendMessage, module: .messages, title: "Send this message?", recipientOrTarget: action.recipientOrTarget,
                subtitle: "Messages", body: body, metadata: action.metadata.filter { ["chat", "sourceAccounts", "sourceModules", "journal"].contains($0.key) })
            if action.module == .mail {
                template = AIProposedAction(kind: .replyEmail, module: .mail, title: "Send this reply?",
                    recipientOrTarget: action.recipientEmail, subtitle: action.metadata["subject"],
                    body: body, metadata: action.metadata)
            }
            template.metadata["reason"] = "You scheduled a review of this message. This occurrence is waiting for your decision."
            let review = AIScheduledReview(id: UUID(), template: template, firstDue: Date(timeIntervalSince1970: when),
                                           repeatsWeekly: action.metadata["repeats"] == "weekly", handledThrough: nil)
            schedules.reviews.append(review)
            do { try await saveSchedules() }
            catch { schedules.reviews.removeAll { $0.id == review.id }; throw error }
            return AIExecution(result: "Approved · scheduled", undo: ["schedule": review.id.uuidString])
        case .watchReply:
            guard action.isValid(body: body), let when = action.metadata["when"].flatMap(TimeInterval.init) else {
                throw AISourceBridgeError.failed("This follow-up is incomplete.")
            }
            let followUp = AIFollowUp(
                id: UUID(), threadID: action.metadata["itemID"] ?? "", subject: action.metadata["subject"] ?? action.subtitle ?? "Email",
                senderName: action.metadata["sender"] ?? "They", senderEmail: action.metadata["email"] ?? "",
                since: action.metadata["since"].flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:)) ?? clock(),
                deadline: Date(timeIntervalSince1970: when), status: .watching)
            schedules.followUps.append(followUp)
            do { try await saveSchedules() }
            catch { schedules.followUps.removeAll { $0.id == followUp.id }; throw error }
            return AIExecution(result: "Approved · watching", undo: ["schedule": followUp.id.uuidString])
        default:
            return try await bridge.perform(action, editedBody: editedBody)
        }
    }

    /// Removes a scheduled review or follow-up, from Undo or from the Upcoming list.
    public func cancelSchedule(_ id: UUID?) async throws {
        guard let id else { throw AISourceBridgeError.notSupported }
        let before = schedules
        schedules.reviews.removeAll { $0.id == id }
        schedules.followUps.removeAll { $0.id == id }
        // One that couldn't be saved as cancelled stays listed, rather than coming back at the next start.
        do { try await saveSchedules() } catch {
            schedules = before
            throw error
        }
    }

    private func saveSchedules() async throws {
        try await vault.saveSchedules(schedules)
        await reminders?.replace(with: AIReminderPlanner.plan(schedules, now: clock()))
    }

    public var requestedReminder: String?
    /// The reply watch a tapped alert was about, marked in Upcoming.
    public var highlightedFollowUp: UUID?
    /// Opens Tasks' Upcoming, the one list of what's planned. Set by the app.
    @ObservationIgnored public var onShowUpcoming: (@MainActor () -> Void)?

    private static func pendingOccurrences(_ messages: [AIMessage]) -> Set<String> {
        Set(messages.compactMap { message in
            guard message.proposal?.status == .pending else { return nil }
            return message.proposal?.metadata["occurrence"]
        })
    }

    var needsReview: [AIMessage] {
        messages.filter { $0.proposal?.status == .pending && $0.proposal?.isSending == false && $0.proposal?.metadata["occurrence"] != nil }
    }

    public var requestedFollowUp: UUID? {
        let prefix = AIReminderPlanner.prefix + "followup."
        guard let requestedReminder, requestedReminder.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(requestedReminder.dropFirst(prefix.count)))
    }

    var requestedReview: UUID? {
        guard let requestedReminder else { return nil }
        return messages.first { $0.proposal?.metadata["occurrence"] == requestedReminder }?.id
    }

    public func openReminder(_ item: String) {
        guard !closed, item.hasPrefix(AIReminderPlanner.prefix) else { return }
        requestedReminder = item
        Task { await checkSchedules() }
    }

    private func mayApprove(_ action: AIProposedAction) -> Bool {
        guard grantedProposeModules.contains(action.module) else { return false }
        if action.metadata["journal"] == "1", grants[.reader]?.allows(.journal) != true { return false }
        for name in (action.metadata["sourceModules"] ?? "").split(separator: ",") {
            guard let module = ModuleID(rawValue: String(name)), grants[module]?.read == true else { return false }
        }
        var accounts = (action.metadata["sourceAccounts"] ?? "").split(separator: ",").map(String.init)
        if action.module == .mail, let account = action.metadata["accountID"] { accounts.append(account) }
        for account in accounts {
            guard grants[.mail]?.read == true else { return false }
            if account == "totality" { continue }
            guard let id = UUID(uuidString: account), grants[.mail]?.allows(.outsideMailbox(id)) == true,
                  outsideMailboxes.contains(where: { $0.id == id }) else { return false }
        }
        return true
    }

    /// Turns due reviews into separate approval cards without sending on a timer.
    public func checkSchedules() async {
        guard !closed, phase == .ready || phase == .thinking else { return }
        let now = clock()
        var changed = false
        guard !checkingSchedules else { return }
        checkingSchedules = true
        let waiting = Self.pendingOccurrences(messages)
        defer {
            checkingSchedules = false
            if Self.pendingOccurrences(messages) != waiting { alertRevision += 1 }
        }
        for id in schedules.reviews.map(\.id) {
            while !closed, let index = schedules.reviews.firstIndex(where: { $0.id == id }),
                  let due = schedules.reviews[index].dueOccurrence(at: now) {
                let template = schedules.reviews[index].template
                guard [.replyEmail, .sendMessage].contains(template.kind),
                      mayApprove(template), template.isValid(body: template.body) else { break }
                let occurrence = AIReminderPlanner.occurrence(id, at: due)
                if messages.contains(where: { $0.proposal?.metadata["occurrence"] == occurrence }) {
                    schedules.reviews[index].handledThrough = due
                    changed = true
                    continue
                }
                let original = "Originally due \(due.formatted(date: .abbreviated, time: .shortened))"
                var metadata = template.metadata
                metadata["occurrence"] = occurrence
                let proposal = AIProposedAction(kind: template.kind, module: template.module, title: template.title,
                    recipientOrTarget: template.recipientOrTarget, subtitle: template.subtitle,
                    body: template.body, metadata: metadata)
                let card = AIMessage(role: .assistant, text: original, date: now, proposal: proposal).redactingSecrets()
                messages.append(card)
                do {
                    try await vault.saveMessages(messages.filter { !ephemeralMessageIDs.contains($0.id) })
                } catch {
                    messages.removeAll { $0.id == card.id }
                    notice = "I couldn’t save the review. I’ll try again."
                    break
                }
                guard !closed, let current = schedules.reviews.firstIndex(where: { $0.id == id }),
                      messages.contains(where: { $0.id == card.id }) else { break }
                schedules.reviews[current].handledThrough = due
                changed = true
                await appendActivity(AIActivityEntry(
                    id: proposal.id, date: now, moduleName: grants[proposal.module]?.name ?? proposal.module.rawValue,
                    module: proposal.module, kind: .proposed, what: "Scheduled review \(proposal.body.prefix(80))",
                    result: "Waiting for you", outcome: .info))
            }
        }
        for followUp in schedules.followUps where followUp.status == .watching {
            let mailGrant = grants[.mail]
            var replied: Bool?
            if let mailGrant, grantedReadModules.contains(.mail) {
                replied = await bridge?.replied(inThread: followUp.threadID, from: followUp.senderEmail, since: followUp.since,
                                                access: AIReadAccess(grant: mailGrant, mailGrant: mailGrant))
            }
            guard !closed, grants[.mail] == mailGrant,
                  let index = schedules.followUps.firstIndex(of: followUp) else { continue }
            if replied == true || followUp.deadline <= now {
                schedules.followUps[index].status = replied == true ? .replied : replied == false ? .noReply : .unknown
                changed = true
            }
            if replied != nil, replied == true || followUp.deadline <= now {
                await appendActivity(AIActivityEntry(
                    date: now, moduleName: mailGrant?.name ?? "Mail", module: .mail, kind: .read,
                    what: "Checked one thread for a reply", result: replied == true ? "Replied" : "No reply yet", outcome: .info))
            }
            if replied != true, followUp.deadline <= now {
                let by = followUp.deadline.formatted(date: .abbreviated, time: .shortened)
                let text = replied == false
                    ? "Follow-up: \(followUp.senderName) hasn't replied to “\(followUp.subject)” by \(by)."
                    : "Follow-up: check whether \(followUp.senderName) replied to “\(followUp.subject)”. Mail couldn't confirm it by \(by)."
                await appendMessage(AIMessage(role: .assistant, text: text, date: now), ephemeral: false)
            }
        }
        schedules.reviews.removeAll(where: \.isFinished)
        schedules.followUps.removeAll { $0.status != .watching && $0.deadline < now.addingTimeInterval(-7 * 86_400) }
        if changed { try? await saveSchedules() }
    }

    // MARK: Web search

    /// Runs the search the person approved, with the query exactly as they left it, then answers from the results.
    public func runWebSearch(messageID: UUID, query rawQuery: String) async {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !closed, !query.isEmpty, query.count <= 300,
              let index = messages.firstIndex(where: { $0.id == messageID }),
              var search = messages[index].webSearch,
              search.status == .pending || (search.status == .failed && search.problem?.canRetry == true) else { return }
        guard grants[.web]?.read == true, let bridge else {
            notice = "Allow Ask Totality to use Web before searching."
            return
        }
        guard phase == .ready, !Task.isCancelled else { return }
        guard !AISecretRedactor.containsSecret(query) else {
            notice = "Remove the private information before searching."
            return
        }
        let conversation = messages[index].conversationID
        let id = UUID()
        turnID = id
        phase = .thinking
        search.query = query
        search.status = .searched
        search.problem = nil
        messages[index].webSearch = search
        searching = messageID
        let question = search.question
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.turnID == id { self.finishThinking() } }
            await self.performSearch(messageID: messageID, conversation: conversation, query: query,
                                     question: question, id: id, bridge: bridge)
        }
        currentTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func performSearch(messageID: UUID, conversation: UUID?, query: String, question: String,
                               id: UUID, bridge: any AISourceBridge) async {
        func active() -> Bool {
            !closed && turnID == id && !Task.isCancelled && grants[.web]?.read == true
                && messages.contains { $0.id == messageID }
        }
        await persistMessages()
        guard active() else { return }
        let now = clock()
        do {
            let results = try await bridge.webSearch(query).filter { $0.module == .web }
            guard active() else { return }
            await appendActivity(AIActivityEntry(
                date: now, moduleName: grants[.web]?.name ?? "Web", module: .web, kind: .read,
                what: "Searched the web for “\(query.prefix(80))”", result: "\(results.count) results", outcome: .ok
            ))
            guard active() else { return }
            guard !results.isEmpty else {
                searching = nil
                await appendMessage(AIMessage(role: .assistant, text: "The search found nothing for “\(query)”.", date: now,
                                              conversationID: conversation), ephemeral: false)
                return
            }
            // Pages can't propose anything: they're answered from, never acted on.
            let reply = try await engine.answer(question: question, about: nil, grantedRead: [.web], grantedPropose: [],
                                                context: [.web: results], now: now)
            guard active() else { return }
            searching = nil
            var answer = AIMessage(role: .assistant, text: reply.answer, date: now, conversationID: conversation,
                                   sourcesRead: reply.readSummary)
            answer.claims = AskClaims.match(AIAnswerCleaner.clean(reply.answer), items: results)
            await appendMessage(answer, ephemeral: false)
        } catch is CancellationError {
            // Never left as searched with nothing to show.
            if turnID == id { finishThinking() }
            return
        } catch {
            guard active() else { return }
            searching = nil
            if let current = messages.firstIndex(where: { $0.id == messageID }) {
                messages[current].webSearch?.status = .failed
                messages[current].webSearch?.problem = error as? AIWebSearchProblem
                await persistMessages()
                guard active() else { return }
            }
            notice = error.localizedDescription
        }
    }

    /// After No, the words can be looked at again. Nothing is sent until Search.
    func offerWebSearch(messageID: UUID) async {
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              messages[index].webSearch?.status == .cancelled else { return }
        messages[index].webSearch?.status = .pending
        await persistMessages()
    }

    public func cancelWebSearch(messageID: UUID) async {
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              messages[index].webSearch?.status == .pending else { return }
        messages[index].webSearch?.status = .cancelled
        await persistMessages()
    }

    // MARK: Plans

    /// Applies every reversible step of a plan together. If one fails, the ones already applied are
    /// put back, so a plan changes everything or nothing.
    /// Runs the steps that can be undone, or, after some failed, only those again. One that fails leaves
    /// the others done and says which it was.
    public func approvePlan(messageID: UUID) async {
        guard !closed, let index = messages.firstIndex(where: { $0.id == messageID }),
              var plan = messages[index].plan, plan.isValid, !approving.contains(messageID) else { return }
        let failedIDs = Set((plan.failed ?? []).map(\.stepID))
        let retrying = !failedIDs.isEmpty && (plan.status == .applied || plan.status == .failed)
        guard plan.status == .pending || retrying else { return }
        let steps = retrying ? plan.steps.filter { failedIDs.contains($0.id) } : plan.steps
        guard steps.allSatisfy({ mayApprove($0) }) else {
            notice = steps.allSatisfy({ grantedProposeModules.contains($0.module) })
                ? "Ask can’t read something this came from anymore. Turn it back on in Access, or ask again."
                : "Allow proposals for each module in this plan before approving it."
            return
        }
        guard let bridge else {
            notice = "That module isn't ready right now."
            return
        }
        approving.insert(messageID)
        defer { approving.remove(messageID) }
        undoTasks[messageID]?.cancel()
        undoTasks[messageID] = nil
        var applied: [AIPlan.Applied] = []
        var failed: [AIPlan.Applied] = []
        for step in steps {
            guard !closed, !Task.isCancelled, steps.allSatisfy({ mayApprove($0) }) else {
                // Access taken back part way: this yes no longer stands, so what it did goes back.
                let failures = await reverse(applied, in: plan, bridge: bridge)
                plan.status = plan.applied.isEmpty ? .failed : .applied
                plan.undoUntil = nil
                plan.failed = nil
                plan.followUps = []
                plan.receipt = failures.isEmpty
                    ? "\(plan.applied.isEmpty ? "Nothing was changed." : "Nothing more was changed.") Access changed during the plan."
                    : "Couldn’t undo: \(names(failures, in: plan)). Access changed during the plan."
                await save(plan, messageID: messageID)
                for step in steps { await updateActivity(id: step.id, result: failures.contains(step.id) ? "Couldn’t undo" : "Not applied", outcome: failures.contains(step.id) ? .info : .declined) }
                return
            }
            do {
                let execution = try await perform(step, editedBody: nil, bridge: bridge)
                applied.append(AIPlan.Applied(stepID: step.id, result: execution.result, undo: execution.undo))
            } catch {
                failed.append(AIPlan.Applied(stepID: step.id, result: error.localizedDescription, undo: nil))
            }
        }
        let stillOpen = plan.undoUntil.map { clock() <= $0 } ?? false
        if !stillOpen { for i in plan.applied.indices { plan.applied[i].settled = true } }
        plan.applied += applied
        plan.failed = failed.isEmpty ? nil : failed
        for item in failed { await updateActivity(id: item.stepID, result: "Not applied", outcome: .declined) }
        if applied.isEmpty, !(stillOpen && plan.canUndo) {
            plan.status = plan.applied.isEmpty ? .failed : .applied
            plan.undoUntil = nil
            plan.receipt = receipt(for: plan)
            await save(plan, messageID: messageID)
            if plan.status == .applied { await offerFollowUps(messageID: messageID) }
        } else {
            await complete(plan, messageID: messageID, new: applied)
        }
    }

    private func names(_ ids: Set<UUID>, in plan: AIPlan) -> String {
        plan.steps.filter { ids.contains($0.id) }.map(\.body).joined(separator: ", ")
    }

    private func receipt(for plan: AIPlan) -> String {
        let done = plan.applied.count
        let lead = done == 0 ? "Nothing was changed." : done == 1 ? "1 change applied" : "\(done) changes applied"
        let problems = (plan.failed ?? []).compactMap { item in
            plan.steps.first { $0.id == item.stepID }.map { "Couldn’t do “\($0.body)”: \(item.result)" }
        }
        guard !problems.isEmpty else { return lead }
        return ([done == 0 ? lead : lead + "."] + problems).joined(separator: " ")
    }

    private func complete(_ original: AIPlan, messageID: UUID, new: [AIPlan.Applied]? = nil) async {
        var plan = original
        plan.status = .applied
        plan.undoUntil = clock().addingTimeInterval(AIPlan.undoWindow)
        plan.receipt = receipt(for: plan)
        await save(plan, messageID: messageID)
        for item in new ?? plan.applied { await updateActivity(id: item.stepID, result: item.result, outcome: .ok) }
        undoTasks[messageID]?.cancel()
        undoTasks[messageID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(AIPlan.undoWindow))
            guard !Task.isCancelled else { return }
            await self?.finishUndoWindow(messageID: messageID)
        }
    }

    /// Undo puts back every change the plan applied, and drops the sends that were waiting on it.
    public func undoPlan(messageID: UUID) async {
        guard !closed, let index = messages.firstIndex(where: { $0.id == messageID }),
              var plan = messages[index].plan, plan.status == .applied,
              let until = plan.undoUntil, clock() <= until,
              let bridge, !approving.contains(messageID) else { return }
        approving.insert(messageID)
        defer { approving.remove(messageID) }
        undoTasks[messageID]?.cancel()
        undoTasks[messageID] = nil
        let settled = plan.applied.contains { $0.settled == true }
        let failures = await reverse(plan.applied.filter { $0.settled != true && $0.undone != true }, in: plan, bridge: bridge)
        plan.status = .undone
        plan.failed = nil
        plan.undoUntil = nil
        let dropped = plan.followUps.count
        plan.followUps = []
        plan.receipt = (!failures.isEmpty ? "Couldn’t undo: \(names(failures, in: plan))."
                        : settled ? "Undone. Earlier changes stay." : "Undone. Nothing from this plan is left.")
            + (dropped > 0 ? " The \(dropped == 1 ? "message wasn't" : "messages weren't") drafted." : "")
        await save(plan, messageID: messageID)
        for step in plan.steps { await updateActivity(id: step.id, result: failures.contains(step.id) ? "Couldn’t undo" : "Undone", outcome: failures.contains(step.id) ? .info : .declined) }
    }

    /// Undo on one receipt row. The rest stay, and a send the plan held back is no longer offered.
    public func undoStep(messageID: UUID, stepID: UUID) async {
        guard !closed, let index = messages.firstIndex(where: { $0.id == messageID }),
              let plan = messages[index].plan, plan.status == .applied, let until = plan.undoUntil, clock() <= until,
              let item = plan.applied.first(where: { $0.stepID == stepID }), plan.canUndo(item),
              let bridge, !approving.contains(messageID) else { return }
        // The last one is the whole plan undone.
        guard plan.applied.filter({ plan.canUndo($0) }).count > 1 || plan.applied.contains(where: { $0.settled == true }) else {
            return await undoPlan(messageID: messageID)
        }
        approving.insert(messageID)
        defer { approving.remove(messageID) }
        let failed = await !reverse([item], in: plan, bridge: bridge).isEmpty
        guard let current = messages.firstIndex(where: { $0.id == messageID }), var updated = messages[current].plan else { return }
        if failed {
            notice = "Couldn’t undo: \(names([stepID], in: updated))."
        } else {
            for i in updated.applied.indices where updated.applied[i].stepID == stepID { updated.applied[i].undone = true }
            updated.followUps = []
        }
        await save(updated, messageID: messageID)
        await updateActivity(id: stepID, result: failed ? "Couldn’t undo" : "Undone", outcome: failed ? .info : .declined)
    }

    public func declinePlan(messageID: UUID) async {
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              var plan = messages[index].plan, plan.status == .pending, !approving.contains(messageID) else { return }
        plan.status = .declined
        plan.followUps = []
        await save(plan, messageID: messageID)
        for step in plan.steps { await updateActivity(id: step.id, result: "Declined", outcome: .declined) }
    }

    /// When Undo ends, each send the plan held back is offered on its own card.
    func finishUndoWindow(messageID: UUID) async {
        undoTasks[messageID] = nil
        guard !closed, let index = messages.firstIndex(where: { $0.id == messageID }),
              let waiting = messages[index].plan, waiting.status == .applied, waiting.undoUntil != nil else { return }
        await offerFollowUps(messageID: messageID)
    }

    private func offerFollowUps(messageID: UUID) async {
        guard !closed, let index = messages.firstIndex(where: { $0.id == messageID }),
              var plan = messages[index].plan else { return }
        let followUps = plan.followUps.filter { mayApprove($0) && $0.isValid(body: $0.body) }
        let conversation = messages[index].conversationID
        plan.undoUntil = nil
        plan.followUps = []
        await save(plan, messageID: messageID)
        for proposal in followUps {
            await appendActivity(AIActivityEntry(
                id: proposal.id, date: clock(), moduleName: grants[proposal.module]?.name ?? proposal.module.rawValue,
                module: proposal.module, kind: .proposed, what: "\(proposal.title) \(proposal.body.prefix(80))",
                result: "Waiting for you", outcome: .info
            ))
            await appendMessage(AIMessage(role: .assistant, text: "Now review this separately:", date: clock(),
                                          conversationID: conversation, proposal: proposal), ephemeral: false)
        }
    }

    private func reverse(_ applied: [AIPlan.Applied], in plan: AIPlan, bridge: any AISourceBridge) async -> Set<UUID> {
        var failures = Set<UUID>()
        for item in applied.reversed() {
            guard let step = plan.steps.first(where: { $0.id == item.stepID }), let info = item.undo else {
                failures.insert(item.stepID)
                continue
            }
            do {
                if step.kind == .scheduleReview || step.kind == .watchReply {
                    try await cancelSchedule(info["schedule"].flatMap(UUID.init))
                } else {
                    try await bridge.undo(step, info: info)
                }
            } catch { failures.insert(item.stepID) }
        }
        return failures
    }

    /// What a new time for an event runs into, when Ask may read the calendar.
    public func overlapNote(for action: AIProposedAction) -> String? {
        guard action.status == .pending, [.moveCalendarEvent, .createCalendarEvent].contains(action.kind),
              grants[.calendar]?.read == true, let grant = grants[.calendar] else { return nil }
        return bridge?.overlapping(action, access: AIReadAccess(grant: grant, mailGrant: grants[.mail]))
    }

    private func save(_ plan: AIPlan, messageID: UUID) async {
        guard let index = messages.firstIndex(where: { $0.id == messageID }) else { return }
        messages[index].proposal = nil
        messages[index].plan = plan
        await persistMessages()
    }

    /// Picks one of the candidates Ask offered. It becomes an ordinary proposal that still needs approval.
    public func choose(messageID: UUID, choiceID: UUID) async {
        guard !closed, let index = messages.firstIndex(where: { $0.id == messageID }),
              messages[index].proposal == nil,
              let choice = messages[index].choices?.first(where: { $0.id == choiceID }),
              choice.status == .pending, choice.isValid(body: choice.body),
              mayApprove(choice) else { return }
        var groups = messages[index].pendingSteps ?? [[choice]]
        guard let slot = groups.firstIndex(where: { $0.contains(where: { $0.id == choiceID }) }) else { return }
        groups[slot] = [choice]
        guard groups.joined().allSatisfy({ $0.status == .pending && $0.isValid(body: $0.body)
            && mayApprove($0) }) else {
            notice = "Access changed. Ask again after checking access."
            return
        }
        if let next = groups.first(where: { $0.count > 1 }) {
            messages[index].pendingSteps = groups
            messages[index].choices = next
            messages[index].choicePrompt = "Which item did you mean?"
            await persistMessages()
            return
        }
        let steps = groups.flatMap { $0 }
        let inward = steps.filter(\.kind.isReversible)
        let separate = steps.filter { !$0.kind.isReversible }
        let conversation = messages[index].conversationID
        messages[index].pendingSteps = nil
        messages[index].choices = nil
        messages[index].choicePrompt = nil
        if steps.count > 1, !inward.isEmpty {
            messages[index].plan = AIPlan(steps: inward, followUps: separate)
        } else {
            messages[index].proposal = steps.first
            for action in steps.dropFirst() {
                messages.append(AIMessage(role: .assistant, text: "Also for your review", date: clock(),
                                          conversationID: conversation, proposal: action))
            }
        }
        await persistMessages()
        for action in inward.isEmpty ? steps : inward {
            await appendActivity(AIActivityEntry(
                id: action.id, date: clock(), moduleName: grants[action.module]?.name ?? action.module.rawValue,
                module: action.module, kind: .proposed, what: "\(action.title) \(action.body.prefix(80))",
                result: "Waiting for you", outcome: .info))
        }
    }

    /// Leaves an item out of a waiting send, or puts it back. The last one can't be left out; Decline does that.
    public func setPicked(_ itemID: String, _ picked: Bool, messageID: UUID) async {
        guard let index = messages.firstIndex(where: { $0.id == messageID }), var proposal = messages[index].proposal,
              proposal.kind == .sendPhotos, proposal.status == .pending, !approving.contains(proposal.id) else { return }
        let offered = (proposal.metadata["offeredIDs"] ?? proposal.metadata["itemIDs"] ?? "").split(separator: ",").map(String.init)
        var chosen = Set(proposal.itemIDs)
        if picked { chosen.insert(itemID) } else { chosen.remove(itemID) }
        let kept = offered.filter(chosen.contains)
        guard !kept.isEmpty else { return }
        proposal.metadata["offeredIDs"] = offered.joined(separator: ",")
        proposal.metadata["itemIDs"] = kept.joined(separator: ",")
        proposal.body = kept.count == 1 ? "1 photo" : "\(kept.count) photos"
        proposal.title = "Send \(proposal.body)?"
        messages[index].proposal = proposal
        await persistMessages()
    }

    public func decline(messageID: UUID) async {
        guard let index = messages.firstIndex(where: { $0.id == messageID }),
              var proposal = messages[index].proposal,
              proposal.status == .pending, !proposal.isSending, !approving.contains(proposal.id) else { return }
        proposal.status = .declined
        messages[index].proposal = proposal
        await persistMessages()
        await updateActivity(id: proposal.id, result: "Declined", outcome: .declined)
    }

    public func clearActivityOlderThan30Days() async {
        let cutoff = clock().addingTimeInterval(-30 * 86_400)
        do {
            try await vault.clearActivity(before: cutoff)
        } catch {
            notice = "Couldn’t clear all older activity. Try again."
        }
        activityRevision += 1
    }

    func activityPage(before cursor: AIActivityPage.Cursor? = nil,
                      including: @Sendable (AIActivityEntry) -> Bool = { _ in true }) async throws -> AIActivityPage {
        try await vault.activityPage(before: cursor, including: including)
    }

    func exportActivity(to url: URL) async throws {
        try await vault.exportActivity(to: url)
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

    static let tooSlow = "That was taking too long on this iPhone, so I stopped. Try asking about one thing at a time."
    /// The longest an answer may think before Ask stops it (walkthrough: Weather and Social spun for 30 s+).
    static var timeLimit: Duration = .seconds(40)

    static func nothingToRead(in module: ModuleID?, names: [ModuleID: AIAccessGrant]) -> String {
        guard let module, let name = names[module]?.name else {
            return "There’s nothing here for Ask to read yet."
        }
        return "There’s nothing in \(name) for Ask to read yet."
    }

    /// Runs `work`, or gives up after `timeLimit` and returns nil. The answer stops at the limit even if
    /// the work is slow to notice it was cancelled; a late result is dropped.
    static func withinTimeLimit<T: Sendable>(_ work: @escaping @MainActor @Sendable () async throws -> T) async throws -> T? {
        let limit = timeLimit
        let worker = Task { @MainActor in try await work() }
        let gate = FinishOnce()
        let outcome: Result<T?, any Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timer = Task { @MainActor in
                    try? await Task.sleep(for: limit)
                    guard !Task.isCancelled, gate.claim() else { return }
                    worker.cancel()
                    continuation.resume(returning: .success(nil))
                }
                Task { @MainActor in
                    let result: Result<T?, any Error>
                    do { result = .success(try await worker.value) } catch { result = .failure(error) }
                    timer.cancel()
                    if gate.claim() { continuation.resume(returning: result) }
                }
            }
        } onCancel: {
            worker.cancel()
        }
        return try outcome.get()
    }

    private func appendMessage(_ message: AIMessage, ephemeral: Bool) async {
        var message = message
        if message.role == .assistant { message.text = AIAnswerCleaner.clean(message.text) }
        message = message.redactingSecrets()
        if ephemeral { ephemeralMessageIDs.insert(message.id) }
        messages.append(message)
        if partial?.id == message.id { partial = nil }
        if !ephemeral { await persistMessages() }
    }

    func persistMessages() async {
        try? await vault.saveMessages(messages.filter { !ephemeralMessageIDs.contains($0.id) })
    }

    /// Whether a source under an answer can still be opened. When it can't, says why and opens nothing.
    func mayOpenSource(_ hit: SearchHit) -> Bool {
        if canOpen(hit) { return true }
        notice = grantedReadModules.contains(hit.module)
            ? "That isn’t there anymore."
            : "Ask can’t read that anymore, so it wasn’t opened."
        return false
    }

    func canOpen(_ hit: SearchHit) -> Bool {
        guard !closed, grantedReadModules.contains(hit.module), let grant = grants[hit.module] else { return false }
        return bridge?.canOpen(hit, access: AIReadAccess(grant: grant, mailGrant: grants[.mail])) == true
    }

    func recordRead(for module: ModuleID, items: [AIContextItem], at date: Date) async {
        grants[module]?.lastUsed = date
        let name = grants[module]?.name ?? module.rawValue.capitalized
        let auditableItems = items.filter { $0.isEphemeral != true }
        let previewTitles = auditableItems.prefix(2).map(\.title).joined(separator: ", ")
        let description: String
        if previewTitles.isEmpty { description = "Read \(name) on this device" }
        else if items.count == 1 { description = previewTitles }
        else { description = "\(items.count) items (\(previewTitles))" }
        await appendActivity(AIActivityEntry(
            date: date,
            moduleName: name,
            module: module,
            kind: .read,
            what: description,
            source: auditableItems.first?.reference
        ))
        try? await vault.noteRead(module, at: date)
    }

    private func appendActivity(_ entry: AIActivityEntry) async {
        do {
            try await vault.appendActivity(entry)
            activityRevision += 1
        } catch {
            notice = "Couldn’t save an activity entry."
        }
    }

    private func updateActivity(id: UUID, result: String, outcome: AIActivityEntry.Outcome) async {
        do {
            try await vault.updateActivity(id: id, result: result, outcome: outcome)
            activityRevision += 1
        } catch {
            notice = "Couldn’t save the activity outcome."
        }
    }
}


/// Lets exactly one of two racing tasks finish a continuation.
@MainActor
private final class FinishOnce {
    private var done = false
    func claim() -> Bool {
        guard !done else { return false }
        done = true
        return true
    }
}
