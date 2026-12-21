import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

/// AI two-user device case (docs/two-user-test-plan.md §§1–2). Server coverage: none (grants/prompts stay on device).
/// §2 cases:
/// 1-2. Cross-key vault isolation: A's sealed grants/messages return nil under B's key.
/// 3. Same-phone switch: `AIModel.close()` + new root key starts with all grants off and reads zero items.
/// 4-5. Sharing/block/outward approval: `AIPlan.isValid` refuses outward actions bundled into an automatic plan (`AITests` covers per-action approval).
@Suite struct AIAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let store = AIMemoryStore()
        let a = AIModel(vault: AIVault(store: store, rootKey: try .generate()), modelStore: LocalOpenModelStore(directory: nil))
        await a.load()
        await a.setGrant(.tasks, scope: .propose, to: true)
        #expect(a.grants[.tasks]?.propose == true)
        await a.close()
        let b = AIModel(vault: AIVault(store: store, rootKey: try .generate()), modelStore: LocalOpenModelStore(directory: nil))
        await b.load()
        #expect(b.grants.values.allSatisfy { !$0.read && !$0.propose })
        #expect(AIAccessGrant.emptyGrants.values.allSatisfy { !$0.isAnyGranted })
    }

    @Test func anotherKeyCannotReadVaultAndOutwardActionsStayGated() async throws {
        let store = AIMemoryStore()
        let a = AIVault(store: store, rootKey: try .generate())
        var grants = Array(AIAccessGrant.emptyGrants.values)
        if let index = grants.firstIndex(where: { $0.module == .calendar }) {
            grants[index].read = true
            grants[index].propose = true
        }
        try await a.commitGrantChange(AIGrantChange(
            grants: grants,
            entry: AIActivityEntry(moduleName: "Calendar", module: .calendar, kind: .grant, what: "Granted access"),
            revokesAccess: false
        ))
        try await a.saveMessages([AIMessage(role: .user, text: "Marigold private prompt")])

        let b = AIVault(store: store, rootKey: try .generate())
        #expect(await b.grants() == nil)
        #expect(await b.messages() == nil)

        #expect(AIProposedActionKind.replyEmail.isOutward)
        #expect(AIProposedActionKind.newEmail.isOutward)
        #expect(AIProposedActionKind.sendMessage.isOutward)
        #expect(AIProposedActionKind.draftPost.isOutward)
        #expect(AIProposedActionKind.deleteCalendarEvent.isOutward)
        let plan = AIPlan(
            steps: [AIProposedAction(kind: .sendMessage, module: .messages, title: "Send?", body: "Hi", metadata: ["chat": "c1"])],
            followUps: []
        )
        #expect(!plan.isValid)
    }
}
