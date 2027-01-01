import SwiftUI
import TotalityCore
import TotalityUI

/// Picks exercises from the built-in list (free-exercise-db) and the person's own, by name and muscle.
struct ExercisePicker: View {
    @Bindable var model: HealthModel
    let multiple: Bool
    let onDone: ([String]) -> Void

    @State private var query = ""
    @State private var muscle: Exercise.Muscle?
    @State private var picked: [String] = []
    @State private var making = false
    @State private var teaching: Exercise?

    private enum Filter: Hashable {
        case all
        case muscle(Exercise.Muscle)
    }

    var body: some View {
        let theme = Theme.current
        let matches = ExerciseCatalog.search(query, in: model.exercises, muscle: muscle)
        // With nothing typed, the ones people mean come first.
        let done = Dictionary(model.contents.workouts.flatMap(\.entries).map { ($0.exerciseID, 1) }, uniquingKeysWith: +)
        let found = Array((query.isEmpty ? ExerciseCatalog.commonFirst(matches, done: done) : matches).prefix(120))
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    SearchBox("Search \(model.exercises.count) exercises", text: $query)
                    FilterPills([Filter.all] + Exercise.Muscle.allCases.map(Filter.muscle), selection: Binding(
                        get: { muscle.map(Filter.muscle) ?? .all },
                        set: { if case .muscle(let m) = $0 { muscle = m } else { muscle = nil } }
                    )) { filter in
                        if case .muscle(let m) = filter { return m.name }
                        return "All"
                    }
                    if found.isEmpty {
                        HealthNote("No exercise by that name")
                    } else {
                        GlassGroup {
                            ForEach(Array(found.enumerated()), id: \.element.id) { index, exercise in
                                if index > 0 { Divider().overlay(theme.highlight.color) }
                                HStack(spacing: Space.s2) {
                                    Button { tap(exercise.id) } label: { row(exercise) }
                                        .buttonStyle(SoftPress())
                                    if !exercise.steps.isEmpty {
                                        Button { teaching = exercise } label: {
                                            Image(systemName: "info.circle")
                                                .font(Typeface.body)
                                                .foregroundStyle(theme.textSecondary.color)
                                                .touchTarget()
                                        }
                                        .buttonStyle(SoftPress())
                                        .accessibilityLabel("How to do \(exercise.shortName)")
                                    }
                                }
                            }
                        }
                    }
                    HealthNote("Exercises from free-exercise-db (public domain).")
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(multiple && !picked.isEmpty ? "\(picked.count) picked" : "Exercises", close: "Cancel", onClose: { onDone([]) }) {
                HeaderButton("New exercise", systemImage: "plus") { making = true }
                if multiple, !picked.isEmpty {
                    HeaderPill("Add", isProminent: true) { onDone(picked) }
                }
            }
            .sheet(item: $teaching) { exercise in
                ExerciseHowToSheet(exercise: exercise) { teaching = nil }
            }
            .sheet(isPresented: $making) {
                CustomExerciseSheet(model: model) { exercise in
                    making = false
                    if let exercise { tap(exercise.id) }
                }
            }
        }
        .fullSheet()
    }

    private func tap(_ id: String) {
        guard multiple else {
            onDone([id])
            return
        }
        if let index = picked.firstIndex(of: id) { picked.remove(at: index) } else { picked.append(id) }
    }

    private func row(_ exercise: Exercise) -> some View {
        let theme = Theme.current
        let isPicked = picked.contains(exercise.id)
        return HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(exercise.shortName)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.leading)
                HStack(spacing: Space.s2) {
                    MuscleDot(muscle: exercise.muscle)
                    Text("\(exercise.muscle.name) · \(exercise.equipment.name)\(exercise.isCustom ? " · yours" : "")")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer()
            if multiple {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isPicked ? theme.accent.color : theme.textTertiary.color)
            }
        }
        .padding(.vertical, Space.s3)
        .contentShape(Rectangle())
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

struct CustomExerciseSheet: View {
    @Bindable var model: HealthModel
    let onDone: (Exercise?) -> Void
    @State private var name = ""
    @State private var muscle = Exercise.Muscle.chest
    @State private var equipment = Exercise.Equipment.barbell

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    TextField("", text: $name, prompt: placeholder("Name, such as Landmine press"))
                        .font(Typeface.body)
                        .raisedField()
                    SectionLabel("Main muscle")
                    FilterPills(Exercise.Muscle.allCases, selection: $muscle) { $0.name }
                    SectionLabel("Equipment")
                    FilterPills(Exercise.Equipment.allCases, selection: $equipment) { $0.name }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("New exercise", close: "Cancel", onClose: { onDone(nil) }) {
                HeaderPill("Save", isProminent: true) {
                    Task { onDone(await model.addExercise(name: name, muscle: muscle, equipment: equipment)) }
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

/// Makes or changes a routine: a name and its exercises in order.
struct RoutineEditor: View {
    @Bindable var model: HealthModel
    @State var routine: Routine
    let onDone: () -> Void
    @State private var picking = false
    @State private var confirmsDeletion = false

    var body: some View {
        let theme = Theme.current
        let isNew = !model.routines.contains { $0.id == routine.id }
        NavigationStack {
            List {
                TextField("", text: $routine.name, prompt: placeholder("Name, such as Upper A"))
                    .font(Typeface.body)
                    .raisedField()
                    .bareListRow()
                ListHeading("Exercises")
                ForEach(Array(routine.exerciseIDs.enumerated()), id: \.element) { index, id in
                    Text(model.exerciseName(id))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .glassGroupRow(GlassGroupPosition(index: index, count: routine.exerciseIDs.count))
                }
                .onDelete { routine.exerciseIDs.remove(atOffsets: $0) }
                .onMove { routine.exerciseIDs.move(fromOffsets: $0, toOffset: $1) }
                HeaderPill("Add exercises", systemImage: "plus") { picking = true }
                    .bareListRow()
                if !isNew {
                    HeaderPill("Delete permanently", expands: true, isDestructive: true) { confirmsDeletion = true }
                        .bareListRow()
                }
            }
            .contentMargins(.top, Space.s3, for: .scrollContent)
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Backdrop())
            #if os(iOS)
            .environment(\.editMode, .constant(.active))
            #endif
            .sheetHeader(isNew ? "New routine" : "Routine", close: "Cancel", onClose: onDone) {
                HeaderPill("Save", isProminent: true) {
                    Task {
                        routine.name = routine.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        await model.saveRoutine(routine)
                        onDone()
                    }
                }
                .disabled(routine.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .confirmsPermanentDelete("Delete the routine “\(routine.name)”?", isPresented: $confirmsDeletion) {
                Task {
                    await model.deleteRoutine(routine)
                    onDone()
                }
            }
            .sheet(isPresented: $picking) {
                ExercisePicker(model: model, multiple: true) { ids in
                    picking = false
                    routine.exerciseIDs += ids.filter { !routine.exerciseIDs.contains($0) }
                }
            }
        }
        .fullSheet()
    }
}
