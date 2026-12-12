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

    private enum Filter: Hashable {
        case all
        case muscle(Exercise.Muscle)
    }

    var body: some View {
        let theme = Theme.current
        let found = Array(ExerciseCatalog.search(query, in: model.exercises, muscle: muscle).prefix(120))
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    SearchBox("Search exercises", text: $query)
                    FilterPills([Filter.all] + Exercise.Muscle.allCases.map(Filter.muscle), selection: Binding(
                        get: { muscle.map(Filter.muscle) ?? .all },
                        set: { if case .muscle(let m) = $0 { muscle = m } else { muscle = nil } }
                    )) { filter in
                        if case .muscle(let m) = filter { return m.name }
                        return "All"
                    }
                    .padding(.horizontal, -Space.s2)
                    if found.isEmpty {
                        HealthNote("No exercise by that name. You can make it yourself.")
                    } else {
                        GlassGroup {
                            ForEach(Array(found.enumerated()), id: \.element.id) { index, exercise in
                                if index > 0 { Divider().overlay(theme.highlight.color) }
                                Button { tap(exercise.id) } label: { row(exercise) }
                                    .buttonStyle(SoftPress())
                            }
                        }
                    }
                    HeaderPill("Make your own exercise", systemImage: "plus") { making = true }
                    HealthNote("Exercises from free-exercise-db (public domain), plus any you make.")
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle(multiple && !picked.isEmpty ? "\(picked.count) picked" : "Add exercise")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onDone([]) } }
                if multiple {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") { onDone(picked) }.disabled(picked.isEmpty)
                    }
                }
            }
            .sheet(isPresented: $making) {
                CustomExerciseSheet(model: model) { exercise in
                    making = false
                    if let exercise { tap(exercise.id) }
                }
            }
        }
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
            VStack(alignment: .leading, spacing: 2) {
                Text(exercise.name)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.leading)
                Text("\(exercise.muscle.name) · \(exercise.equipment.name)\(exercise.isCustom ? " · yours" : "")")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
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
                    HealthSectionLabel("Main muscle")
                    FilterPills(Exercise.Muscle.allCases, selection: $muscle) { $0.name }
                        .padding(.horizontal, -Space.s2)
                    HealthSectionLabel("Equipment")
                    FilterPills(Exercise.Equipment.allCases, selection: $equipment) { $0.name }
                        .padding(.horizontal, -Space.s2)
                    HeaderPill("Save exercise", isProminent: true, expands: true) {
                        Task { onDone(await model.addExercise(name: name, muscle: muscle, equipment: equipment)) }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle("Your own exercise")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onDone(nil) } } }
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
                Section {
                    TextField("", text: $routine.name, prompt: placeholder("Name, such as Upper A"))
                        .font(Typeface.body)
                }
                Section("Exercises") {
                    ForEach(routine.exerciseIDs, id: \.self) { id in
                        Text(model.exerciseName(id)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                    }
                    .onDelete { routine.exerciseIDs.remove(atOffsets: $0) }
                    .onMove { routine.exerciseIDs.move(fromOffsets: $0, toOffset: $1) }
                    Button { picking = true } label: { Label("Add exercises", systemImage: "plus") }
                }
                if !isNew {
                    Section {
                        Button("Delete permanently", role: .destructive) { confirmsDeletion = true }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Backdrop())
            .navigationTitle(isNew ? "New routine" : "Routine")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.editMode, .constant(.active))
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            routine.name = routine.name.trimmingCharacters(in: .whitespacesAndNewlines)
                            await model.saveRoutine(routine)
                            onDone()
                        }
                    }
                    .disabled(routine.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog(
                "Delete the routine “\(routine.name)”?",
                isPresented: $confirmsDeletion,
                titleVisibility: .visible
            ) {
                Button("Delete permanently", role: .destructive) {
                    Task {
                        await model.deleteRoutine(routine)
                        onDone()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $picking) {
                ExercisePicker(model: model, multiple: true) { ids in
                    picking = false
                    routine.exerciseIDs += ids.filter { !routine.exerciseIDs.contains($0) }
                }
            }
        }
    }
}
