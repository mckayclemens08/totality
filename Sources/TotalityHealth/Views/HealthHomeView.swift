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
    @State private var showsAccess = false
    @State private var showsSettings = false
    @State private var showsWorkout = false
    @State private var addingMeal: Meal?
    @State private var viewing: Workout?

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
        .edgeSwipeBack(onClose)
        .onHomeShortcut(.addFood, ready: model.phase == .ready) {
            model.tab = .food
            model.foodDate = Date()
            addingMeal = Meal.around(model.foodDate)
        }
        .sheet(item: $addingMeal) { meal in
            AddFoodSheet(model: model, meal: meal, date: model.foodDate) { addingMeal = nil }
        }
        .onHomeShortcut(.workout, ready: model.phase == .ready) {
            model.tab = .training
            Task { if await model.startWorkout() != nil { showsWorkout = true } }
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
        .sheet(isPresented: $showsAccess) {
            HealthAccessSheet(model: model) { showsAccess = false }
        }
        .sheet(isPresented: $showsSettings) {
            HealthSettingsSheet(model: model) { showsSettings = false }
        }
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

    private var header: some View {
        ModuleHeader(model.tab == .today ? "Health" : model.tab.name, onBack: onClose) {
            AskTotalityButton(context: AIAskContext(module: .health))
            if model.phase == .ready {
                HeaderMenu("More", systemImage: "ellipsis") {
                    if model.isAvailable {
                        Button("Apple Health access", systemImage: "heart.text.square") { showsAccess = true }
                    }
                    Button("Health settings", systemImage: "slider.horizontal.3") { showsSettings = true }
                }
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
                LoadingCard("Health", status: "Reading Apple Health")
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
                FilterPills(HealthModel.Tab.allCases, selection: $model.tab) { $0.name }
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s2)
                ScrollView {
                    Group {
                        switch model.tab {
                        case .today: today
                        case .food: FoodDiaryView(model: model)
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
            EatenCard(model: model)
            if !model.settings.goalsSet {
                HeaderPill("Set your own goals", systemImage: "target", expands: true) { showsSettings = true }
            }
            if let workout = model.activeWorkout {
                Button { showsWorkout = true } label: {
                    workoutCard(title: "Workout in progress", detail: "\(workout.title) · started \(HealthClock.time(workout.startedAt))", records: 0)
                }
                .buttonStyle(SoftPress())
            }
            if model.connected {
                readings
                if model.reading == .failed {
                    Text("Apple Health didn't answer. Pull down to try again.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Text("From Apple Health: \(model.chosen.sorted { $0.rawValue < $1.rawValue }.filter { $0 != .bodyWeight }.map { $0.name.lowercased() }.joined(separator: ", ")). Read on this iPhone, never uploaded.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            lastWorkout
        }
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
                HeaderPill("Choose what to read", isProminent: true) { showsAccess = true }
            }
        }
        .itemCard()
    }

    private var readings: some View {
        let day = model.day
        let units = model.units
        return VStack(spacing: Space.s3) {
            SideBySide {
                StatTile(
                    "Steps", value: day?.steps.map { $0.formatted() } ?? "–",
                    detail: "goal \(model.goals.steps.formatted())"
                )
                StatTile(
                    "Active", value: day?.activeKilocalories.map { units.energyValue($0).formatted() } ?? "–",
                    detail: day?.activeAsOf.map { "\(units.energy.symbol) by \(HealthClock.time($0))" } ?? units.energy.symbol
                )
            }
            SideBySide {
                StatTile(
                    "Sleep", value: day?.sleep.map { HealthClock.duration($0.asleep) } ?? "–",
                    detail: day?.sleep.map { "\(HealthClock.time($0.start)) – \(HealthClock.time($0.end))" } ?? "No sleep recorded"
                )
                StatTile(
                    "Resting", value: day?.restingHeartRate.map { "\($0)" } ?? "–",
                    detail: day?.restingAverage.map { "bpm · 4-day average \($0)" } ?? "bpm"
                )
            }
        }
        .redacted(reason: model.reading == .loading && day == nil ? .placeholder : [])
    }
}

/// Eaten today against the goal, with protein, carbs and fat (mockup screen 2's first card).
struct EatenCard: View {
    let model: HealthModel

    var body: some View {
        let theme = Theme.current
        let units = model.units
        let goals = model.goals
        let left = model.kilocaloriesLeft
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack(alignment: .top, spacing: Space.s2) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("EATEN TODAY")
                        .font(Typeface.tileLabel)
                        .tracking(Typeface.tileLabelTracking)
                        .foregroundStyle(theme.textSecondary.color)
                    Text(units.energyValue(model.intake.kilocalories).formatted())
                        .font(Typeface.number)
                        .monospacedDigit()
                        .foregroundStyle(theme.textPrimary.color)
                    Text("of \(units.energyText(goals.kilocalories))")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: Space.s2)
                GlassChip(left >= 0 ? "\(units.energyValue(left).formatted()) left" : "\(units.energyValue(-left).formatted()) over")
            }
            HStack(alignment: .top, spacing: Space.s4) {
                MacroColumn(name: "Protein", eaten: model.intake.protein, goal: goals.protein)
                MacroColumn(name: "Carbs", eaten: model.intake.carbs, goal: goals.carbs)
                MacroColumn(name: "Fat", eaten: model.intake.fat, goal: goals.fat)
            }
        }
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
        let fraction = goal > 0 ? min(max(eaten / goal, 0), 1) : 0
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(name)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HStack(alignment: .firstTextBaseline, spacing: Space.s1 / 2) {
                Text("\(Int(eaten.rounded()))")
                    .font(Typeface.headline)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                Text("/ \(Int(goal.rounded())) g")
                    .font(Typeface.caption)
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.highlight.color)
                    Capsule().fill(theme.accent.color).frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: Space.s1)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
