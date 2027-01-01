import SwiftUI
import TotalityUI

/// Every city the iPhone knows, searched on the device.
struct CityPicker: View {
    let onDone: (CityList.Choice?) -> Void
    @State private var query = ""

    var body: some View {
        let theme = Theme.current
        let found = CityList.search(query)
        NavigationStack {
            VStack(spacing: 0) {
                SearchBox("City or region", text: $query)
                    .padding([.horizontal, .top], Space.s4)
                Text("Your cities are encrypted on this iPhone before they sync.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding([.horizontal, .top], Space.s4)
                List(found) { choice in
                    Button {
                        onDone(choice)
                    } label: {
                        VStack(alignment: .leading, spacing: Space.s1 / 2) {
                            Text(choice.name).foregroundStyle(theme.textPrimary.color)
                            Text(choice.region).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .glassGroupRow(GlassGroupPosition(choice, in: found))
                }
                .contentMargins(.top, Space.s4, for: .scrollContent)
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            .background(Backdrop())
            .sheetHeader("Add a city", close: "Cancel", onClose: { onDone(nil) })
        }
        .tint(theme.accent.color)
    }
}
