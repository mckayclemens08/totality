import SwiftUI
import TotalityCore

private struct PhotoCopySaverKey: EnvironmentKey {
    static let defaultValue: (any PhotoCopySaver)? = nil
}

extension EnvironmentValues {
    public var photoCopySaver: (any PhotoCopySaver)? {
        get { self[PhotoCopySaverKey.self] }
        set { self[PhotoCopySaverKey.self] = newValue }
    }
}

public struct PhotoCopyControls: View {
    let state: PhotoCopyState?
    let save: () -> Void

    public init(state: PhotoCopyState?, save: @escaping () -> Void) {
        self.state = state
        self.save = save
    }

    public var body: some View {
        VStack(spacing: Space.s2) {
            switch state {
            case .saving?:
                ProgressView("Saving to Totality Photos…")
            case .saved?:
                Label("Saved to Totality Photos", systemImage: "checkmark")
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.success.color)
                    .padding(.horizontal, Space.s4)
                    .frame(minHeight: Metric.headerButton)
                    .neumorphic(.raised, in: Capsule())
            case .unavailable?:
                EmptyView()
            case .failed?, nil:
                if state == .failed {
                    Text("This photo couldn’t be saved. Try again.")
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.danger.color)
                }
                ViewThatFits(in: .horizontal) {
                    HeaderPill("Save to Totality Photos", systemImage: "arrow.down.to.line", isProminent: true, action: save)
                    HeaderPill("Save to Totality Photos", isProminent: true, expands: true, action: save)
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        .motion(Motion.snappy, value: state)
        .accessibilityElement(children: .contain)
    }
}
