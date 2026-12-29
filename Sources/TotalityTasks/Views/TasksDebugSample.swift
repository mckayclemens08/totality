#if DEBUG
import Foundation

extension TasksModel {
    /// Seeds the approved mockup's four sample tasks (`1 of 4`) in memory only.
    public func applyDebugSample() {
        skipsAutomaticLoad = true
        let now = Date()
        let today = TaskDay(now, in: calendar)
        let list = TaskList(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000301")!,
            name: "Uintas trip",
            kind: .project,
            createdAt: now
        )
        func make(_ n: Int, _ title: String, done: Bool = false) -> TaskItem {
            TaskItem(
                id: UUID(uuidString: String(format: "00000000-0000-0000-0000-0000000003%02d", n))!,
                title: title,
                when: today,
                listID: list.id,
                order: Double(n),
                createdAt: now,
                completedAt: done ? now : nil
            )
        }
        lists = [list]
        tasks = [
            make(1, "Print permit", done: true),
            make(2, "Fuel canister"),
            make(3, "Charge lamp"),
            make(4, "Call Leo"),
        ]
        refreshFailed = false
        phase = .ready
    }
}
#endif
