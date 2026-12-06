import SwiftUI
import TotalityCore
import TotalityUI

/// Health's Home tile (mockup screen 1). Small is today's steps, medium adds sleep, resting heart rate and
/// active energy, and large adds the day's energy and protein goals. Tiles hold no fields: a tap opens Health.
public struct HealthHomeTile: View {
    private let model: HealthModel
    private let size: TileSize

    public init(model: HealthModel, size: TileSize) {
        self.model = model
        self.size = size
    }

    public var body: some View {
        Group {
            if let steps = model.day?.steps {
                switch size {
                case .small: small(steps)
                case .medium: medium(steps)
                case .large: large(steps)
                }
            } else {
                TileQuiet("Health", line: model.connected ? "No steps yet today" : "Connect Apple Health")
            }
        }
        .tilePadding()
    }

    private func small(_ steps: Int) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s1) {
            TileHeader("Health · Steps", systemImage: "heart")
            Text(steps.formatted())
                .font(Typeface.display)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text("goal \(model.goals.steps.formatted())")
                .font(Typeface.tileDetail)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func medium(_ steps: Int) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            TileHeader("Health · Today", systemImage: "heart")
            stepsLine(steps)
            details
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func large(_ steps: Int) -> some View {
        let theme = Theme.current
        let units = model.units
        return VStack(alignment: .leading, spacing: Space.s2) {
            TileHeader("Health · Today", systemImage: "heart")
            stepsLine(steps)
            details
            Spacer(minLength: 0)
            Text("Goals: \(units.energyText(model.goals.kilocalories)) · \(Int(model.goals.protein)) g protein")
                .font(Typeface.tileDetail)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func stepsLine(_ steps: Int) -> some View {
        let theme = Theme.current
        return HStack(alignment: .firstTextBaseline, spacing: Space.s1) {
            Text(steps.formatted())
                .font(Typeface.display)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("steps")
                .font(Typeface.tileDetail)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private var details: some View {
        let theme = Theme.current
        let day = model.day
        var parts: [String] = []
        if let sleep = day?.sleep { parts.append(HealthClock.duration(sleep.asleep)) }
        if let resting = day?.restingHeartRate { parts.append("\(resting) bpm") }
        if let active = day?.activeKilocalories { parts.append("\(model.units.energyValue(active).formatted()) active \(model.units.energy.symbol)") }
        return Text(parts.joined(separator: " · "))
            .font(Typeface.tileDetail)
            .monospacedDigit()
            .foregroundStyle(theme.textSecondary.color)
            .lineLimit(2)
    }
}
