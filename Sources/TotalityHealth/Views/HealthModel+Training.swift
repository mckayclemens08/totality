import Foundation
import TotalityCore

/// Lifting (issue 304, screens 5a to 5c), and hikes from Hiking.
extension HealthModel {
    public var activeWorkout: Workout? { contents.workouts.first { !$0.isFinished } }
    public var finishedWorkouts: [Workout] { contents.workouts.filter(\.isFinished) }
    public var routines: [Routine] { contents.routines }
    public var lastWorkout: Workout? { finishedWorkouts.first }

    /// Every exercise to pick from: the person's own first, then the built-in list.
    public var exercises: [Exercise] { contents.library.exercises + ExerciseCatalog.builtIn }

    public func exercise(_ id: String) -> Exercise? {
        contents.library.exercises.first { $0.id == id } ?? ExerciseCatalog.byID[id]
    }

    public func exerciseName(_ id: String) -> String { exercise(id)?.shortName ?? "Exercise" }

    /// Starts a workout, empty or from a routine, with last time's sets ready to tick.
    @discardableResult
    public func startWorkout(_ routine: Routine? = nil) async -> Workout? {
        if let active = activeWorkout { return active }
        let start = now()
        let entries = (routine?.exerciseIDs ?? []).map { entry(for: $0, at: start) }
        let workout = Workout(title: routine?.name ?? Self.emptyTitle(at: start), routineID: routine?.id, startedAt: start, entries: entries, updatedAt: start)
        guard await keep(.workout(workout)) else { return nil }
        contents.workouts.insert(workout, at: 0)
        return workout
    }

    /// A new exercise in a workout: last time's sets, unticked, or one empty set.
    func entry(for exerciseID: String, at date: Date) -> WorkoutEntry {
        let previous = TrainingStats.previousSets(for: exerciseID, in: finishedWorkouts, before: date)
        let sets = previous.isEmpty ? [WorkoutSet(kilograms: 0, reps: 0)] : previous.map { WorkoutSet(kilograms: $0.kilograms, reps: $0.reps) }
        return WorkoutEntry(exerciseID: exerciseID, sets: sets)
    }

    public func addExercise(_ exerciseID: String) async {
        guard var workout = activeWorkout else { return }
        workout.entries.append(entry(for: exerciseID, at: workout.startedAt))
        await updateActive(workout)
    }

    /// Saves the workout in progress, so nothing is lost if the app closes. A workout that was finished
    /// or discarded is never written back.
    public func updateActive(_ workout: Workout) async {
        guard let index = contents.workouts.firstIndex(where: { $0.id == workout.id && !$0.isFinished }) else { return }
        var changed = workout
        changed.updatedAt = now()
        contents.workouts[index] = changed
        await keep(.workout(changed))
    }

    /// Saves what's on the workout screen, one save after another so an older one can't land last.
    @discardableResult
    public func keepActive(_ workout: Workout) -> Task<Void, Never> {
        let previous = saveTask
        let task = Task {
            await previous?.value
            guard let stored = activeWorkout, stored.id == workout.id else { return }
            var same = workout
            same.updatedAt = stored.updatedAt
            if same != stored { await updateActive(workout) }
        }
        saveTask = task
        return task
    }

    /// Ticks a set done (or not). A tick starts the rest timer.
    public func toggleSet(_ setID: UUID, in entryID: UUID) async {
        guard var workout = activeWorkout,
              let e = workout.entries.firstIndex(where: { $0.id == entryID }),
              let s = workout.entries[e].sets.firstIndex(where: { $0.id == setID }) else { return }
        workout.entries[e].sets[s].isDone.toggle()
        if workout.entries[e].sets[s].isDone { startRest() }
        await updateActive(workout)
    }

    /// The previous workout's sets for an exercise, to show beside each set.
    public func previousSets(for exerciseID: String, before date: Date) -> [WorkoutSet] {
        TrainingStats.previousSets(for: exerciseID, in: finishedWorkouts, before: date)
    }

    /// Ends the workout in progress. Unticked sets are dropped; with nothing done, it's thrown away.
    public func finishWorkout() async -> Workout? {
        await saveTask?.value
        guard var workout = activeWorkout else { return nil }
        skipRest()
        workout.entries = workout.entries.compactMap { entry in
            var kept = entry
            kept.sets = entry.doneSets
            return kept.sets.isEmpty ? nil : kept
        }
        guard !workout.entries.isEmpty else {
            await discardWorkout()
            return nil
        }
        workout.endedAt = now()
        if saving.contains(.workouts), connected, let source {
            let record = HealthWorkoutRecord(
                syncID: "totality.workout.\(workout.id.uuidString.lowercased())", kind: .strength,
                start: workout.startedAt, end: workout.endedAt ?? workout.startedAt
            )
            do {
                try await source.save(record)
                workout.savedToHealth = true
            } catch {
                notice = "Saved here, but Apple Health didn't take the workout."
            }
        }
        await updateActive(workout)
        if let index = contents.workouts.firstIndex(where: { $0.id == workout.id }) { contents.workouts[index].endedAt = workout.endedAt }
        await planGoalReminders()
        return contents.workouts.first { $0.id == workout.id }
    }

    public func discardWorkout() async {
        guard let workout = activeWorkout else { return }
        skipRest()
        await saveTask?.value
        await delete(workout)
    }

    public func delete(_ workout: Workout) async {
        do {
            try await vault?.delete(workout.id)
            contents.workouts.removeAll { $0.id == workout.id }
        } catch {
            notice = "That workout couldn't be deleted. Try again."
        }
    }

    public func records(in workout: Workout) -> [PersonalRecord] {
        TrainingStats.records(in: workout, history: finishedWorkouts)
    }

    // MARK: Routines

    public func saveRoutine(_ routine: Routine) async {
        var changed = routine
        changed.updatedAt = now()
        guard await keep(.routine(changed)) else { return }
        contents.routines.removeAll { $0.id == changed.id }
        contents.routines.append(changed)
        contents.routines.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func deleteRoutine(_ routine: Routine) async {
        do {
            try await vault?.delete(routine.id)
            contents.routines.removeAll { $0.id == routine.id }
        } catch {
            notice = "That routine couldn't be deleted. Try again."
        }
    }

    /// When a routine was last done, for its row.
    public func lastDone(_ routine: Routine) -> Date? {
        finishedWorkouts.first { $0.routineID == routine.id }?.startedAt
    }

    public func addExercise(name: String, muscle: Exercise.Muscle, equipment: Exercise.Equipment) async -> Exercise? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let exercise = Exercise.custom(name: trimmed, muscle: muscle, equipment: equipment)
        var library = contents.library
        library.exercises.insert(exercise, at: 0)
        guard await keep(.library(library)) else { return nil }
        contents.library = library
        return exercise
    }

    // MARK: Rest timer

    public func startRest() {
        setRest(now().addingTimeInterval(restLength))
    }

    public func adjustRest(by seconds: TimeInterval) {
        guard let ends = restEnds else { return }
        restLength = max(15, restLength + seconds)
        let next = ends.addingTimeInterval(seconds)
        setRest(next > now() ? next : nil)
    }

    /// Ends the rest early and takes its alert back.
    public func skipRest() {
        setRest(nil)
    }

    /// The rest ran out on screen. Its alert is left alone: it is ringing now.
    func restRanOut() {
        restEnds = nil
        restRings = false
        defaults.removeObject(forKey: Self.restKey)
    }

    /// The end is also kept in defaults, so the card is still there after the app was closed.
    func setRest(_ ends: Date?) {
        restEnds = ends
        restRings = false
        if let ends { defaults.set(ends.timeIntervalSince1970, forKey: Self.restKey) } else { defaults.removeObject(forKey: Self.restKey) }
        let previous = restTask
        let alert = restAlert
        restTask = Task {
            await previous?.value
            let rings = await alert(ends)
            if restEnds == ends { restRings = rings && ends != nil }
        }
    }

    // MARK: The week

    /// The days this week with a workout or a hike, for the week strip.
    public var activeDaysThisWeek: Set<Int> {
        TrainingStats.activeDays(in: now(), dates: finishedWorkouts.map(\.startedAt) + activities.map(\.start))
    }

    // MARK: Sharing (issue 304, answer 5)

    /// The plain words a shared workout carries: what, when, how much. Never body weight or food.
    /// `named` is off where the title is already shown above it.
    public func summary(of workout: Workout, named: Bool = true) -> String {
        var lines = [(named ? "\(workout.title) · " : "") + "\(workout.startedAt.formatted(date: .abbreviated, time: .omitted))"]
        lines.append("\(HealthClock.minutes(workout.seconds)) · \(units.weight(workout.volume)) lifted · \(workout.doneSetCount) \(workout.doneSetCount == 1 ? "set" : "sets")")
        for entry in workout.entries {
            guard let best = entry.bestSet else { continue }
            lines.append("\(exerciseName(entry.exerciseID)): \(entry.doneSets.count) \(entry.doneSets.count == 1 ? "set" : "sets"), best \(setText(best))")
        }
        return lines.joined(separator: "\n")
    }

    /// "82.5 kg × 8", or "× 12" for a bodyweight set.
    public func setText(_ set: WorkoutSet) -> String {
        set.kilograms > 0 ? "\(units.weight(set.kilograms)) × \(set.reps)" : "× \(set.reps)"
    }

    public func shareToSocial(_ workout: Workout) {
        guard let onShare else {
            notice = "Sharing to Social isn't available here."
            return
        }
        onShare(PostDraft(title: workout.title, body: summary(of: workout, named: false), source: ref(for: workout)))
    }

    public func sendInMessages(_ workout: Workout) {
        guard let onSendToChat else {
            notice = "Sending in Messages isn't available here."
            return
        }
        let text = summary(of: workout)
        onSendToChat(ShareRequest(
            ref: ref(for: workout), author: "", authorName: workout.title, snippet: String(text.drop { $0 != "·" }.drop { $0 == "·" || $0 == " " }.prefix(120)),
            link: nil, linkReason: nil, text: text
        ))
    }

    func ref(for workout: Workout) -> ContentRef {
        HealthModule.ref(workout)
    }

    // MARK: Hikes (issue 304, answer 10)

    /// A hike's line in History. It says Apple Health has it only once a save there succeeded.
    func activityDetail(_ activity: ActivityItem) -> String {
        let time = HealthClock.minutes(activity.seconds)
        return contents.library.savedHikes.contains(activity.id) ? "\(time) · In Apple Health" : time
    }

    /// Saves hikes Hiking recorded to Apple Health as hiking workouts, once each.
    func saveHikesToHealth() async {
        guard saving.contains(.hikes), connected, let source, vault != nil, !savingHikesToHealth else { return }
        let waiting = activities.filter { $0.kind == .hike && !contents.library.savedHikes.contains($0.id) }
        guard !waiting.isEmpty else { return }
        savingHikesToHealth = true
        defer { savingHikesToHealth = false }
        var saved = Set<String>()
        for hike in waiting {
            guard phase != .failed, activities.contains(where: { $0.id == hike.id }) else { continue }
            let record = HealthWorkoutRecord(
                syncID: "totality.hike.\(hike.id.lowercased())", kind: .hiking, start: hike.start, end: hike.end, metres: hike.metres
            )
            guard (try? await source.save(record)) != nil else { continue }
            saved.insert(hike.id)
        }
        var library = contents.library
        library.savedHikes.formUnion(saved)
        if library != contents.library, await keep(.library(library)) { contents.library = library }
    }

    static func emptyTitle(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 4..<12: "Morning workout"
        case 12..<17: "Afternoon workout"
        default: "Evening workout"
        }
    }
}
