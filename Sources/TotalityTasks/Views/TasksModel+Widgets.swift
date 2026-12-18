import Foundation
import TotalityCore

/// Tasks' part of the widgets' snapshot: Today, the Inbox and each active project, soonest first.
extension TasksModel {
    public func widgetLists() -> [WidgetSnapshot.List] {
        var lists = [
            widgetList(id: WidgetSnapshot.todayID, name: TaskBucket.today.name, tasks: tasks(in: .today)),
            widgetList(id: WidgetSnapshot.inboxID, name: TaskBucket.inbox.name, tasks: tasks(in: .inbox)),
        ]
        for project in activeProjects {
            lists.append(widgetList(id: project.id.uuidString, name: project.name, tasks: tasks.filter { $0.listID == project.id }))
        }
        return lists
    }

    public var widgetTodayCount: Int {
        tasks(in: .today).filter { !$0.isCompleted }.count
    }

    private func widgetList(id: String, name: String, tasks: [TaskItem]) -> WidgetSnapshot.List {
        let open = tasks.filter { !$0.isCompleted }
        let soonest = open.sorted { a, b in
            let first = Self.widgetDue(a, in: calendar), second = Self.widgetDue(b, in: calendar)
            if first != second { return (first ?? .distantFuture) < (second ?? .distantFuture) }
            return a.order < b.order
        }
        return WidgetSnapshot.List(
            id: id, name: name, left: open.count,
            items: soonest.prefix(WidgetSnapshot.itemsPerList).map {
                WidgetSnapshot.Item(title: $0.displayTitle, detail: Self.widgetDetail($0, in: calendar))
            }
        )
    }

    static func widgetDue(_ task: TaskItem, in calendar: Calendar) -> Date? {
        if let deadline = task.deadline { return deadline.date(at: task.deadlineTime ?? TaskTime(hour: 23, minute: 59)!, in: calendar) }
        if let when = task.when { return when.date(at: task.time ?? TaskTime(hour: 0)!, in: calendar) }
        return nil
    }

    /// "Friday · 6:00 PM", or just the day, or nothing.
    static func widgetDetail(_ task: TaskItem, in calendar: Calendar) -> String {
        let day = task.deadline ?? task.when
        let time = task.deadline != nil ? task.deadlineTime : task.time
        guard let day else { return "" }
        var style = Date.FormatStyle(date: .omitted, time: .omitted).weekday(.wide)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        let date = day.date(at: time ?? TaskTime(hour: 12)!, in: calendar)
        let name = date.formatted(style)
        guard let time else { return name }
        var clock = Date.FormatStyle(date: .omitted, time: .shortened)
        clock.calendar = calendar
        clock.timeZone = calendar.timeZone
        return name + " · " + day.date(at: time, in: calendar).formatted(clock)
    }
}
