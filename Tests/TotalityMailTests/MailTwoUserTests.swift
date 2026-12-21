import Foundation
import Testing
import TotalityCore
@testable import TotalityMail

/// Mail two-user device case (docs/two-user-test-plan.md §§1–2; server side in backend-tests/mail.test.js).
/// §2 cases:
/// 1. Cross-key: B cannot decrypt A's drafts or outside-account sign-in credentials.
/// 2. Forged ID swap: relabeling B's sealed draft with A's ID is rejected without changing A's draft.
/// 3. Same-phone switch: B sees empty `outsideAccounts()` and `drafts()` on shared storage.
/// 4-5. Calendar invite / block sender: covered on server (`backend-tests/mail.test.js`).
@Suite struct MailAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let store = MailMemoryStore()
        let keys = MailMemoryKeys()
        let a = MailVault(store: store, rootKey: try .generate(), account: UUID().uuidString.lowercased(), secrets: keys)
        let b = MailVault(store: store, rootKey: try .generate(), account: UUID().uuidString.lowercased(), secrets: keys)
        let inbox = OutsideAccount(provider: .icloud, address: "alex@example.org", addedAt: Date())
        try await a.save(inbox, credential: .appPassword(UUID().uuidString), at: Date())
        try await a.save(MailDraft(to: [MailAddress(address: "friend@usetotality.com")], subject: "Marigold draft", body: "Body"))
        #expect(try await b.outsideAccounts().isEmpty)
        #expect(try await b.drafts().isEmpty)
        #expect(try await b.signIn(for: inbox.id) == nil)
        #expect(try await a.signIn(for: inbox.id) != nil)
    }

    @Test func anotherPersonCantReadOrSwapMailDrafts() async throws {
        let a = MailVault(store: MailMemoryStore(), rootKey: try .generate(), account: "marigold@usetotality.com")
        let b = MailVault(store: MailMemoryStore(), rootKey: try .generate(), account: "juniper@usetotality.com")

        let draftA = MailDraft(to: [MailAddress(address: "friend@usetotality.com")], subject: "Marigold secret", body: "Private mail body")
        try await a.save(draftA)
        let idA = try #require(try await a.sealedObjectIDs().first)
        let sealedA = try #require(try await a.sealedObject(idA))

        await #expect(throws: (any Error).self) { try await b.store(sealedA, ifLocalHash: nil) }
        #expect(try await b.drafts().isEmpty)

        let draftB = MailDraft(to: [MailAddress(address: "other@usetotality.com")], subject: "Juniper note", body: "Other body")
        try await b.save(draftB)
        let idB = try #require(try await b.sealedObjectIDs().first)
        let sealedB = try #require(try await b.sealedObject(idB))
        let swapped = SealedObject(id: idA, kind: sealedA.kind, meta: sealedB.meta, body: sealedB.body)
        await #expect(throws: (any Error).self) { try await a.store(swapped, ifLocalHash: sealedA.hash) }
        #expect(try await a.drafts().map(\.subject) == ["Marigold secret"])
    }
}
