import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

/// Tasks two-user device case (docs/two-user-test-plan.md §§1–2; shared list Viewer/Editor & removal covered in
/// `SharingTwoUserTests` at `SharingTests.swift:260` & `DatabaseTwoUserTests` at `DatabaseTests.swift:221`; server in `backend-tests/two-user.test.js`).
/// §2 cases:
/// 1. Cross-key: B's key fails with `CryptoError.authenticationFailed` on A's task and `store` rejects foreign ciphertext.
/// 2. Forged ID swap: relabeling B's sealed task with A's ID fails with `CryptoError.authenticationFailed` without changing A's tasks.
/// 3. Same-phone switch: second key sees empty `everything().tasks`.
/// 4-5. Shared list Viewer/Editor, assignment, third-party placeholder, and removal: see `SharingTwoUserTests`.
@Suite struct TasksAccountSwitchTwoUserTests {
    @MainActor @Test func secondAccountCannotInheritTheFirst() async throws {
        let store = MemoryBlobs()
        let a = TaskVault(store: store, rootKey: try .generate())
        let b = TaskVault(store: store, rootKey: try .generate())
        let item = TaskItem(title: "Check the ropes", createdAt: Date())
        try await a.save(item)
        await #expect(throws: CryptoError.authenticationFailed) { try await b.task(item.id) }
        #expect(try await b.everything().tasks.isEmpty)
        #expect(try await a.task(item.id).id == item.id)
    }

    @Test func anotherPersonCantReadOrSwapTasks() async throws {
        let a = TaskVault(store: MemoryBlobs(), rootKey: try ContentRootKey.generate())
        let b = TaskVault(store: MemoryBlobs(), rootKey: try ContentRootKey.generate())
        let now = Date(timeIntervalSince1970: 1_796_724_000)

        let taskA = TaskItem(title: "Marigold errand", createdAt: now)
        try await a.save(taskA)
        let sealedA = try #require(try await a.sealedObject(taskA.id))

        await #expect(throws: CryptoError.authenticationFailed) { try await b.store(sealedA, ifLocalHash: nil) }
        #expect(try await b.everything().tasks.isEmpty)

        let taskB = TaskItem(title: "Juniper errand", createdAt: now)
        try await b.save(taskB)
        let sealedB = try #require(try await b.sealedObject(taskB.id))
        let swapped = SealedObject(id: taskA.id, kind: sealedA.kind, meta: sealedB.meta, body: sealedB.body)
        await #expect(throws: CryptoError.authenticationFailed) { try await a.store(swapped, ifLocalHash: sealedA.hash) }
        #expect(try await a.everything().tasks.map(\.title) == ["Marigold errand"])
    }

    /// The model itself keeps nothing once its account leaves, and what was mid-delete is really deleted.
    @MainActor @Test func aClosedModelHoldsNothing() async throws {
        let store = MemoryBlobs()
        let key = try ContentRootKey.generate()
        let vault = TaskVault(store: store, rootKey: key)
        let kept = TaskItem(title: "Check the ropes", createdAt: Date()), gone = TaskItem(title: "Old errand", createdAt: Date())
        try await vault.save(kept)
        try await vault.save(gone)
        let model = TasksModel(vault: vault)
        await model.load()
        #expect(model.tasks.count == 2)
        await model.delete(tasks: [gone.id])
        model.requestedTask = kept.id
        await model.stopForKeyChange()
        #expect(model.tasks.isEmpty && model.lists.isEmpty && model.events.isEmpty)
        #expect(model.pendingDelete == nil && model.requestedTask == nil && model.phase == .loading)
        await model.load()
        #expect(model.tasks.isEmpty)
        #expect(try await TaskVault(store: store, rootKey: key).everything().tasks.map(\.title) == ["Check the ropes"])
    }
}
