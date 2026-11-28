import SwiftUI
import TotalityUI

/// Device preferences for reflowable reading views. These values contain no library content.
public struct ReadingTypography: Equatable, Sendable {
    static let fontKey = "reader.typography.fontScale"
    static let lineKey = "reader.typography.lineHeight"
    static let widthKey = "reader.typography.columnWidth"

    static let fontRange = 0.8...1.8
    static let lineRange = 1.2...2.2
    static let widthRange = 360.0...900.0
    static let defaults = ReadingTypography(fontScale: 1, lineHeight: 1.6, columnWidth: 640)

    public let fontScale: Double
    public let lineHeight: Double
    public let columnWidth: Double

    public init(fontScale: Double, lineHeight: Double, columnWidth: Double) {
        self.fontScale = Self.clamped(fontScale, to: Self.fontRange, fallback: 1)
        self.lineHeight = Self.clamped(lineHeight, to: Self.lineRange, fallback: 1.6)
        self.columnWidth = Self.clamped(columnWidth, to: Self.widthRange, fallback: 640)
    }

    public init(store: UserDefaults = .standard) {
        self.init(
            fontScale: store.object(forKey: Self.fontKey) as? Double ?? Self.defaults.fontScale,
            lineHeight: store.object(forKey: Self.lineKey) as? Double ?? Self.defaults.lineHeight,
            columnWidth: store.object(forKey: Self.widthKey) as? Double ?? Self.defaults.columnWidth
        )
    }

    public func save(to store: UserDefaults = .standard) {
        store.set(fontScale, forKey: Self.fontKey)
        store.set(lineHeight, forKey: Self.lineKey)
        store.set(columnWidth, forKey: Self.widthKey)
    }

    private static func clamped(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }
}

struct ReadingTypographySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var fontScale: Double
    @State private var lineHeight: Double
    @State private var columnWidth: Double

    init() {
        let settings = ReadingTypography()
        _fontScale = State(initialValue: settings.fontScale)
        _lineHeight = State(initialValue: settings.lineHeight)
        _columnWidth = State(initialValue: settings.columnWidth)
    }

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack {
                Text("Reading typography").font(Typeface.title)
                Spacer()
                HeaderPill("Done", isProminent: true) {
                    settings.save()
                    dismiss()
                }
            }
            setting("Font size", value: $fontScale, range: ReadingTypography.fontRange,
                    display: fontScale.formatted(.percent.precision(.fractionLength(0))))
            setting("Line height", value: $lineHeight, range: ReadingTypography.lineRange,
                    display: lineHeight.formatted(.number.precision(.fractionLength(1))))
            setting("Reading width", value: $columnWidth, range: ReadingTypography.widthRange,
                    display: "\(columnWidth.formatted(.number.precision(.fractionLength(0)))) pt")
        }
        .font(Typeface.body)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .padding(Space.s5)
        .frame(minWidth: Space.s8 * 4, idealWidth: Space.s8 * 6)
        .background(theme.bg.color)
    }

    private func setting(_ name: String, value: Binding<Double>, range: ClosedRange<Double>, display: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            HStack {
                Text(name)
                Spacer()
                Text(display).foregroundStyle(Theme.current.textSecondary.color)
            }
            .accessibilityHidden(true)
            Slider(value: value, in: range)
                .accessibilityLabel(name)
                .accessibilityValue(display)
        }
    }

    private var settings: ReadingTypography {
        ReadingTypography(fontScale: fontScale, lineHeight: lineHeight, columnWidth: columnWidth)
    }
}
