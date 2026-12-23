import SwiftUI
import TotalityCore
import TotalityUI

/// The workout in progress (mockup screen 5b). Each set shows last time's weight × reps; ticking a set
/// starts the rest timer at the foot. Every change is kept as it's made, so closing the app loses nothing.
struct ActiveWorkoutView: View {
    @Bindable var model: HealthModel
    let onClose: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: Workout?
    @State private var picking = false
    @State private var finished: Workout?
    @State private var confirmsDiscard = false
    /// What was just taken out, and how to put it back where it was.
    @State private var removed: Removed?

    private struct Removed: Identifiable {
        let id = UUID()
        let text: String
        let until = Date().addingTimeInterval(5)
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
        .task(id: draft) {
            // Typing is kept once it pauses.
            guard let draft, draft != model.activeWorkout else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await model.updateActive(draft)
        }
    }

    private func content(_ workout: Workout) -> some View {
        let theme = Theme.current
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: Space.s3) {
                HeaderButton("Close", systemImage: "xmark") { save(); onClose() }
                VStack(spacing: Space.s1 / 2) {
                    TextField("Workout", text: Binding(get: { draft?.title ?? "" }, set: { draft?.title = $0 }), prompt: .prompt("Workout"))
                        .font(Typeface.headline)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(theme.textPrimary.color)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("\(HealthClock.running(context.date.timeIntervalSince(workout.startedAt))) · \(model.units.weight(workout.volume))")
                            .font(Typeface.caption)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                .frame(maxWidth: .infinity)
                HeaderPill("Finish", isProminent: true) { finish() }
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            .padding(.bottom, Space.s3)

            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    ForEach(workout.entries) { entry in
                        entryCard(entry, startedAt: workout.startedAt)
                    }
                    if workout.entries.isEmpty {
                        EmptyCard("No exercises yet", systemImage: "dumbbell")
                    }
                    HeaderPill("Add exercise", systemImage: "plus", expands: true) { picking = true }
                    HeaderPill("Discard workout", systemImage: "trash", expands: true, isDestructive: true) { confirmsDiscard = true }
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
                                save()
                            }
                            self.removed = nil
                        }
                        .padding(.horizontal, Space.s4)
                        .padding(.bottom, model.restEnds == nil ? Space.s2 : 0)
                    }
                    if model.restEnds != nil { RestBar(model: model) }
                }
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
                for id in ids { draft?.entries.append(model.entry(for: id, at: workout.startedAt)) }
                save()
            }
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

    private func entryCard(_ entry: WorkoutEntry, startedAt: Date) -> some View {
        let theme = Theme.current
        let previous = model.previousSets(for: entry.exerciseID, before: startedAt)
        let exercise = model.exercise(entry.exerciseID)
        let addsWeight = exercise?.equipment.addsWeight ?? true
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                Text(model.exerciseName(entry.exerciseID))
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
                Menu {
                    Button("Remove exercise", systemImage: "trash", role: .destructive) {
                        guard let index = draft?.entries.firstIndex(where: { $0.id == entry.id }),
                              let taken = draft?.entries.remove(at: index) else { return }
                        removed = Removed(text: "Removed \(model.exerciseName(taken.exerciseID))") { workout in
                            workout.entries.insert(taken, at: min(index, workout.entries.count))
                        }
                        save()
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedIcon()
                        .frame(width: Space.s6, height: Space.s6)
                        .touchTarget()
                }
                .accessibilityLabel("More for \(model.exerciseName(entry.exerciseID))")
            }
            // The columns don't fit at the largest text sizes, where each set names its own numbers.
            if !typeSize.isAccessibilitySize {
                HStack(spacing: Space.s2) {
                    Text("Set").frame(width: Space.s5, alignment: .leading)
                    Text("Previous").frame(maxWidth: .infinity, alignment: .leading)
                    Text(addsWeight ? model.units.mass.symbol : "+\(model.units.mass.symbol)").frame(width: HealthNumberField.wide)
                    Text("Reps").frame(width: HealthNumberField.narrow)
                    Color.clear.frame(width: Space.s6)
                }
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
            }
            ForEach(Array(entry.sets.enumerated()), id: \.element.id) { index, set in
                setRow(entry: entry, set: set, number: index + 1, previous: previous.indices.contains(index) ? previous[index] : nil)
            }
            Button {
                guard let e = draft?.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                let last = draft?.entries[e].sets.last
                draft?.entries[e].sets.append(WorkoutSet(kilograms: last?.kilograms ?? 0, reps: last?.reps ?? 0))
                save()
            } label: {
                Label("Add set", systemImage: "plus").font(Typeface.callout)
            }
            .buttonStyle(TextPress())
            .foregroundStyle(theme.textPrimary.color)
        }
        .itemCard()
    }

    private func setRow(entry: WorkoutEntry, set: WorkoutSet, number: Int, previous: WorkoutSet?) -> some View {
        let theme = Theme.current
        let units = model.units
        let fields = Group {
            HealthNumberField(prompt: units.mass.symbol, text: Binding(
                get: { set.kilograms > 0 ? FoodText.number(units.massValue(set.kilograms)) : "" },
                set: { text in update(entry.id, set.id) { $0.kilograms = units.kilograms(from: HealthNumbers.parse(text) ?? 0) } }
            ))
            HealthNumberField(prompt: "reps", text: Binding(
                get: { set.reps > 0 ? "\(set.reps)" : "" },
                set: { text in update(entry.id, set.id) { $0.reps = Int(text.filter(\.isNumber).prefix(4)) ?? 0 } }
            ), decimals: false, width: HealthNumberField.narrow)
        }
        let done = Button {
                update(entry.id, set.id) { $0.isDone.toggle() }
                if let done = draft?.entries.first(where: { $0.id == entry.id })?.sets.first(where: { $0.id == set.id })?.isDone, done {
                    model.startRest()
                }
                save()
            } label: {
                Image(systemName: set.isDone ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.title)
                    .foregroundStyle(set.isDone ? theme.accent.color : theme.textTertiary.color)
                    .fixedIcon()
                    .frame(width: Space.s6, height: Space.s6)
                    .touchTarget(gap: Space.s2)
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel(set.isDone ? "Set \(number) done" : "Mark set \(number) done")
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(spacing: Space.s2) {
                        Text("Set \(number)").font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: Space.s2)
                        done
                    }
                    if let previous {
                        Text("Last time \(model.setText(previous))").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                    HStack(spacing: Space.s2) { fields }
                }
            } else {
                HStack(spacing: Space.s2) {
                    Text("\(number)")
                        .font(Typeface.callout)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(width: Space.s5, alignment: .leading)
                    Text(previous.map(model.setText) ?? "–")
                        .font(Typeface.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    fields
                    done
                }
            }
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
                save()
            }
        }
    }

    private func update(_ entryID: UUID, _ setID: UUID, _ change: (inout WorkoutSet) -> Void) {
        guard let e = draft?.entries.firstIndex(where: { $0.id == entryID }),
              let s = draft?.entries[e].sets.firstIndex(where: { $0.id == setID }) else { return }
        change(&draft!.entries[e].sets[s])
    }

    private func save() {
        guard let draft else { return }
        Task { await model.updateActive(draft) }
    }

    private func finish() {
        guard let draft else { return }
        Task {
            await model.updateActive(draft)
            if let done = await model.finishWorkout() {
                withMotion(Motion.snappy) { finished = done }
            } else {
                onClose()
            }
        }
    }
}

/// The rest timer at the foot of the workout.
struct RestBar: View {
    @Bindable var model: HealthModel

    var body: some View {
        let theme = Theme.current
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = (model.restEnds ?? context.date).timeIntervalSince(context.date)
            HStack(spacing: Space.s3) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(HealthClock.running(left))
                        .font(Typeface.statNumber)
                        .monospacedDigit()
                        .foregroundStyle(theme.textPrimary.color)
                    Text("Rest")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer()
                HeaderPill("−15 s") { model.adjustRest(by: -15) }
                HeaderPill("+15 s") { model.adjustRest(by: 15) }
                HeaderPill("Skip", isProminent: true) { model.skipRest() }
            }
            .padding(Space.s4)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s2)
            .onChange(of: left <= 0) { _, over in if over { model.skipRest() } }
        }
        .accessibilityElement(children: .contain)
    }
}
