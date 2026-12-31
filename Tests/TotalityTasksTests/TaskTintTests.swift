import Foundation
import Testing
import TotalityUI
@testable import TotalityTasks

@MainActor
struct TaskTintTests {
    @Test func priorityColorsTheCircleBeforeTheList() {
        let list = UUID()
        #expect(TaskTint.of(priority: .high, listID: list, theme: .light) == Theme.light.clay)
        #expect(TaskTint.of(priority: .medium, listID: list, theme: .light) == Theme.light.gold)
        #expect(TaskTint.of(priority: .low, listID: list, theme: .light) == Theme.light.blue)
    }

    @Test func aListKeepsOneColorThatIsNotTheDoneColor() {
        for _ in 0..<40 {
            let list = UUID()
            let color = TaskTint.of(priority: .none, listID: list, theme: .light)
            #expect(color == TaskTint.of(priority: .none, listID: list, theme: .light))
            #expect(color != Theme.light.teal)
        }
        #expect(TaskTint.of(priority: .none, listID: nil, theme: .light) == Theme.light.blue)
    }
}
