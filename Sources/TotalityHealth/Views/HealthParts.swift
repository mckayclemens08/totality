import SwiftUI
import TotalityUI

/// A small capital label over a section, as on the mockup.
struct HealthSectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(Typeface.tileLabel)
            .tracking(Typeface.tileLabelTracking)
            .foregroundStyle(Theme.current.textSecondary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Space.s2)
    }
}

/// A short number typed in place, such as a set's weight or reps. Raised, never sunken.
struct HealthNumberField: View {
    let prompt: String
    @Binding var text: String
    var decimals = true
    var width: CGFloat = Space.s8

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.current.textTertiary.color))
            .font(Typeface.body)
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .foregroundStyle(Theme.current.textPrimary.color)
            #if os(iOS)
            .keyboardType(decimals ? .decimalPad : .numberPad)
            #endif
            .frame(width: width)
            .padding(.vertical, Space.s1)
            .raisedField()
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
        VStack(alignment: .leading, spacing: 2) {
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
