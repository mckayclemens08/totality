import SwiftUI
import TotalityUI

/// More, Offline: what opens without a connection, what doesn't, and the room opened Drive files may take.
struct ReaderOfflineSheet: View {
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Offline", backTitle: "Close", onBack: { dismiss() })
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            List {
                Group {
                    ListHeading("Works offline")
                    Text("Your library on this iPhone").glassGroupRow(.first)
                    Text("Drive files you’ve opened and that are still kept").glassGroupRow(.last)
                    ListHeading("Needs a connection")
                    Text("Other Drive files").glassGroupRow(.first)
                    Text("Saving changes to Drive").glassGroupRow(.middle)
                    Text("Searching Drive").glassGroupRow(.last)
                }
                if let drive = model.drive, drive.isAvailable { DriveCacheSection(model: drive) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .font(Typeface.body)
        }
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop())
    }
}
