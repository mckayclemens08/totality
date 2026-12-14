import SwiftUI
import TotalityCore
import TotalityUI

/// A finished workout (mockup screen 5c): time, total lifted and sets, personal records, then each
/// exercise's best set. Share sends only this summary, and only after the person presses Post or Send.
struct WorkoutSummaryView: View {
    @Bindable var model: HealthModel
    let workout: Workout
    let isNew: Bool
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        let records = model.records(in: workout)
        let units = model.units
        VStack(spacing: 0) {
            HStack {
                Spacer()
                HeaderMenu("Share", systemImage: "square.and.arrow.up") {
                    Button("Share to Social", systemImage: "square.and.arrow.up") { model.shareToSocial(workout); onDone() }
                    Button("Send in Messages", systemImage: "paperplane") { model.sendInMessages(workout); onDone() }
                }
                HeaderPill("Done", isProminent: true, action: onDone)
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s3)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        if isNew {
                            Text("WORKOUT DONE")
                                .font(Typeface.tileLabel)
                                .tracking(Typeface.tileLabelTracking)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        Text(workout.title)
                            .font(Typeface.screenTitle)
                            .foregroundStyle(theme.textPrimary.color)
                        Text(when)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    HStack(spacing: Space.s3) {
                        HealthFigure(value: HealthClock.minutes(workout.seconds), label: "time")
                        HealthFigure(value: units.massValue(workout.volume).formatted(.number.precision(.fractionLength(0))), label: "\(units.mass.symbol) lifted")
                        HealthFigure(value: "\(workout.doneSetCount)", label: workout.doneSetCount == 1 ? "set" : "sets")
                    }
                    .itemCard()
                    if !records.isEmpty {
                        HealthSectionLabel("Personal records")
                        GlassGroup {
                            ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                                if index > 0 { Divider().overlay(theme.highlight.color) }
                                line(
                                    model.exerciseName(record.exerciseID),
                                    detail: record.kind == .heaviest
                                        ? "\(model.setText(record.set)) · heaviest yet"
                                        : "Est. one-rep max \(units.weight(record.set.estimatedMax)), up \(units.weight(record.set.estimatedMax - (record.previous ?? 0)))",
                                    icon: "trophy"
                                )
                            }
                        }
                    }
                    HealthSectionLabel("Exercises")
                    GlassGroup {
                        ForEach(Array(workout.entries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { Divider().overlay(theme.highlight.color) }
                            line(model.exerciseName(entry.exerciseID), detail: exerciseDetail(entry), icon: nil)
                        }
                    }
                    if workout.savedToHealth {
                        HealthNote("Saved to Apple Health as a strength workout.")
                    }
                }
                .padding(Space.s4)
            }
        }
        .background(Backdrop())
    }

    private var when: String {
        let day = workout.startedAt.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        guard let end = workout.endedAt else { return day }
        return "\(day) · \(HealthClock.time(workout.startedAt)) – \(HealthClock.time(end))"
    }

    private func exerciseDetail(_ entry: WorkoutEntry) -> String {
        let sets = entry.doneSets
        if sets.allSatisfy({ $0.kilograms == 0 }) {
            return "\(sets.count) \(sets.count == 1 ? "set" : "sets") · " + sets.map { "\($0.reps)" }.joined(separator: ", ")
        }
        return "\(sets.count) \(sets.count == 1 ? "set" : "sets") · best " + (entry.bestSet.map(model.setText) ?? "–")
    }

    private func line(_ title: String, detail: String, icon: String?) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            if let icon {
                Image(systemName: icon).foregroundStyle(theme.textSecondary.color).frame(width: Space.s5)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer()
        }
        .padding(.vertical, Space.s3)
    }
}
