import Foundation
import Testing
import TotalityCore
@testable import TotalityTasks

@Suite("Tasks HomeCopy")
struct TasksHomeCopyTests {
    @Test("Saved Tasks copy keeps completion marks, exact counts, row targets, and titles containing ' of ' or ' left'")
    func roundTripPreservesCountsCompletionAndTargets() throws {
        let id1 = UUID()
        let id2 = UUID()
        let copy = TasksHomeCopy(
            done: 1,
            planned: 2,
            rows: [
                .init(id: id1, title: "Turn left at the bridge", isDone: true, target: NotificationTarget(module: .tasks, kind: "task", item: id1.uuidString)),
                .init(id: id2, title: "Box of screws", isDone: false, target: NotificationTarget(module: .tasks, kind: "task", item: id2.uuidString)),
            ]
        ).owned(by: "owner-1")
        let decoded = try JSONDecoder().decode(TasksHomeCopy.self, from: JSONEncoder().encode(copy))
        #expect(decoded.done == 1)
        #expect(decoded.planned == 2)
        #expect(decoded.rows.count == 2)
        #expect(decoded.rows[0].title == "Turn left at the bridge")
        #expect(decoded.rows[0].isDone == true)
        #expect(decoded.rows[0].target?.owner == "owner-1")
        #expect(decoded.rows[1].title == "Box of screws")
        #expect(decoded.rows[1].isDone == false)
        #expect(decoded.rows[1].target?.item == id2.uuidString)
    }
}
