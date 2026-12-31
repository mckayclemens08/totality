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

@MainActor @Suite struct Stage7ListTwoUserTests {
    @Test func emptyAssignmentListSurvivesRoleChangesUntilRevoked() async throws {
        let server = FakeServer()
        let owner = SharedListsModel(rooms: server.device(for: "userone"))
        let member = SharedListsModel(rooms: server.device(for: "usertwo"))
        await owner.refresh()
        let list = TaskList(name: "Packing", kind: .project, createdAt: agreed)
        let room = try #require(await owner.share(list, tasks: [], with: ["usertwo": .viewer]))
        await member.refresh()
        #expect(member.assignedToMe.isEmpty && member.invites.count == 1)
        await member.accept(try #require(member.invites.first))
        #expect(member.list(room) != nil && member.assignedToMe.isEmpty)
        #expect(!(await member.add("Tent", to: room)))
        await owner.setRole(.editor, for: "usertwo", in: room)
        await member.refresh()
        #expect(await member.add("Tent", to: room))
        #expect(await member.add("Fuel", to: room))
        let rows = try #require(member.list(room)?.liveTasks)
        try #require(rows.count == 2)
        await member.move(rows[1].id, onto: rows[0].id, in: room)
        await member.rename(room, to: "Cabin")
        await member.change(rows[0].id, in: room) { $0.title = "Shelter"; $0.when = day(2026, 12, 26) }
        await member.assign(rows[0].id, in: room, to: "usertwo")
        #expect(await member.comment("Packed", on: rows[0].id, in: room))
        await owner.refresh()
        let saved = try #require(owner.list(room))
        #expect(saved.displayName == "Cabin" && saved.liveTasks.map(\.task.title) == ["Fuel", "Shelter"])
        #expect(saved.tasks[rows[0].id]?.task.when == day(2026, 12, 26))
        #expect(saved.comments.last?.text == "Packed" && !saved.activity.isEmpty)
        await owner.setRole(.viewer, for: "usertwo", in: room)
        await member.refresh()
        #expect(member.assignedToMe.isEmpty && !member.canEdit(room))
        await member.rename(room, to: "Denied")
        #expect(member.list(room)?.displayName == "Cabin")
        let link = try #require(SharedRoomLink(kind: .list, room: room, item: list.id))
        await owner.remove("usertwo", from: room)
        await #expect(throws: SharedRoomError.notAllowed) { try await member.linkedCard(link, opening: true) }
        #expect(member.list(room) == nil)
        #expect(!(await member.comment("Late", on: rows[0].id, in: room)))
        #expect(server.sentMessages.isEmpty)
    }
}
