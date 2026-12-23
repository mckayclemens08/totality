import SwiftUI

/// A setting picked from a menu: its name on the left, the choice on the right. Outside a list the system's own
/// menu picker shows only the choice, so nobody can tell what it's for.
public struct PickerRow<Value: Hashable, Choices: View>: View {
    private let name: String
    @Binding private var selection: Value
    private let choices: Choices

    public init(_ name: String, selection: Binding<Value>, @ViewBuilder choices: () -> Choices) {
        self.name = name
        _selection = selection
        self.choices = choices()
    }

    public var body: some View {
        HStack(spacing: Space.s2) {
            Text(name)
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .accessibilityHidden(true)
            Spacer(minLength: Space.s2)
            Picker(name, selection: $selection) { choices }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(Theme.current.textSecondary.color)
                // The system insets its menu button; the choice ends where the row does.
                .padding(.trailing, -Space.s3)
        }
        .frame(minHeight: Metric.headerButton)
    }
}
