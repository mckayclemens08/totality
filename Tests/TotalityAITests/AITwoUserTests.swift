import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

/// AI two-user device case (docs/two-user-test-plan.md §§1–2). Server coverage: none (grants/prompts stay on device).
/// §2 cases:
/// 1-2. Cross-key vault isolation: B's key fails to read A's sealed grants and prompts (`AIVault` uses fixed singleton keys per data kind, so no multi-record forged ID swap table exists).
/// 3. Same-phone switch: `AIModel.close()` + new root key starts with all grants off and reads zero items.
/// 4-5. Approval & read-only Money scope: outward actions never enter an automatic `AIPlan`, and `.money` is excluded from Ask grants (full per-action approval gates are tested in `AITests.swift`).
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

    /// Signing out leaves nothing of the first account in memory, and nothing of it is lost from its own vault.
    @MainActor @Test func signingOutClearsTheConversationButKeepsItSaved() async throws {
        let store = AIMemoryStore()
        let key = try ContentRootKey.generate()
        let a = AIModel(vault: AIVault(store: store, rootKey: key), modelStore: LocalOpenModelStore(directory: nil))
        await a.load()
        await a.setGrant(.tasks, scope: .propose, to: true)
        await a.ask("What is due today?")
        let saved = a.messages.count
        #expect(saved > 0)
        await a.close()
        #expect(a.messages.isEmpty)
        #expect(a.notice == nil)
        #expect(a.grants.values.allSatisfy { !$0.isAnyGranted })
        let again = AIModel(vault: AIVault(store: store, rootKey: key), modelStore: LocalOpenModelStore(directory: nil))
        await again.load()
        #expect(again.messages.count == saved)
        #expect(again.grants[.tasks]?.propose == true)
    }

    @Test func anotherKeyCannotReadVaultAndOutwardAndPayActionsStayBlocked() async throws {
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
        #expect(AIAccessGrant.emptyGrants[.money] == nil)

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
