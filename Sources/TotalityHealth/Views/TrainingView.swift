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
                HeaderPill("Start a workout", isProminent: true, expands: true) { start(nil) }
            }

            if model.routines.isEmpty {
                EmptyCard(
                    "No routines yet", systemImage: "list.bullet.rectangle"
                ) {
                    HeaderPill("New routine", systemImage: "plus", isProminent: true) { editingRoutine = Routine(name: "", exerciseIDs: []) }
                }
            } else {
                GlassGroup {
                    ForEach(Array(model.routines.enumerated()), id: \.element.id) { index, routine in
                        if index > 0 { Divider().overlay(theme.highlight.color) }
                        routineRow(routine, color: Self.colors(theme)[index % Self.colors(theme).count])
                    }
                }
                HeaderPill("New routine", systemImage: "plus") { editingRoutine = Routine(name: "", exerciseIDs: []) }
            }

            if !history.isEmpty {
                SectionLabel("History")
                GlassGroup {
                    ForEach(Array(history.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().overlay(theme.highlight.color) }
                        historyRow(item)
                    }
                }
            }

            SectionLabel("This week")
            WeekStrip(days: model.activeDaysThisWeek)
                .itemCard()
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

    private static func colors(_ theme: Theme) -> [ColorToken] {
        [theme.teal, theme.clay, theme.plum, theme.gold, theme.blue]
    }

    /// The row starts the routine; its arrow opens it to change.
    private func routineRow(_ routine: Routine, color: ColorToken) -> some View {
        let theme = Theme.current
        let count = routine.exerciseIDs.count
        var detail = count == 1 ? "1 exercise" : "\(count) exercises"
        if let date = model.lastDone(routine) { detail += " · last " + date.ago() }
        return HStack(spacing: Space.s2) {
            Button {
                if model.activeWorkout == nil { start(routine) } else { showsWorkout = true }
            } label: {
                row(icon: "dumbbell", color: color, title: routine.name, detail: detail)
            }
            .buttonStyle(SoftPress())
            .accessibilityHint(model.activeWorkout == nil ? "Starts this routine" : "Opens the workout in progress")
            Button { editingRoutine = routine } label: {
                Image(systemName: "chevron.right")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .touchTarget()
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel("Edit \(routine.name)")
        }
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
        let day = item.date.formatted(.dateTime.month(.abbreviated).day())
        switch item {
        case .workout(let workout):
            Button { viewing = workout } label: {
                HStack(spacing: Space.s2) {
                    row(
                        icon: "dumbbell", color: theme.teal, title: workout.title,
                        detail: "\(day) · \(HealthClock.minutes(workout.seconds)) · \(model.units.weight(workout.volume))"
                    )
                    Image(systemName: "chevron.right").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                }
            }
            .buttonStyle(SoftPress())
            .contextMenu {
                Button("Delete permanently", systemImage: "trash", role: .destructive) { pendingDeletion = .workout(workout) }
            }
        case .activity(let hike):
            row(icon: "figure.hiking", color: theme.pine, title: hike.title, detail: "\(day) · \(model.activityDetail(hike))")
        }
    }

    private func row(icon: String, color: ColorToken, title: String, detail: String) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            TileIconSquare(icon, color: color.color, size: Metric.headerButton)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            .multilineTextAlignment(.leading)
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
