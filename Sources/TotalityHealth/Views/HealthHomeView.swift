import SwiftUI
import TotalityCore
import TotalityUI

/// Health, as in the approved mockup (issue 304): Today, Food, Training and Progress. Today is what was
/// eaten against the goal, four numbers from Apple Health and the last workout. Until Apple Health is
/// connected, one card asks to connect it and food and training still work (screen 8a). Pull down to read
/// Apple Health again.
public struct HealthHomeView: View {
    @Bindable private var model: HealthModel
    private let onClose: (() -> Void)?
    @Environment(\.isOffline) private var isOffline
    @State private var sheet: HealthSheet?
    @State private var showsWorkout = false
    @State private var viewing: Workout?
    #if DEBUG
    @State private var browsesExercises = false
    @State private var teaching: Exercise?
    #endif

    public init(model: HealthModel, onClose: (() -> Void)? = nil) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            content
        }
        .background(Backdrop())
        .edgeSwipeBack(onClose, closesModule: true)
        .onHomeShortcut(.addFood, ready: model.phase == .ready) {
            model.tab = .food
            model.foodDate = Date()
            sheet = .add(Meal.around(model.foodDate), scans: false)
        }
        .onHomeShortcut(.workout, ready: model.phase == .ready) {
            start()
        }
        .task {
            if model.phase == .loading { await model.load() } else { await model.refresh() }
        }
        .onChange(of: model.requestedWorkout, initial: true) { openRequestedWorkout() }
        .onChange(of: model.requestedGoal, initial: true) { consumeRequestedGoal() }
        .onChange(of: model.phase) {
            openRequestedWorkout()
            consumeRequestedGoal()
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .goals: HealthGoalsSheet(model: model) { self.sheet = nil }
            case .units: HealthUnitsSheet(model: model) { self.sheet = nil }
            case .access: HealthAccessSheet(model: model) { self.sheet = nil }
            case .reminder: HealthReminderSheet(model: model) { self.sheet = nil }
            case .export: HealthExportSheet(model: model) { self.sheet = nil }
            case .add(let meal, let scans):
                AddFoodSheet(model: model, meal: meal, date: model.foodDate, scans: scans) { self.sheet = nil }
            }
        }
        #if DEBUG
        .onAppear {
            switch model.debugRoute {
            case "goals": sheet = .goals
            case "ahealth": sheet = .access
            case "hremind": sheet = .reminder
            case "addfood": sheet = .add(.breakfast, scans: false)
            case "workout": showsWorkout = true
            case "exercises": browsesExercises = true
            case "howto": teaching = model.exercises.first { $0.name.hasPrefix("Barbell Bench Press") }
            default: break
            }
            model.debugRoute = nil
        }
        #endif
        #if DEBUG
        .sheet(isPresented: $browsesExercises) {
            ExercisePicker(model: model, multiple: false) { _ in browsesExercises = false }
        }
        .sheet(item: $teaching) { exercise in
            ExerciseHowToSheet(exercise: exercise) { teaching = nil }
        }
        #endif
        .safeAreaInset(edge: .bottom) { ForgetFoodBar(model: model) }
        .sheet(item: $viewing) { workout in
            WorkoutSummaryView(model: model, workout: workout, isNew: false) { viewing = nil }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $showsWorkout) {
            ActiveWorkoutView(model: model) { showsWorkout = false }
        }
        #else
        .sheet(isPresented: $showsWorkout) {
            ActiveWorkoutView(model: model) { showsWorkout = false }
        }
        #endif
        .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK") { model.notice = nil }
        }
    }

    private func openRequestedWorkout() {
        guard let workout = model.takeRequestedWorkout() else { return }
        model.tab = .training
        viewing = workout
    }

    private func consumeRequestedGoal() {
        guard model.phase == .ready, model.requestedGoal != nil else { return }
        _ = model.takeRequestedGoal()
    }

    private func start() {
        model.tab = .training
        Task { if await model.startWorkout() != nil { showsWorkout = true } }
    }

    private func add(scans: Bool) {
        model.tab = .food
        model.foodDate = Date()
        sheet = .add(Meal.around(model.foodDate), scans: scans)
    }

    /// The front-page header. Home is in the bar at the foot, and swiping from the left edge still goes back.
    private var header: some View {
        HStack(spacing: Space.s2) {
            ScreenTitle("Health").lineLimit(1).minimumScaleFactor(0.7)
            if model.phase == .ready {
                HeaderMenu("Add", systemImage: "plus") {
                    Button("Food", systemImage: "plus") { add(scans: false) }
                    #if os(iOS)
                    if BarcodeScanner.isAvailable {
                        Button("Scan a barcode", systemImage: "barcode.viewfinder") { add(scans: true) }
                    }
                    #endif
                    Button("Start a workout", systemImage: "dumbbell") { start() }
                    Button("Weight", systemImage: "chart.bar") { model.tab = .progress }
                }
                HeaderMenu("More", systemImage: "ellipsis") {
                    Button("Goals", systemImage: "flag") { sheet = .goals }
                    Button("Units", systemImage: "gearshape") { sheet = .units }
                    if model.isAvailable {
                        Button("Apple Health", systemImage: "heart") { sheet = .access }
                    }
                    Button("Evening reminder", systemImage: "bell") { sheet = .reminder }
                    if model.keepsItems {
                        Button("Export", systemImage: "square.and.arrow.up") { sheet = .export }
                    }
                    AskTotalityMenuButton(context: AIAskContext(module: .health))
                }
            } else {
                AskTotalityButton(context: AIAskContext(module: .health))
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ScrollView {
                // What's saved opens in a moment: its shape, not a spinner.
                EatenCard(model: model)
                    .redacted(reason: .placeholder)
                    .padding(Space.s4)
            }
            .topScrollFade()
        case .failed:
            ScrollView {
                ProblemCard(
                    "Health can't open", systemImage: "lock.slash",
                    detail: "Your goals couldn't be read on this device. Your other content isn't affected."
                )
                .padding(Space.s4)
            }
        case .ready:
            VStack(spacing: 0) {
                if isOffline {
                    OfflineLine().padding(.horizontal, Space.s4)
                } else if model.reading == .failed {
                    FailedRefreshCard { Task { await model.refresh() } }
                        .padding(.horizontal, Space.s4)
                        .padding(.top, Space.s2)
                }
                FilterPills(HealthModel.Tab.allCases, selection: $model.tab) { $0.name }
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s2)
                ScrollView {
                    Group {
                        switch model.tab {
                        case .today: today
                        case .food: FoodDiaryView(model: model) { sheet = .add($0, scans: false) }
                        case .training: TrainingView(model: model, showsWorkout: $showsWorkout)
                        case .progress: HealthProgressView(model: model)
                        }
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s3)
                    .padding(.bottom, Space.s6)
                }
                .refreshable {
                    try? await model.reloadStored()
                    await model.refresh()
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private var today: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s4) {
            if !model.connected { connectCard }
            if !model.settings.goalsSet, model.intake.kilocalories <= 0 {
                EmptyCard("Start with a goal", systemImage: "heart") {
                    HeaderPill("Set a goal", isProminent: true) { sheet = .goals }
                }
            } else {
                EatenCard(model: model)
                if !model.settings.goalsSet {
                    HeaderPill("Set a goal", systemImage: "target", expands: true) { sheet = .goals }
                }
            }
            if let workout = model.activeWorkout {
                Button { showsWorkout = true } label: {
                    workoutCard(title: "Workout in progress", detail: "\(workout.title) · started \(HealthClock.time(workout.startedAt))", records: 0)
                }
                .buttonStyle(SoftPress())
            }
            if model.connected, !readings.isEmpty {
                VStack(spacing: Space.s3) {
                    ForEach(Array(stride(from: 0, to: readings.count, by: 2)), id: \.self) { index in
                        SideBySide {
                            ReadingTile(reading: readings[index])
                            if index + 1 < readings.count { ReadingTile(reading: readings[index + 1]) }
                        }
                    }
                }
                .redacted(reason: model.reading == .loading && model.day == nil ? .placeholder : [])
                Text("From Apple Health. It stays on this iPhone.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
            lastWorkout
        }
    }

    /// One tile for each kind the person reads. A kind iOS was told not to share reads as a dash.
    private var readings: [HealthTileReading] {
        let theme = Theme.current
        let day = model.day
        let units = model.units
        let all: [(HealthReadKind, HealthTileReading)] = [
            (.steps, HealthTileReading(
                label: "steps", value: day?.steps.map { $0.formatted() }, detail: "goal \(model.goals.steps.formatted())", tone: theme.teal
            )),
            (.sleep, HealthTileReading(
                label: "asleep", value: day?.sleep.map { HealthClock.hoursMinutes($0.asleep) },
                detail: day?.sleep.map { "\(HealthClock.time($0.start)) – \(HealthClock.time($0.end))" }, tone: theme.plum
            )),
            (.restingHeartRate, HealthTileReading(
                label: "resting heart", value: day?.restingHeartRate.map { "\($0)" },
                detail: day?.restingAverage.map { "4-day average \($0)" }, tone: theme.clay
            )),
            (.bodyWeight, HealthTileReading(
                label: "weight", value: day?.kilograms.map { units.weight($0) }, detail: nil, tone: theme.blue
            )),
            (.activeEnergy, HealthTileReading(
                label: "active", value: day?.activeKilocalories.map { units.energyText($0) },
                detail: day?.activeAsOf.map { "by \(HealthClock.time($0))" }, tone: theme.gold
            )),
        ]
        return all.filter { model.chosen.contains($0.0) }.map(\.1)
    }

    @ViewBuilder
    private var lastWorkout: some View {
        if let workout = model.lastWorkout, model.activeWorkout == nil {
            Button { viewing = workout } label: {
                workoutCard(
                    title: workout.title,
                    detail: "\(workout.startedAt.ago().capitalizedFirst) · \(HealthClock.minutes(workout.seconds)) · \(model.units.weight(workout.volume)) lifted",
                    records: model.records(in: workout).count
                )
            }
            .buttonStyle(SoftPress())
        }
    }

    private func workoutCard(title: String, detail: String, records: Int) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: "dumbbell")
                .font(Typeface.headline)
                .foregroundStyle(theme.textSecondary.color)
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer()
            if records > 0 { GlassChip("\(records) PR\(records == 1 ? "" : "s")") }
        }
        .itemCard()
    }

    private var connectCard: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Label("Connect Apple Health", systemImage: "heart.text.square")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text(model.isAvailable
                 ? "Steps, sleep and heart rate come from Apple Health. Your goals work without it."
                 : "Apple Health isn't on this device. Your goals still work here.")
                .font(Typeface.callout.weight(.regular))
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if model.isAvailable {
                HeaderPill("Choose what to read", isProminent: true) { sheet = .access }
            }
        }
        .itemCard()
    }
}

/// What the header's menus and the pages open.
enum HealthSheet: Identifiable {
    case goals, units, access, reminder, export
    case add(Meal, scans: Bool)

    var id: String {
        switch self {
        case .add(let meal, _): "add.\(meal.id)"
        default: "\(self)"
        }
    }
}

struct HealthTileReading {
    let label: String
    let value: String?
    let detail: String?
    let tone: ColorToken
}

/// A small Apple Health tile: the number, then a colored dot and what it is.
struct ReadingTile: View {
    let reading: HealthTileReading

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(reading.value ?? "–")
                .font(Typeface.statNumber)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            HStack(spacing: Space.s2) {
                Circle().fill(reading.tone.color).frame(width: Space.s2, height: Space.s2).accessibilityHidden(true)
                Text(reading.label)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let detail = reading.detail {
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .itemCard()
        .accessibilityElement(children: .combine)
    }
}

/// Today against the goal: energy around the outside, steps inside, and the macros under them.
struct EatenCard: View {
    let model: HealthModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        let units = model.units
        let goals = model.goals
        let left = model.kilocaloriesLeft
        /// At the largest sizes the number stands under the ring, which is too small to hold it.
        let under = typeSize.isAccessibilitySize
        let number = units.energyValue(abs(left)).formatted()
        let word = left >= 0 ? "left" : "over"
        return VStack(spacing: Space.s4) {
            DualProgressRing(
                outerProgress: goals.kilocalories > 0 ? model.intake.kilocalories / goals.kilocalories : 0,
                innerProgress: model.day?.steps.map { Double($0) / Double(max(goals.steps, 1)) } ?? 0,
                centerValue: under ? "" : number, centerLabel: under ? "" : word,
                size: Metric.chart, stroke: Metric.ringStroke * 2 - Space.s1 / 2
            )
            if under {
                Text("\(number) \(word)")
                    .font(Typeface.statNumber)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.center)
            }
            Text("\(units.energyValue(model.intake.kilocalories).formatted()) of \(units.energyText(goals.kilocalories))")
                .font(Typeface.caption)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
            SideBySide {
                MacroColumn(name: "protein", eaten: model.intake.protein, goal: goals.protein)
                MacroColumn(name: "carbs", eaten: model.intake.carbs, goal: goals.carbs)
                MacroColumn(name: "fat", eaten: model.intake.fat, goal: goals.fat)
            }
        }
        .frame(maxWidth: .infinity)
        .itemCard()
        .accessibilityElement(children: .combine)
    }
}

struct MacroColumn: View {
    let name: String
    let eaten: Double
    let goal: Double

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s1 / 2) {
            Text("\(Int(eaten.rounded())) g")
                .font(Typeface.statNumber)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
            Text(name)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            Text("of \(Int(goal.rounded())) g")
                .font(Typeface.caption)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity)
    }
}
