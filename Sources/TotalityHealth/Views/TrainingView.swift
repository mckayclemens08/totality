import SwiftUI
import TotalityCore
import TotalityUI

/// Training (mockup screens 5a and 8b): start empty or from a routine, this week's training days, and
/// past workouts and hikes.
struct TrainingView: View {
    @Bindable var model: HealthModel
    @Binding var showsWorkout: Bool
    @State private var editingRoutine: Routine?
    @State private var viewing: Workout?
    @State private var pendingDeletion: Deletion?

    private enum Deletion {
        case routine(Routine)
        case workout(Workout)

        var title: String {
            switch self {
            case .routine(let routine): "Delete the routine “\(routine.name)”?"
            case .workout(let workout): "Delete the workout “\(workout.title)”?"
            }
        }
    }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            if let active = model.activeWorkout {
                Button { showsWorkout = true } label: {
                    HStack(spacing: Space.s2) {
                        VStack(alignment: .leading, spacing: Space.s1 / 2) {
                            Text("Workout in progress")
                                .font(Typeface.headline)
                                .foregroundStyle(theme.textPrimary.color)
                            Text("\(active.title) · started \(HealthClock.time(active.startedAt))")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(theme.textSecondary.color)
                    }
                    .itemCard()
                }
                .buttonStyle(SoftPress())
            } else {
                SideBySide(alignment: .center) {
                    Text("Empty workout")
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HeaderPill("Start", isProminent: true) { start(nil) }
                }
                .itemCard()
            }

            SideBySide(alignment: .center, spacing: Space.s2) {
                SectionLabel("Routines")
                if !model.routines.isEmpty {
                    HeaderPill("New routine", systemImage: "plus") { editingRoutine = Routine(name: "", exerciseIDs: []) }
                }
            }
            if model.routines.isEmpty {
                EmptyCard(
                    "No routines yet", systemImage: "list.bullet.rectangle"
                ) {
                    HeaderPill("New routine", systemImage: "plus", isProminent: true) { editingRoutine = Routine(name: "", exerciseIDs: []) }
                }
            }
            ForEach(model.routines) { routine in
                routineRow(routine)
            }

            SectionLabel("This week")
            WeekStrip(days: model.activeDaysThisWeek)
                .itemCard()

            if !history.isEmpty {
                SectionLabel("History")
                GlassGroup {
                    ForEach(Array(history.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().overlay(theme.highlight.color) }
                        historyRow(item)
                    }
                }
            }
        }
        .sheet(item: $editingRoutine) { routine in
            RoutineEditor(model: model, routine: routine) { editingRoutine = nil }
        }
        .sheet(item: $viewing) { workout in
            WorkoutSummaryView(model: model, workout: workout, isNew: false) { viewing = nil }
        }
        .confirmsPermanentDelete($pendingDeletion, title: { $0.title }) { deletion in
            Task {
                switch deletion {
                case .routine(let routine): await model.deleteRoutine(routine)
                case .workout(let workout): await model.delete(workout)
                }
            }
        }
    }

    private func start(_ routine: Routine?) {
        Task {
            if await model.startWorkout(routine) != nil { showsWorkout = true }
        }
    }

    private func routineRow(_ routine: Routine) -> some View {
        let theme = Theme.current
        let names = routine.exerciseIDs.map(model.exerciseName).joined(separator: ", ")
        var last = "Not done yet"
        if let date = model.lastDone(routine) { last = "Last done " + date.ago() }
        return HStack(alignment: .center, spacing: Space.s3) {
            Button { editingRoutine = routine } label: {
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(routine.name)
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(names.isEmpty ? "No exercises yet" : names)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(last)
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            HeaderPill("Start") { start(routine) }
                .disabled(model.activeWorkout != nil)
        }
        .itemCard()
        .contextMenu {
            Button("Edit", systemImage: "pencil") { editingRoutine = routine }
            Divider()
            Button("Delete permanently", systemImage: "trash", role: .destructive) { pendingDeletion = .routine(routine) }
        }
    }

    private enum HistoryItem: Identifiable {
        case workout(Workout)
        case activity(ActivityItem)
        var id: String {
            switch self {
            case .workout(let w): w.id.uuidString
            case .activity(let a): "\(a.module.rawValue).\(a.id)"
            }
        }
        var date: Date {
            switch self {
            case .workout(let w): w.startedAt
            case .activity(let a): a.start
            }
        }
    }

    private var history: [HistoryItem] {
        let items = model.finishedWorkouts.prefix(30).map(HistoryItem.workout) + model.activities.prefix(30).map(HistoryItem.activity)
        return Array(items.sorted { $0.date > $1.date }.prefix(30))
    }

    @ViewBuilder
    private func historyRow(_ item: HistoryItem) -> some View {
        let theme = Theme.current
        switch item {
        case .workout(let workout):
            Button { viewing = workout } label: {
                row(
                    icon: "dumbbell", title: workout.title,
                    detail: "\(workout.startedAt.formatted(.dateTime.weekday().month(.abbreviated).day())) · \(HealthClock.minutes(workout.seconds)) · \(model.units.weight(workout.volume))"
                )
            }
            .buttonStyle(SoftPress())
            .contextMenu {
                Button("Delete permanently", systemImage: "trash", role: .destructive) { pendingDeletion = .workout(workout) }
            }
        case .activity(let hike):
            row(
                icon: "figure.hiking", title: hike.title,
                detail: "\(hike.start.formatted(.dateTime.weekday().month(.abbreviated).day())) · \(HealthClock.minutes(hike.seconds)) · from Hiking"
            )
            .foregroundStyle(theme.textPrimary.color)
        }
    }

    private func row(icon: String, title: String, detail: String) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: icon)
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
                .fixedIcon()
                .frame(width: Space.s5)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(title).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer()
        }
        .padding(.vertical, Space.s3)
        .contentShape(Rectangle())
    }
}

/// The week's days, Sunday first in the calendar's own order, with a dot under each day trained.
struct WeekStrip: View {
    let days: Set<Int>

    var body: some View {
        let theme = Theme.current
        let calendar = Calendar.current
        let symbols = calendar.veryShortWeekdaySymbols
        let first = calendar.firstWeekday
        let today = calendar.component(.weekday, from: Date())
        HStack(spacing: Space.s2) {
            ForEach(0..<7, id: \.self) { offset in
                let weekday = (first - 1 + offset) % 7 + 1
                VStack(spacing: Space.s2) {
                    Text(symbols[weekday - 1])
                        .font(Typeface.caption.weight(weekday == today ? .semibold : .regular))
                        .foregroundStyle(weekday == today ? theme.textPrimary.color : theme.textSecondary.color)
                    Circle()
                        .fill(days.contains(weekday) ? theme.accent.color : theme.highlight.color)
                        .frame(width: Space.s3, height: Space.s3)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(days.count) training days this week")
    }
}
