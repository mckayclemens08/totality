import Foundation
import Observation
import TotalityCore

/// What was eaten today, from the food diary.
public struct HealthIntake: Equatable, Sendable {
    public var kilocalories: Double
    public var protein: Double
    public var carbs: Double
    public var fat: Double

    public init(kilocalories: Double = 0, protein: Double = 0, carbs: Double = 0, fat: Double = 0) {
        self.kilocalories = kilocalories
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
    }

    init(_ nutrients: Nutrients) {
        self.init(kilocalories: nutrients.kilocalories, protein: nutrients.protein, carbs: nutrients.carbs, fat: nutrients.fat)
    }
}

/// Health's screens and tiles (issue 304). Its own things (goals, food diary, workouts, routines, the
/// person's foods and exercises) are sealed in `HealthVault` and synced. Apple Health's numbers are read
/// live on this iPhone and never kept or uploaded.
@MainActor
@Observable
public final class HealthModel {
    public enum Phase: Equatable { case loading, ready, failed }
    public enum Reading: Equatable { case idle, loading, loaded, failed }
    public enum Tab: String, CaseIterable, Identifiable {
        case today, food, training, progress
        public var id: String { rawValue }
        public var name: String { rawValue.capitalized }
    }

    public private(set) var alertRevision = 0
    public internal(set) var phase = Phase.loading {
        didSet { if (phase == .ready) != (oldValue == .ready) { alertRevision += 1 } }
    }
    public internal(set) var settings = HealthSettings()
    public internal(set) var day: HealthDay?
    public internal(set) var reading = Reading.idle
    /// Everything Health keeps, as opened here.
    public internal(set) var contents = HealthContents()
    /// Whether the person has been through iOS's Apple Health sheet here. iOS never says which types were
    /// allowed, so this is the most Health can know.
    public internal(set) var connected: Bool
    /// The types the person chose last time, so the sheet opens as they left it.
    public internal(set) var chosen: Set<HealthReadKind>
    /// What is saved to Apple Health (issue 304, answer 3): each on its own, all on until turned off.
    public internal(set) var saving: Set<HealthSaveKind>
    public var savesToHealth: Bool { !saving.isEmpty }
    /// When the evening food and steps reminder goes off, in minutes after midnight.
    public internal(set) var reminderMinutes: Int
    /// A food of the person's own that is about to be deleted, while Undo still works.
    public internal(set) var forgetting: (food: FoodItem, until: Date)?
    var forgetTask: Task<Void, Never>?
    #if DEBUG
    /// The screen `-show health -at …` opens.
    var debugRoute: String?
    /// The sample day stands as it was written: nothing is read over it.
    var isDebugSample = false
    #endif
    /// A short line about something that went wrong, shown once.
    public var notice: String?
    public var tab = Tab.today
    public private(set) var requestedGoal: String?
    public private(set) var requestedGoalDate: Date?
    private(set) var requestedWorkout: UUID?

    public func requestGoal(_ kind: String, date: Date? = nil) {
        requestedGoal = kind
        requestedGoalDate = date
        if let date {
            foodDate = date
        }
        switch kind {
        case "calories", "protein": tab = .food
        case "workout", "rest": tab = .training
        case "steps": tab = .today
        default: break
        }
    }

    public func takeRequestedGoal() -> String? {
        defer {
            requestedGoal = nil
            requestedGoalDate = nil
        }
        return requestedGoal
    }

    public func requestWorkout(_ ref: ContentRef) {
        guard ref.module == .health, ref.kind == .healthItem, ref.keyRef == .crk(objectID: ref.id) else { return }
        requestedWorkout = ref.id
    }

    func takeRequestedWorkout() -> Workout? {
        guard phase == .ready, let id = requestedWorkout else { return nil }
        requestedWorkout = nil
        guard let workout = finishedWorkouts.first(where: { $0.id == id }) else {
            notice = "This workout is no longer here."
            return nil
        }
        return workout
    }
    /// The diary's day.
    public var foodDate: Date
    /// Hikes and anything else other modules recorded, over the last year.
    public internal(set) var activities: [ActivityItem] = []
    private var activityRead = UUID()
    var savingHikesToHealth = false
    public internal(set) var weighIns: [WeighIn] = []
    /// When the rest timer runs out; nil when it isn't running.
    public internal(set) var restEnds: Date?
    public internal(set) var restLength: TimeInterval = 90
    /// Sets (or with nil, takes back) the one alert for the end of the rest. True when it will ring.
    /// The app points this at iOS; until then nothing rings.
    public var restAlert: @MainActor (Date?) async -> Bool = { _ in false }
    /// Whether iOS holds an alert for the rest now running, so the card can promise it.
    public internal(set) var restRings = false
    var restTask: Task<Void, Never>?
    var saveTask: Task<Void, Never>?
    static let restKey = "health.restEnds"

    public var units: HealthUnits {
        didSet { if units != oldValue { units.store(in: defaults) } }
    }

    /// Hands a finished workout to Social's composer. Nothing is posted until the person presses Post there.
    public var onShare: (@MainActor (PostDraft) -> Void)?
    /// Opens the send-to-chat sheet with a workout summary. Nothing is sent until the person presses Send.
    public var onSendToChat: (@MainActor (ShareRequest) -> Void)?

    let vault: HealthVault?
    let book: HealthBook?
    let source: (any HealthReading)?
    let foods: (any FoodLookup)?
    let findActivities: @Sendable (Date, Date) async -> [ActivityItem]
    let defaults: UserDefaults
    let now: @Sendable () -> Date

    static let connectedKey = "health.connected"
    static let chosenKey = "health.read"
    static let writesKey = "health.writes"
    static let reminderTimeKey = "health.reminderMinutes"

    let reminderOwner: String?

    public init(
        reminderOwner: String? = nil, vault: HealthVault? = nil, book: HealthBook?, source: (any HealthReading)?, foods: (any FoodLookup)? = nil,
        activities: @escaping @Sendable (Date, Date) async -> [ActivityItem] = { _, _ in [] },
        defaults: UserDefaults = .standard, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.reminderOwner = reminderOwner
        self.vault = vault
        self.book = book
        self.source = source
        self.foods = foods
        self.findActivities = activities
        self.defaults = defaults
        self.now = now
        foodDate = now()
        units = HealthUnits.stored(in: defaults)
        connected = defaults.bool(forKey: Self.connectedKey)
        let rest = Date(timeIntervalSince1970: defaults.double(forKey: Self.restKey))
        if rest > now() { restEnds = rest }
        saving = HealthSaveKind.stored(in: defaults)
        reminderMinutes = defaults.object(forKey: Self.reminderTimeKey) as? Int ?? 20 * 60
        let saved = defaults.stringArray(forKey: Self.chosenKey)?.compactMap(HealthReadKind.init(rawValue:))
        chosen = saved.map(Set.init) ?? Set(HealthReadKind.allCases)
    }

    /// Whether this device has Apple Health at all.
    public var isAvailable: Bool { source?.isAvailable ?? false }

    /// Ask invokes this only after its separate Apple Health opt-in. HealthKit still enforces read permission.
    public func appleHealthDayForAsk() async throws -> HealthDay? {
        guard connected, let source, source.isAvailable, !Task.isCancelled else { return nil }
        return try await source.day(now())
    }

    /// Whether workouts and food are kept (and synced) here. Without a vault only goals work.
    public var keepsItems: Bool { vault != nil }

    public func load() async {
        await loadStoredForHome()
        if phase == .ready { await refresh() }
    }

    public func loadStoredForHome() async {
        guard vault != nil || book != nil else {
            phase = .failed
            return
        }
        do {
            try await reloadStored()
        } catch {
            phase = .failed
            return
        }
        phase = .ready
    }

    /// Opens what's kept again, as after a sync brought changes.
    public func reloadStored() async throws {
        guard let vault else {
            if let book { settings = await book.load() }
            return
        }
        var opened = try await vault.everything()
        if opened.settings == nil, let book {
            // Goals set before sync were sealed on this iPhone only. Move them across once.
            let old = await book.load()
            if old.goalsSet {
                var moved = old
                moved.updatedAt = now()
                try? await vault.save(.settings(moved))
                opened.settings = moved
            }
        }
        contents = opened
        settings = opened.settings ?? HealthSettings()
        if let unfinished = activeWorkout, unfinished.entries.isEmpty, now().timeIntervalSince(unfinished.startedAt) > 12 * 3600 {
            // An empty workout left open half a day ago was never really started.
            try? await vault.delete(unfinished.id)
            contents.workouts.removeAll { $0.id == unfinished.id }
        }
        // A rest left from a workout finished or discarded elsewhere never rings.
        // One still running is planned again, so the card only promises what iOS holds.
        if let ends = restEnds { setRest(activeWorkout == nil ? nil : ends) }
    }

    /// Reads today again from Apple Health, and other modules' hikes. Quiet: a failure leaves the last
    /// numbers and says so in place.
    public func refresh() async {
        #if DEBUG
        if isDebugSample { return }
        #endif
        await reloadActivities()
        guard phase != .failed, !Task.isCancelled else { return }
        defer { Task { await planGoalReminders() } }
        let today = now()
        let yearAgo = Calendar.current.date(byAdding: .year, value: -1, to: today) ?? today
        await saveHikesToHealth()
        await retryFoodWrites()
        await deleteRemovedFoods()
        guard connected, let source, source.isAvailable else { return }
        reading = .loading
        do {
            day = try await source.day(today).keeping(chosen)
            reading = .loaded
        } catch {
            reading = .failed
        }
        if chosen.contains(.bodyWeight) {
            weighIns = (try? await source.weights(since: yearAgo)) ?? weighIns
        } else {
            weighIns = []
        }
    }

    /// Refreshes only the app's activity list. It has no Apple Health side effects.
    public func reloadActivities() async {
        guard phase != .failed else { return }
        let read = UUID()
        activityRead = read
        let today = now()
        let yearAgo = Calendar.current.date(byAdding: .year, value: -1, to: today) ?? today
        let found = await findActivities(yearAgo, today)
        guard activityRead == read, !Task.isCancelled else { return }
        activities = found.sorted { $0.start > $1.start }
    }

    /// Shows iOS's sheet for the chosen types, then reads today.
    public func connect(_ kinds: Set<HealthReadKind>, saving chosenSaving: Set<HealthSaveKind>) async {
        // Stored first, so the refresh after connecting saves only what was chosen.
        storeSaving(chosenSaving)
        await connect(kinds, saves: nil, writing: !chosenSaving.isEmpty)
    }

    public func connect(_ kinds: Set<HealthReadKind>, saves: Bool? = nil, writing: Bool? = nil) async {
        guard let source, source.isAvailable else {
            notice = "Apple Health isn't on this device."
            return
        }
        do {
            try await source.requestAccess(kinds, saving: writing ?? (saves == true))
            if let saves {
                storeSaving(saves ? Set(HealthSaveKind.allCases) : [])
            }
            chosen = kinds
            defaults.set(kinds.map(\.rawValue).sorted(), forKey: Self.chosenKey)
            connected = true
            defaults.set(true, forKey: Self.connectedKey)
            await refresh()
        } catch {
            notice = "Apple Health didn't open. Try again."
        }
    }

    /// Turns reading one kind on or off. What's off is no longer shown; iOS is asked when one goes on.
    public func setReading(_ kind: HealthReadKind, _ on: Bool) async {
        var next = chosen
        if on { next.insert(kind) } else { next.remove(kind) }
        if on {
            await connect(next)
        } else {
            chosen = next
            defaults.set(next.map(\.rawValue).sorted(), forKey: Self.chosenKey)
            day = day?.keeping(next)
            if kind == .bodyWeight { weighIns = [] }
        }
    }

    func storeSaving(_ next: Set<HealthSaveKind>) {
        saving = next
        for kind in HealthSaveKind.allCases { defaults.set(next.contains(kind), forKey: kind.defaultsKey) }
        defaults.set(!next.isEmpty, forKey: Self.writesKey)
    }

    public func setReminderTime(minutes: Int) async {
        reminderMinutes = minutes
        defaults.set(minutes, forKey: Self.reminderTimeKey)
        await planGoalReminders()
    }

    /// What the goal calculator starts from: only what the person typed before. An Apple Health weight is
    /// never filled in, because the calculator's details are synced.
    public var calculatorStart: BodyDetails? { settings.body }

    /// Apple Health's latest weight, offered on a button. It's only used once the person taps it.
    var appleHealthWeight: Double? {
        guard connected, chosen.contains(.bodyWeight) else { return nil }
        return weighIns.last?.kilograms ?? day?.kilograms
    }

    // MARK: Goals

    /// Saves goals set by hand or by the calculator, with the details the calculator used, if any.
    public func setGoals(_ goals: HealthGoals, body: BodyDetails? = nil) async {
        var next = settings
        next.goals = goals.clamped
        next.goalsSet = true
        next.updatedAt = now()
        if let body { next.body = body }
        do {
            try await keep(next)
        } catch {
            notice = "Your goals couldn't be saved. Try again."
        }
    }

    private func keep(_ next: HealthSettings) async throws {
        if let vault { try await vault.save(.settings(next)) } else { try await book?.save(next) }
        settings = next
        contents.settings = next
    }

    var toldFoodSearch: Bool { settings.toldFoodSearch == true }

    /// Remembered with the account's own settings. Only just newer than they were, so it never wins over
    /// goals changed on another device since.
    func acknowledgeFoodSearch() async {
        var next = settings
        next.toldFoodSearch = true
        next.updatedAt = next.updatedAt.addingTimeInterval(0.001)
        // If it can't be kept it still holds for now, and is asked again next time.
        settings = next
        try? await keep(next)
    }

    public var goals: HealthGoals { settings.goals }

    /// What was eaten today.
    public var intake: HealthIntake { HealthIntake(foodDay(for: now()).total) }

    /// Energy left today against the goal; below zero when over.
    public var kilocaloriesLeft: Double { goals.kilocalories - intake.kilocalories }

    // MARK: Home

    public var glance: ModuleGlance? {
        guard phase == .ready else { return nil }
        if let steps = day?.steps {
            var lines = ["\(steps.formatted()) steps"]
            if let sleep = day?.sleep { lines.append("\(HealthClock.duration(sleep.asleep)) asleep") }
            return ModuleGlance(lines: lines)
        }
        return storedHomeGlance
    }

    /// Apple Health readings are live-only, even in the encrypted Home copy.
    public var storedHomeGlance: ModuleGlance? {
        guard phase == .ready else { return nil }
        if intake.kilocalories > 0 {
            return ModuleGlance(lines: ["\(units.energyText(max(kilocaloriesLeft, 0))) left today"])
        }
        return ModuleGlance(lines: [connected ? "No steps yet today" : "Connect Apple Health"], isQuiet: true)
    }

    public func stopForKeyChange() async {
        requestedWorkout = nil
        phase = .failed
        activityRead = UUID()
        activities = []
        await book?.close()
        await vault?.close()
        contents = HealthContents()
        settings = HealthSettings()
        day = nil
        weighIns = []
        skipRest()
        notice = nil
    }

    /// Saves one item, saying so if it fails. True when it was kept.
    @discardableResult
    func keep(_ item: HealthItem) async -> Bool {
        guard let vault else {
            notice = "Health can't keep this on this device."
            return false
        }
        do {
            try await vault.save(item)
            return true
        } catch {
            notice = "That couldn't be saved. Try again."
            return false
        }
    }
}
