import SwiftUI
import TotalityCore
import TotalityUI

/// Encrypted on-device snapshot copy of Health's small ring Home card (HOME-17).
/// Preserves `storedHomeGlance`'s privacy rule: only user-entered energy intake is stored, never HealthKit steps.
public struct HealthHomeCopy: Codable, Equatable, Sendable {
    public let outerProgress: Double
    public let innerProgress: Double
    public let centerValue: String
    public let centerLabel: String
    public let stepsLine: String?

    public init(
        outerProgress: Double,
        innerProgress: Double,
        centerValue: String,
        centerLabel: String,
        stepsLine: String? = nil
    ) {
        self.outerProgress = outerProgress
        self.innerProgress = innerProgress
        self.centerValue = centerValue
        self.centerLabel = centerLabel
        self.stepsLine = stepsLine
    }
}

/// Shared small Health ring card used by both live `HealthHomeTile` and saved `SavedHealthHomeTile`.
struct HealthSmallCard: View {
    let copy: HealthHomeCopy

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 8) {
            TileHeader("Health", systemImage: "heart")
            DualProgressRing(
                outerProgress: copy.outerProgress,
                innerProgress: copy.innerProgress,
                centerValue: copy.centerValue,
                centerLabel: copy.centerLabel,
                size: 90
            )
            if let stepsLine = copy.stepsLine {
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
}

/// Saved Health Home tile rendering the exact live ring card while live Health loads.
public struct SavedHealthHomeTile: View {
    private let copy: HealthHomeCopy

    public init(copy: HealthHomeCopy) {
        self.copy = copy
    }

    public var body: some View {
        HealthSmallCard(copy: copy)
            .tilePadding()
    }
}

extension HealthModel {
    /// Only persists user-entered nutrition energy (never HealthKit steps/sleep/heart rate).
    public var storedHomeCopy: HealthHomeCopy? {
        guard phase == .ready, intake.kilocalories > 0 else { return nil }
        let kcalGoal = max(goals.kilocalories, 1)
        let kcalProgress = min(max(intake.kilocalories / kcalGoal, 0), 1)
        return HealthHomeCopy(
            outerProgress: kcalProgress,
            innerProgress: 0,
            centerValue: units.energyValue(max(kilocaloriesLeft, 0)).formatted(),
            centerLabel: "left",
            stepsLine: nil
        )
    }
}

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
        let kcalGoal = max(model.goals.kilocalories, 1)
        let kcalProgress = min(max(model.intake.kilocalories / kcalGoal, 0), 1)
        let stepGoal = 10_000.0
        let stepsCount = model.day?.steps
        let stepProgress = stepsCount.map { min(max(Double($0) / stepGoal, 0), 1) } ?? 0
        let stepsLine = stepsCount.map { "\($0.formatted()) steps" }
        let centerValue = model.units.energyValue(left).formatted()
        return HealthSmallCard(
            copy: HealthHomeCopy(
                outerProgress: kcalProgress,
                innerProgress: stepProgress,
                centerValue: centerValue,
                centerLabel: "left",
                stepsLine: stepsLine
            )
        )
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
