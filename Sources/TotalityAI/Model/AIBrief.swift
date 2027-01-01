import Foundation
import TotalityCore

/// Builds the daily brief from items Ask was allowed to read. No model is needed for the rows.
enum AIBriefBuilder {
    static func isBriefRequest(_ question: String) -> Bool {
        let lower = question.lowercased()
        return ["my day", "daily brief", "brief me", "today look like", "today looking like", "what's on today",
                "whats on today", "plan for today", "morning brief"].contains { lower.contains($0) }
    }

    static func build(context: [ModuleID: [AIContextItem]], now: Date, calendar: Calendar = .current) -> AIBrief {
        var timed: [(Date, AIBrief.Row)] = []
        var untimed: [AIBrief.Row] = []
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? now

        for event in context[.calendar] ?? [] {
            guard let date = event.date, date >= start, date < end else { continue }
            let time = date.formatted(.dateTime.hour().minute())
            var row = AIBrief.Row(time: time, text: event.title, module: .calendar, source: event.reference)
            if date > now, let travel = event.metadata["travelSeconds"].flatMap(TimeInterval.init), travel.isFinite, travel > 0 {
                row.detail = "Leave by " + date.addingTimeInterval(-travel).formatted(.dateTime.hour().minute())
            }
            timed.append((date, row))
        }
        for task in context[.tasks] ?? [] {
            guard let date = task.date, date < end else { continue }
            let label = date < start ? "Overdue" : "Today"
            untimed.append(AIBrief.Row(time: label, text: task.title, module: .tasks, source: task.reference))
        }
        if let weather = context[.weather]?.first {
            untimed.append(AIBrief.Row(time: "Weather", text: [weather.title, weather.detail].filter { !$0.isEmpty }
                .joined(separator: " · "), module: .weather, source: weather.reference))
        }
        let rows = timed.sorted { $0.0 < $1.0 }.map(\.1) + untimed
        return AIBrief(date: now, rows: Array(rows.prefix(8)), note: nil)
    }
}
