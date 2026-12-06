#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import Testing
import TotalityCore
@testable import TotalityHealth
@testable import TotalityUI

/// Writes Health screens, states and Home tiles (S, M, L) in light and dark mode when TOTALITY_RENDER_DIR is set.
@MainActor
@Suite struct RenderHealth {
    private func write(_ view: some View, width: CGFloat = 393, height: CGFloat, name: String, to directory: String) throws {
        let renderer = ImageRenderer(content: view.frame(width: width, height: height, alignment: .top))
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }

    private final class StubHealth: HealthReading, @unchecked Sendable {
        var isAvailable: Bool { true }
        let dayValue: HealthDay
        let weightValues: [WeighIn]

        init(dayValue: HealthDay, weightValues: [WeighIn]) {
            self.dayValue = dayValue
            self.weightValues = weightValues
        }

        func requestAccess(_ kinds: Set<HealthReadKind>) async throws {}
        func day(_ now: Date) async throws -> HealthDay { dayValue }
        func weights(since start: Date) async throws -> [WeighIn] { weightValues }
    }

    @Test func render() async throws {
        guard let directory = ProcessInfo.processInfo.environment["TOTALITY_RENDER_DIR"] else { return }
        let previous = ThemeStore.shared.choice
        defer { ThemeStore.shared.choice = previous }

        let defaults = UserDefaults(suiteName: "render-health-\(UUID().uuidString)")!
        let now = Date()
        let key = try ContentRootKey.generate()
        let vault = HealthVault(store: MemoryBlobStore(), rootKey: key)

        let day = HealthDay(
            date: now, steps: 8412, activeKilocalories: 486, activeAsOf: now,
            sleep: HealthSleep(asleep: 7 * 3600 + 18 * 60, start: now.addingTimeInterval(-8 * 3600), end: now.addingTimeInterval(-3600)),
            restingHeartRate: 56, restingAverage: 58, kilograms: 78.4, weighedAt: now
        )
        let weights = (0..<6).map { i in
            WeighIn(date: Calendar.current.date(byAdding: .day, value: -14 * (5 - i), to: now)!, kilograms: 80.2 - Double(i) * 0.35)
        }
        let benchID = ExerciseCatalog.builtIn.first { $0.name.localizedCaseInsensitiveContains("Bench Press") }?.id
            ?? ExerciseCatalog.builtIn[0].id
        let squatID = ExerciseCatalog.builtIn.first { $0.name.localizedCaseInsensitiveContains("Squat") }?.id
            ?? ExerciseCatalog.builtIn[1].id

        let earlierWorkout = Workout(
            title: "Upper A", startedAt: now.addingTimeInterval(-4 * 86_400), endedAt: now.addingTimeInterval(-4 * 86_400 + 3100),
            entries: [WorkoutEntry(exerciseID: benchID, sets: [WorkoutSet(kilograms: 80, reps: 8, isDone: true)])]
        )
        let todayWorkout = Workout(
            title: "Upper A", startedAt: now.addingTimeInterval(-3600), endedAt: now.addingTimeInterval(-300),
            entries: [
                WorkoutEntry(exerciseID: benchID, sets: [WorkoutSet(kilograms: 85, reps: 8, isDone: true), WorkoutSet(kilograms: 85, reps: 7, isDone: true)]),
                WorkoutEntry(exerciseID: squatID, sets: [WorkoutSet(kilograms: 110, reps: 5, isDone: true)]),
            ],
            savedToHealth: true
        )
        let routine = Routine(name: "Upper A", exerciseIDs: [benchID, squatID], updatedAt: now)
        let oats = FoodItem(id: "usda.1", name: "Rolled Oats", per100g: Nutrients(kilocalories: 389, protein: 16.9, carbs: 66.3, fat: 6.9), servings: [Serving(name: "1 cup", grams: 80)], source: .usda)
        let chicken = FoodItem(id: "usda.2", name: "Chicken Breast", per100g: Nutrients(kilocalories: 165, protein: 31, carbs: 0, fat: 3.6), source: .usda)
        let hike = ActivityItem(id: "h1", module: .hiking, kind: .hike, title: "Grandeur Peak", start: now.addingTimeInterval(-2 * 86_400), end: now.addingTimeInterval(-2 * 86_400 + 5400), seconds: 5400, metres: 7200, climb: 620)

        let model = HealthModel(
            vault: vault, book: nil, source: StubHealth(dayValue: day, weightValues: weights),
            activities: { _, _ in [hike] }, defaults: defaults, now: { now }
        )
        await model.load()
        await model.connect(Set(HealthReadKind.allCases), saves: true)
        await model.setGoals(HealthGoals(kilocalories: 2450, protein: 170, carbs: 250, fat: 75, steps: 10_000))
        await model.saveRoutine(routine)
        try await vault.save(.workout(earlierWorkout))
        try await vault.save(.workout(todayWorkout))
        try await model.reloadStored()
        await model.addFood(oats, grams: 80, serving: oats.servings.first, count: 1, meal: .breakfast, on: now)
        await model.addFood(chicken, grams: 220, serving: nil, count: 1, meal: .lunch, on: now)

        let emptyModel = HealthModel(vault: HealthVault(store: MemoryBlobStore(), rootKey: key), book: nil, source: nil, defaults: UserDefaults(suiteName: "render-empty-\(UUID().uuidString)")!, now: { now })
        await emptyModel.load()

        for (mode, choice) in [("light", ThemeChoice.light), ("dark", ThemeChoice.dark)] {
            ThemeStore.shared.choice = choice
            let theme = Theme.current

            let tiles = VStack(alignment: .leading, spacing: Space.s4) {
                HStack(spacing: Metric.tileGap) {
                    HealthHomeTile(model: model, size: .small)
                        .frame(width: 172, height: 172)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
                    HealthHomeTile(model: emptyModel, size: .small)
                        .frame(width: 172, height: 172)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
                }
                HealthHomeTile(model: model, size: .medium)
                    .frame(width: 361, height: 172)
                    .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
                HealthHomeTile(model: model, size: .large)
                    .frame(width: 361, height: 361)
                    .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
            }
            .padding(Space.s4)
            .background(theme.bg.color)
            try write(tiles, height: 780, name: "tiles-\(mode).png", to: directory)

            let todayConnected = VStack(alignment: .leading, spacing: Space.s4) {
                ModuleHeader("Health") {}
                FilterPills(HealthModel.Tab.allCases, selection: .constant(.today)) { $0.name }
                    .padding(.horizontal, -Space.s2)
                EatenCard(model: model)
                Grid(horizontalSpacing: Metric.tileGap, verticalSpacing: Metric.tileGap) {
                    GridRow {
                        StatTile("Steps", value: day.steps?.formatted() ?? "–", detail: "goal \(model.goals.steps.formatted())")
                        StatTile("Active", value: "486", detail: "kcal")
                    }
                    GridRow {
                        StatTile("Sleep", value: "7h 18m", detail: "11:00 PM – 6:18 AM")
                        StatTile("Resting", value: "56", detail: "bpm · 4-day average 58")
                    }
                }
            }
            .padding(Space.s4)
            .background(theme.bg.color)
            try write(todayConnected, height: 680, name: "today-\(mode).png", to: directory)

            let food = VStack(alignment: .leading, spacing: Space.s3) {
                ModuleHeader("Food") {}
                FoodDiaryView(model: model)
            }
            .padding(Space.s4)
            .background(theme.bg.color)
            try write(food, height: 920, name: "food-\(mode).png", to: directory)

            let training = VStack(alignment: .leading, spacing: Space.s3) {
                ModuleHeader("Training") {}
                TrainingView(model: model, showsWorkout: .constant(false))
            }
            .padding(Space.s4)
            .background(theme.bg.color)
            try write(training, height: 820, name: "training-\(mode).png", to: directory)

            let progress = VStack(alignment: .leading, spacing: Space.s3) {
                ModuleHeader("Progress") {}
                HealthProgressView(model: model)
            }
            .padding(Space.s4)
            .background(theme.bg.color)
            try write(progress, height: 920, name: "progress-\(mode).png", to: directory)

            let states = VStack(alignment: .leading, spacing: Space.s4) {
                LoadingCard("Health", status: "Reading Apple Health")
                ProblemCard("Health can't open", systemImage: "lock.slash", detail: "Your goals couldn't be read on this device. Your other content isn't affected.")
                EmptyCard("No routines yet", systemImage: "list.bullet.rectangle", detail: "Make a routine you'll repeat, such as Upper A. Last time's weights show beside every set.") {}
            }
            .padding(Space.s4)
            .background(theme.bg.color)
            try write(states, height: 760, name: "states-\(mode).png", to: directory)
        }
    }
}
#endif
