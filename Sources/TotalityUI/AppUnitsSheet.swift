import SwiftUI
import TotalityCore

/// The one units choice Weather, Hiking and Health share, saved on this device as soon as it's picked.
public struct AppUnitsSheet: View {
    private let defaults: UserDefaults
    private let onDone: () -> Void
    @State private var units: AppUnits

    public init(defaults: UserDefaults, onDone: @escaping () -> Void) {
        self.defaults = defaults
        self.onDone = onDone
        _units = State(initialValue: AppUnits.stored(in: defaults))
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                GlassGroup {
                    VStack(spacing: Space.s2) {
                        ChoiceRow("Temperature", AppUnits.Temperature.allCases, selection: $units.temperature) { $0.title }
                        ChoiceRow("Wind", AppUnits.Wind.allCases, selection: $units.wind) { $0.title }
                        ChoiceRow("Distance", AppUnits.Distance.allCases, selection: $units.distance) { $0.title }
                        ChoiceRow("Weight", AppUnits.Weight.allCases, selection: $units.weight) { $0.symbol }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Units", close: "Done", onClose: onDone)
        }
        .onChange(of: units) {
            units.store(in: defaults)
        }
    }
}
