import SwiftUI
import TotalityCore
import TotalityUI

/// Health's Home tile (mockup screen 1). Small is energy left today, medium adds steps, sleep and heart rate,
/// and large adds protein and carbs and today's workout. Tiles hold no fields: a tap opens Health.
public struct HealthHomeTile: View {
    private let model: HealthModel
    private let size: TileSize

    public init(model: HealthModel, size: TileSize) {
        self.model = model
        self.size = size
    }

    public var body: some View {
        Group {
            if model.phase == .ready {
                switch size {
                case .small: small
                case .medium: medium
                case .large: large
                }
            } else {
                TileQuiet("Health", line: model.connected ? "No steps yet today" : "Connect Apple Health")
            }
        }
        .tilePadding()
    }

    private var left: Double { max(model.kilocaloriesLeft, 0) }

    private var energyLeft: some View {
        let theme = Theme.current
        let units = model.units
        return VStack(alignment: .leading, spacing: 0) {
            Text(units.energyValue(left).formatted())
                .font(Typeface.number)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(size == .small ? "\(units.energy.symbol) left" : "\(units.energy.symbol) left of \(units.energyValue(model.goals.kilocalories).formatted())")
                .font(Typeface.tileDetail)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
        }
    }

    private var small: some View {
        let theme = Theme.current
        let units = model.units
        let kcalGoal = max(model.goals.kilocalories, 1)
        let kcalProgress = min(max(model.intake.kilocalories / kcalGoal, 0), 1)
        let stepGoal = 10_000.0
        let stepsCount = model.day?.steps
        let stepProgress = stepsCount.map { min(max(Double($0) / stepGoal, 0), 1) } ?? 0
        #if DEBUG
        let stepsLine = DebugSampleAssets.healthStepsOverride ?? stepsCount.map { "\($0.formatted()) steps" }
        let centerValue = DebugSampleAssets.healthLeftOverride ?? units.energyValue(left).formatted()
        let outer = DebugSampleAssets.healthOuterProgressOverride ?? kcalProgress
        let inner = DebugSampleAssets.healthInnerProgressOverride ?? stepProgress
        #else
        let stepsLine = stepsCount.map { "\($0.formatted()) steps" }
        let centerValue = units.energyValue(left).formatted()
        let outer = kcalProgress
        let inner = stepProgress
        #endif
        return VStack(spacing: 8) {
            TileHeader("Health", systemImage: "heart")
            DualProgressRing(
                outerProgress: outer,
                innerProgress: inner,
                centerValue: centerValue,
                centerLabel: "left",
                size: 90
            )
            if let stepsLine {
                Text(stepsLine)
                    .font(.custom("Geist", size: 13, relativeTo: .footnote))
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            TileHeader("Health · Today", systemImage: "heart")
            energyLeft
            Spacer(minLength: 0)
            details
        }
        .accessibilityElement(children: .combine)
    }

    private var large: some View {
        let theme = Theme.current
        let intake = model.intake
        let goals = model.goals
        return VStack(alignment: .leading, spacing: Space.s2) {
            TileHeader("Health · Today", systemImage: "heart")
            energyLeft
            details
            HStack(spacing: Space.s4) {
                macro("Protein", intake.protein, goals.protein)
                macro("Carbs", intake.carbs, goals.carbs)
            }
            Spacer(minLength: 0)
            if let workout = model.lastWorkout, Calendar.current.isDateInToday(workout.startedAt) {
                Text("\(workout.title) · \(HealthClock.minutes(workout.seconds)) · \(workout.entries.count) exercises")
                    .font(Typeface.tileDetail)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func macro(_ name: String, _ eaten: Double, _ goal: Double) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: 0) {
            Text(name).font(Typeface.tileDetail).foregroundStyle(theme.textSecondary.color)
            HStack(alignment: .firstTextBaseline, spacing: Space.s1 / 2) {
                Text("\(Int(eaten.rounded()))").font(Typeface.tileRow).monospacedDigit().foregroundStyle(theme.textPrimary.color)
                Text("/ \(Int(goal.rounded())) g").font(Typeface.tileDetail).monospacedDigit().foregroundStyle(theme.textSecondary.color)
            }
        }
    }

    @ViewBuilder
    private var details: some View {
        let theme = Theme.current
        let day = model.day
        let parts = [
            day?.steps.map { "\($0.formatted()) steps" },
            day?.sleep.map { HealthClock.duration($0.asleep) },
            day?.restingHeartRate.map { "\($0) bpm" },
        ].compactMap { $0 }
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(Typeface.tileDetail)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(2)
        } else if !model.connected {
            Text("Connect Apple Health for steps and sleep")
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(2)
        }
    }
}
