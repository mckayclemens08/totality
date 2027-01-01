import SwiftUI
import TotalityCore
import TotalityUI

/// The workout in progress (mockup screen 5b). Each set shows last time's weight × reps; ticking a set
/// starts the rest timer at the foot. Every change is kept as it's made, so closing the app loses nothing.
struct ActiveWorkoutView: View {
    @Bindable var model: HealthModel
    let onClose: () -> Void

    @State private var draft: Workout?
    @State private var picking = false
    @State private var finished: Workout?
    @State private var confirmsDiscard = false
    /// The exercise opened by hand; otherwise the first with a set still to do.
    @State private var opened: UUID?
    @State private var teaching: Exercise?
    /// What was just taken out, and how to put it back where it was.
    @State private var removed: Removed?

    private struct Removed: Identifiable {
        let id = UUID()
        let text: String
        let until = Date().addingTimeInterval(NoticeDuration.undo)
        let putBack: (inout Workout) -> Void
    }

    var body: some View {
        Group {
            if let finished {
                WorkoutSummaryView(model: model, workout: finished, isNew: true, onDone: onClose)
            } else if let draft {
                content(draft)
            } else {
                Color.clear.onAppear { if model.activeWorkout == nil { onClose() } }
            }
        }
        .background(Backdrop())
        .onAppear { draft = model.activeWorkout }
        // Every change is saved as it's made.
        .onChange(of: draft) { save() }
        .fullSheet()
    }

    private func current(_ workout: Workout) -> WorkoutEntry? {
        workout.entries.first { $0.id == opened }
            ?? workout.entries.first { $0.sets.contains { !$0.isDone } }
            ?? workout.entries.last
    }

    private func content(_ workout: Workout) -> some View {
        let theme = Theme.current
        let shown = current(workout)
        let split = workout.entries.firstIndex { $0.id == shown?.id } ?? 0
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: Space.s3) {
                HeaderButton("Back", systemImage: "chevron.left") { save(); onClose() }
                VStack(spacing: Space.s1 / 2) {
                    TextField("Workout", text: Binding(get: { draft?.title ?? "" }, set: { draft?.title = $0 }), prompt: .prompt("Workout"))
                        .font(Typeface.headline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(theme.textPrimary.color)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let time = HealthClock.minutes(context.date.timeIntervalSince(workout.startedAt))
                        Text(workout.volume > 0 ? "\(time) · \(model.units.weight(workout.volume))" : time)
                            .font(Typeface.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .frame(maxWidth: .infinity)
                HeaderButton("Add exercise", systemImage: "plus") { picking = true }
                HeaderMenu("More", systemImage: "ellipsis") {
                    if let shown {
                        Button("Remove \(model.exerciseName(shown.exerciseID))", systemImage: "minus.circle", role: .destructive) { remove(shown) }
                    }
                    Button("Discard workout", systemImage: "trash", role: .destructive) { confirmsDiscard = true }
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            .padding(.bottom, Space.s3)

            if model.restEnds != nil { RestBar(model: model) }

            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let shown {
                        collapsed(Array(workout.entries.prefix(split)))
                        entryCard(shown, startedAt: workout.startedAt)
                        collapsed(Array(workout.entries.dropFirst(split + 1)))
                    } else {
                        EmptyCard("No exercises yet", systemImage: "dumbbell") {
                            HeaderPill("Add exercise", systemImage: "plus", isProminent: true) { picking = true }
                        }
                    }
                }
                .padding(Space.s4)
                .padding(.bottom, Space.s8)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: Space.s2) {
                    if let removed {
                        UndoBar(removed.text, until: removed.until) {
                            if var workout = draft {
                                removed.putBack(&workout)
                                draft = workout
                            }
                            self.removed = nil
                        }
                    }
                    HeaderPill("Finish", isProminent: true, expands: true) { finish() }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s2)
            }
            .task(id: removed?.id) {
                guard let until = removed?.until else { return }
                try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
                if !Task.isCancelled { removed = nil }
            }
        }
        .sheet(isPresented: $picking) {
            ExercisePicker(model: model, multiple: true) { ids in
                picking = false
                let added = ids.map { model.entry(for: $0, at: workout.startedAt) }
                draft?.entries.append(contentsOf: added)
                if let first = added.first { opened = first.id }
            }
        }
        .sheet(item: $teaching) { exercise in
            ExerciseHowToSheet(exercise: exercise) { teaching = nil }
        }
        .confirmationDialog("Discard this workout?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard workout", role: .destructive) {
                Task {
                    await model.discardWorkout()
                    onClose()
                }
            }
        } message: {
            Text("Its sets won't be kept.")
        }
    }

    /// The exercises not open, as short rows in one card.
    @ViewBuilder
    private func collapsed(_ entries: [WorkoutEntry]) -> some View {
        let theme = Theme.current
        if !entries.isEmpty {
            GlassGroup {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Divider().overlay(theme.highlight.color) }
                    Button { opened = entry.id } label: {
                        VStack(alignment: .leading, spacing: Space.s1 / 2) {
                            Text(model.exerciseName(entry.exerciseID))
                                .font(Typeface.headline)
                                .foregroundStyle(theme.textPrimary.color)
                            Text("\(entry.sets.count) \(entry.sets.count == 1 ? "set" : "sets")")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, Space.s3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .contextMenu {
                        Button("Remove exercise", systemImage: "trash", role: .destructive) { remove(entry) }
                    }
                    if !entry.sets.isEmpty, entry.sets.allSatisfy(\.isDone) {
                        addSet(to: entry) { opened = entry.id }
                            .padding(.bottom, Space.s3)
                    }
                }
            }
        }
    }

    private func addSet(to entry: WorkoutEntry, then: @escaping () -> Void = {}) -> some View {
        Button {
            guard let e = draft?.entries.firstIndex(where: { $0.id == entry.id }) else { return }
            let last = draft?.entries[e].sets.last
            draft?.entries[e].sets.append(WorkoutSet(kilograms: last?.kilograms ?? 0, reps: last?.reps ?? 0))
            then()
        } label: {
            Label("Add set", systemImage: "plus").font(Typeface.callout)
        }
        .buttonStyle(TextPress())
        .foregroundStyle(Theme.current.textPrimary.color)
    }

    private func remove(_ entry: WorkoutEntry) {
        guard let index = draft?.entries.firstIndex(where: { $0.id == entry.id }),
              let taken = draft?.entries.remove(at: index) else { return }
        removed = Removed(text: "Removed \(model.exerciseName(taken.exerciseID))") { workout in
            workout.entries.insert(taken, at: min(index, workout.entries.count))
        }
    }

    private func entryCard(_ entry: WorkoutEntry, startedAt: Date) -> some View {
        let theme = Theme.current
        let previous = model.previousSets(for: entry.exerciseID, before: startedAt)
        let exercise = model.exercise(entry.exerciseID)
        let addsWeight = exercise?.equipment.addsWeight ?? true
        return VStack(alignment: .leading, spacing: Space.s3) {
            SideBySide(alignment: .center, spacing: Space.s2) {
                Text(model.exerciseName(entry.exerciseID))
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let exercise, !exercise.steps.isEmpty {
                    HeaderPill("How to") { teaching = exercise }
                }
            }
            ForEach(Array(entry.sets.enumerated()), id: \.element.id) { index, set in
                Divider().overlay(theme.highlight.color)
                setRow(entry: entry, set: set, number: index + 1, previous: previous.indices.contains(index) ? previous[index] : nil, addsWeight: addsWeight)
            }
            addSet(to: entry)
        }
        .itemCard()
    }

    private func setRow(entry: WorkoutEntry, set: WorkoutSet, number: Int, previous: WorkoutSet?, addsWeight: Bool) -> some View {
        let theme = Theme.current
        let units = model.units
        let ink = set.isDone ? theme.textPrimary.color : theme.textSecondary.color
        let fields = HStack(spacing: Space.s1) {
            SetValueField(
                prompt: "0", label: "Weight, set \(number)", value: set.kilograms > 0 ? FoodText.number(units.massValue(set.kilograms)) : "", ink: ink
            ) { text in update(entry.id, set.id) { $0.kilograms = units.kilograms(from: HealthNumbers.parse(text) ?? 0) } }
            Text("\(addsWeight ? "" : "+")\(units.mass.symbol) ×").font(Typeface.body).foregroundStyle(ink)
            SetValueField(
                prompt: "reps", label: "Reps, set \(number)", value: set.reps > 0 ? "\(set.reps)" : "", ink: ink, decimals: false
            ) { text in update(entry.id, set.id) { $0.reps = Int(text.filter(\.isNumber).prefix(4)) ?? 0 } }
        }
        let done = Button {
                update(entry.id, set.id) { $0.isDone.toggle() }
                if let done = draft?.entries.first(where: { $0.id == entry.id })?.sets.first(where: { $0.id == set.id })?.isDone, done {
                    // Stay here until its sets are all done, then move to the next with one to do.
                    let left = draft?.entries.first { $0.id == entry.id }?.sets.contains { !$0.isDone } ?? false
                    opened = left ? entry.id : nil
                    model.startRest()
                }
            } label: {
                Image(systemName: set.isDone ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.title)
                    .foregroundStyle(set.isDone ? theme.teal.color : theme.textTertiary.color)
                    .fixedIcon()
                    .frame(width: Space.s6, height: Space.s6)
                    .touchTarget(gap: Space.s2)
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel(set.isDone ? "Set \(number) done" : "Mark set \(number) done")
        return HStack(spacing: Space.s3) {
            Text("\(number)")
                .font(Typeface.callout)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
                .frame(minWidth: Space.s4, alignment: .leading)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                fields
                if let previous {
                    Text("Last time \(model.setText(previous))").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            done
        }
        .contextMenu {
            Button("Remove set", systemImage: "minus.circle", role: .destructive) {
                guard let e = draft?.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                guard let s = draft?.entries[e].sets.firstIndex(where: { $0.id == set.id }),
                      let taken = draft?.entries[e].sets.remove(at: s) else { return }
                removed = Removed(text: "Removed set \(number)") { workout in
                    guard let e = workout.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                    workout.entries[e].sets.insert(taken, at: min(s, workout.entries[e].sets.count))
                }
            }
        }
    }

    private func update(_ entryID: UUID, _ setID: UUID, _ change: (inout WorkoutSet) -> Void) {
        guard let e = draft?.entries.firstIndex(where: { $0.id == entryID }),
              let s = draft?.entries[e].sets.firstIndex(where: { $0.id == setID }) else { return }
        change(&draft!.entries[e].sets[s])
    }

    private func save() {
        guard let draft, finished == nil else { return }
        model.keepActive(draft)
    }

    private func finish() {
        guard let draft else { return }
        // Nothing ticked means finishing would throw it away, so that's asked first.
        guard draft.doneSetCount > 0 else {
            confirmsDiscard = true
            return
        }
        Task {
            await model.keepActive(draft).value
            if let done = await model.finishWorkout() {
                withMotion(Motion.snappy) { finished = done }
            } else {
                onClose()
            }
        }
    }
}

/// A set's weight or reps, typed in place in its row. It keeps what's being typed, so "82." isn't undone.
private struct SetValueField: View {
    let prompt: String
    let label: String
    let value: String
    let ink: Color
    var decimals = true
    let onType: (String) -> Void
    @State private var text = ""

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.current.textTertiary.color))
            .font(Typeface.body.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(ink)
            #if os(iOS)
            .keyboardType(decimals ? .decimalPad : .numberPad)
            #endif
            .textFieldStyle(.plain)
            .fixedSize()
            .frame(minWidth: Space.s5, minHeight: Space.s6)
            .accessibilityLabel(label)
            .onAppear { text = value }
            .onChange(of: value) { if HealthNumbers.parse(text) != HealthNumbers.parse(value) { text = value } }
            .onChange(of: text) { if HealthNumbers.parse(text) != HealthNumbers.parse(value) { onType(text) } }
    }
}

/// The rest timer above the workout's exercises.
struct RestBar: View {
    @Bindable var model: HealthModel

    var body: some View {
        let theme = Theme.current
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = (model.restEnds ?? context.date).timeIntervalSince(context.date)
            VStack(alignment: .leading, spacing: Space.s3) {
                SideBySide(alignment: .center, spacing: Space.s3) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Rest")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        Text(HealthClock.running(left))
                            .font(Typeface.number)
                            .monospacedDigit()
                            .foregroundStyle(theme.textPrimary.color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if model.restRings {
                        Text("Buzzes at the end, locked too")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .multilineTextAlignment(.trailing)
                    }
                }
                HStack(spacing: Space.s2) {
                    HeaderPill("−15 s", expands: true) { model.adjustRest(by: -15) }
                    HeaderPill("+15 s", expands: true) { model.adjustRest(by: 15) }
                    HeaderPill("Skip", expands: true) { model.skipRest() }
                }
            }
            .itemCard()
            .padding(.horizontal, Space.s4)
            .onChange(of: left <= 0, initial: true) { _, over in if over, model.restEnds != nil { model.restRanOut() } }
        }
        .accessibilityElement(children: .contain)
    }
}
