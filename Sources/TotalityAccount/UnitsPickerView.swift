import SwiftUI
import TotalityCore
import TotalityUI

/// One shared Units setting for Weather, Hiking, and Health (Account → Units, approved mockup).
/// Saves to the device defaults and notifies every module immediately.
public struct UnitsPickerView: View {
    private let defaults: UserDefaults
    @State private var units: AppUnits

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        _units = State(initialValue: AppUnits.stored(in: defaults))
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                GlassGroup {
                    unitRow("Distance", value: units.distance.title) {
                        Picker("Distance", selection: $units.distance) {
                            ForEach(AppUnits.Distance.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    unitRow("Temperature", value: units.temperature.title) {
                        Picker("Temperature", selection: $units.temperature) {
                            ForEach(AppUnits.Temperature.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    unitRow("Weight", value: units.weight.symbol) {
                        Picker("Weight", selection: $units.weight) {
                            ForEach(AppUnits.Weight.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    unitRow("Wind", value: units.wind.title) {
                        Picker("Wind", selection: $units.wind) {
                            ForEach(AppUnits.Wind.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }
                Text("Applies across Weather, Hiking, and Health on this iPhone.")
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Backdrop())
        .pushedHeader("Units")
        .onChange(of: units) { _, next in
            Haptics.play(.toggle)
            next.store(in: defaults)
        }
    }

    private func unitRow<P: View>(_ title: String, value: String, @ViewBuilder picker: () -> P) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Text(title)
                .font(Typeface.tileRow)
                .foregroundStyle(theme.textPrimary.color)
            Spacer(minLength: Space.s2)
            Menu {
                picker()
            } label: {
                HStack(spacing: Space.s1) {
                    Text(value)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.textTertiary.color)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, Space.s2)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(title), \(value)")
        }
        .frame(minHeight: Metric.headerButton)
        .padding(.vertical, Space.s1)
    }
}
