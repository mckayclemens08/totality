import Foundation
import TotalityCore

/// A head start on the answer while a question is being typed. It only reads what's already on this iPhone
/// from sources Ask may read, and only for a plain question: no action, card, record or one-time access.
/// Send reads and checks everything again and takes the words only if the prompt came out exactly the same.
extension AIModel {
    /// Sources whose items are in memory, so reading them asks nothing of the network.
    static let draftableModules: Set<ModuleID> = [.tasks, .contacts, .clock, .hiking, .player]

    /// The words in the field changed: what was started no longer counts, and a pause starts again.
    public func draftChanged(_ text: String) {
        dropDraft()
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !closed, phase == .ready, !accessIsPending, !question.isEmpty, engine is LocalOpenModelEngine else { return }
        draftQuestion = question
        draftTask = Task { @MainActor [weak self] in
            if !question.hasSuffix("?") { try? await Task.sleep(for: .milliseconds(700)) }
            guard !Task.isCancelled else { return }
            await self?.headStart(question)
        }
    }

    /// Ask left the screen or the app, access changed, or the words did.
    public func dropDraft() {
        draftTask?.cancel()
        draftTask = nil
        draftQuestion = nil
        (engine as? LocalOpenModelEngine)?.draft.drop()
    }

    private func headStart(_ question: String) async {
        let device = phone()
        guard let local = engine as? LocalOpenModelEngine, !closed, phase == .ready, !device.lowPower, !device.hot,
              device.contextsToKeep > 0, !(AIEngineChoice.chosen() == .apple && AppleModel.isReady) else { return }
        let scope = AIReadScope(question: question, focusedModule: nil, granted: grantedReadModules)
        guard scope.denial == nil, scope.modules.isSubset(of: Self.draftableModules),
              !AIIntentGuard.looksActionable(question), AIIntentGuard.directTools(question).isEmpty,
              !AIBriefBuilder.isBriefRequest(question), !AIReadScope.pointsAtSomething(question) else { return }
        let now = now()
        var context: [ModuleID: [AIContextItem]] = [:]
        if let bridge {
            for (module, _, _) in AIAccessGrant.defaultOrder where scope.modules.contains(module) {
                guard !Task.isCancelled, let grant = grants[module], grant.read else { return }
                let access = AIReadAccess(grant: grant, mailGrant: grants[.mail], question: question)
                guard let items = try? await bridge.fetchItems(for: module, limit: 25, access: access) else { return }
                let own = items.filter { $0.module == module }
                guard !own.contains(where: { $0.isEphemeral == true }) else { return }
                if !own.isEmpty { context[module] = own }
            }
        }
        guard !Task.isCancelled, scope.modules.allSatisfy({ grants[$0]?.read == true }) else { return }
        let found = context
        await AskStream.$headStart.withValue(true) {
            _ = try? await local.answerInScope(question: question, about: nil, grantedRead: scope.modules,
                                               grantedPropose: [], context: found, now: now)
        }
    }
}
