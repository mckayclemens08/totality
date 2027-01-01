import SwiftUI
import TotalityUI

/// A short number typed in place, such as a set's weight or reps. Raised, never sunken.
struct HealthNumberField: View {
    let prompt: String
    @Binding var text: String
    var decimals = true
    /// The whole box, so a column heading of the same width sits right over it.
    var width: CGFloat = Self.wide
    @Environment(\.dynamicTypeSize) private var typeSize

    static let wide = Space.s8 + Space.s4
    static let narrow = Space.s8

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.current.textTertiary.color))
            .font(Typeface.body)
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .foregroundStyle(Theme.current.textPrimary.color)
            #if os(iOS)
            .keyboardType(decimals ? .decimalPad : .numberPad)
            #endif
            .textFieldStyle(.plain)
            .padding(.horizontal, Space.s1)
            // At the largest text sizes nothing sits over it, and its number needs the room.
            .frame(minWidth: width, maxWidth: typeSize.isAccessibilitySize ? .infinity : width, minHeight: Metric.headerButton)
            .neumorphic(.raised, in: Capsule())
    }
}

/// A plain line of secondary text that wraps.
struct HealthNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A number and its small label, side by side in a row of three.
struct HealthFigure: View {
    let value: String
    let label: String

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s1 / 2) {
            Text(value)
                .font(Typeface.statNumber)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

enum HealthNumbers {
    /// Reads a number typed with either a point or a comma.
    static func parse(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }
}

extension String {
    /// "Today", from "today", for a relative date at the start of a line.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

extension HealthClock {
    /// "7:12", for a tile.
    static func hoursMinutes(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }
}

/// "Deleted “Granola” · Undo · 5s", while a food of the person's own can still be kept.
struct ForgetFoodBar: View {
    let model: HealthModel

    var body: some View {
        if model.held.message != nil {
            HeldUndoBar(model.held)
                .padding(.horizontal, Space.s4)
        } else if let pending = model.forgetting {
            UndoBar("Deleted “\(pending.food.name)”", until: pending.until) { model.undoForget() }
                .padding(.horizontal, Space.s4)
        }
    }
}
