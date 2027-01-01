import SwiftUI

extension View {
    /// Follows the theme chosen on this device.
    public func followsTheme() -> some View {
        modifier(FollowsTheme())
    }
}

private struct FollowsTheme: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let store = ThemeStore.shared
        content
            .tint(store.palette.accent.color)
            .toggleStyle(GlassToggleStyle())
            .preferredColorScheme(store.choice == .system ? nil : (store.isDark ? .dark : .light))
            .onChange(of: colorScheme, initial: true) { _, scheme in
                if store.choice == .system { store.systemIsDark = scheme == .dark }
            }
            .onChange(of: store.choice) { _, choice in
                if choice == .system { store.systemIsDark = colorScheme == .dark }
            }
    }
}

/// Picks the whole app's theme with 3 visual preview cards matching the approved mockup (ACC-12).
/// The choice stays on this device.
public struct ThemePickerView: View {
    private let store: ThemeStore

    public init(store: ThemeStore = .shared) {
        self.store = store
    }

    public var body: some View {
        ThemePickerCards(store: store)
            .padding(Space.s4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Backdrop())
            .pushedHeader("Appearance")
    }
}

/// Compact bottom sheet presenting the 3 Appearance previews over the dimmed Account screen (ACC-12).
public struct ThemePickerSheet: View {
    private let store: ThemeStore
    private let onClose: () -> Void

    public init(store: ThemeStore = .shared, onClose: @escaping () -> Void) {
        self.store = store
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: Space.s4) {
            ZStack {
                Text("Appearance")
                    .font(Typeface.screenTitle)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                HStack {
                    HeaderButton("Close", systemImage: "xmark", action: onClose)
                    Spacer(minLength: 0)
                }
            }
            ThemePickerCards(store: store)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s4)
        .padding(.bottom, Space.s5)
        .background(Backdrop().ignoresSafeArea())
        .presentationDetents([.height(290), .medium])
        .presentationDragIndicator(.visible)
    }
}

private struct ThemePickerCards: View {
    let store: ThemeStore

    var body: some View {
        let order: [ThemeChoice] = [.light, .dark, .system]
        HStack(spacing: Space.s3) {
            ForEach(order) { choice in
                ThemePreviewCard(choice: choice, isChosen: store.choice == choice) {
                    Haptics.play(.toggle)
                    withMotion(Motion.smooth) { store.choice = choice }
                }
            }
        }
    }
}

private struct ThemePreviewCard: View {
    let choice: ThemeChoice
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        Button(action: action) {
            VStack(spacing: Space.s2) {
                swatch
                    .frame(height: 130)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(
                            isChosen ? theme.accent.color : theme.glassEdge,
                            lineWidth: isChosen ? 2 : Space.hairline
                        )
                    }
                    .shadow(color: theme.shadowDark.color, radius: 10, x: 0, y: 6)
                Text(choice.name)
                    .font(Typeface.callout)
                    .foregroundStyle(isChosen ? theme.textPrimary.color : theme.textSecondary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel("\(choice.name), \(choice.detail)")
        .accessibilityAddTraits(isChosen ? [.isSelected] : [])
    }

    @ViewBuilder private var swatch: some View {
        switch choice {
        case .light:
            LinearGradient(
                colors: [Color(red: 1, green: 1, blue: 1), Color(red: 0.886, green: 0.886, blue: 0.898)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .dark:
            LinearGradient(
                colors: [Color(red: 0.149, green: 0.149, blue: 0.165), Color(red: 0.039, green: 0.039, blue: 0.043)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .system:
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.945, green: 0.945, blue: 0.953), location: 0.49),
                    .init(color: Color(red: 0.082, green: 0.082, blue: 0.090), location: 0.51),
                ],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }
}
