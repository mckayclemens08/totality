import SwiftUI
import TotalityUI

/// Device preferences for reflowable reading views. These values contain no library content.
public struct ReadingTypography: Equatable, Sendable {
    public enum Face: String, CaseIterable, Sendable {
        case serif = "Geist Serif", sans = "Geist", original = "Book default"
        var css: String {
            switch self {
            case .serif: "'Geist Serif', Georgia, serif"
            case .sans: "'Geist', -apple-system, sans-serif"
            case .original: ""
            }
        }
    }
    /// The app's process-registered fonts aren't visible to WebKit's separate process.
    static let embeddedFaces: [Face: String] = {
        guard let folder = BundledFonts.folder else { return [:] }
        var css: [Face: String] = [:]
        for face in [Face.serif, .sans] {
            let file = face == .serif ? "GeistSerif-Regular.ttf" : "Geist-Regular.ttf"
            if let data = try? Data(contentsOf: folder.appendingPathComponent(file)) {
                css[face] = "@font-face{font-family:'\(face.rawValue)';src:url(data:font/ttf;base64,\(data.base64EncodedString())) format('truetype')}"
            }
        }
        return css
    }()
    static let faceKey = "reader.typography.face"
    static let fontKey = "reader.typography.fontScale"
    static let lineKey = "reader.typography.lineHeight"
    static let widthKey = "reader.typography.columnWidth"

    static let fontRange = 0.8...1.8
    static let lineRange = 1.2...2.2
    static let widthRange = 260.0...900.0
    static let defaults = ReadingTypography(fontScale: 1, lineHeight: 1.6, columnWidth: 640)

    public let face: Face
    public let fontScale: Double
    public let lineHeight: Double
    public let columnWidth: Double

    public init(fontScale: Double, lineHeight: Double, columnWidth: Double, face: Face = .serif) {
        self.face = face
        self.fontScale = Self.clamped(fontScale, to: Self.fontRange, fallback: 1)
        self.lineHeight = Self.clamped(lineHeight, to: Self.lineRange, fallback: 1.6)
        self.columnWidth = Self.clamped(columnWidth, to: Self.widthRange, fallback: 640)
    }

    public init(store: UserDefaults = .standard) {
        self.init(
            fontScale: store.object(forKey: Self.fontKey) as? Double ?? Self.defaults.fontScale,
            lineHeight: store.object(forKey: Self.lineKey) as? Double ?? Self.defaults.lineHeight,
            columnWidth: store.object(forKey: Self.widthKey) as? Double ?? Self.defaults.columnWidth,
            face: Face(rawValue: store.string(forKey: Self.faceKey) ?? "") ?? .serif
        )
    }

    public func save(to store: UserDefaults = .standard) {
        store.set(face.rawValue, forKey: Self.faceKey)
        store.set(fontScale, forKey: Self.fontKey)
        store.set(lineHeight, forKey: Self.lineKey)
        store.set(columnWidth, forKey: Self.widthKey)
    }

    private static func clamped(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
    }
}

struct ReadingTypographySheet: View {
    /// A book also chooses between pages and scrolling.
    var isBook = false

    @Environment(\.dismiss) private var dismiss
    @AppStorage(ReadingTypography.faceKey) private var face = ReadingTypography.Face.serif
    @AppStorage(ReadingTypography.fontKey) private var fontScale = ReadingTypography.defaults.fontScale
    @AppStorage(ReadingTypography.lineKey) private var lineHeight = ReadingTypography.defaults.lineHeight
    @AppStorage(ReadingTypography.widthKey) private var columnWidth = ReadingTypography.defaults.columnWidth
    @AppStorage(BookPage.scrollKey) private var scrolls = false
    @AppStorage(BookPage.plainTextKey) private var plainText = false

    var body: some View {
        let theme = Theme.current
        PageScroll {
            VStack(alignment: .leading, spacing: Space.s3) {
                HStack(spacing: Space.s3) {
                    Text("A").font(Typeface.caption).accessibilityHidden(true)
                    Slider(value: $fontScale, in: ReadingTypography.fontRange)
                        .accessibilityLabel("Font size")
                        .accessibilityValue(fontScale.formatted(.percent.precision(.fractionLength(0))))
                    Text("A").font(Typeface.title).accessibilityHidden(true)
                }
                .padding(Space.s4)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                setting("Width", value: $columnWidth, range: ReadingTypography.widthRange,
                        display: "\(columnWidth.formatted(.number.precision(.fractionLength(0)))) pt")
                setting("Line height", value: $lineHeight, range: ReadingTypography.lineRange,
                        display: lineHeight.formatted(.number.precision(.fractionLength(1))))
                if isBook, !plainText {
                    HStack(spacing: Space.s2) {
                        HeaderPill("Pages", isProminent: !scrolls) { scrolls = false }
                            .accessibilityAddTraits(scrolls ? [] : [.isSelected])
                        HeaderPill("Scroll", isProminent: scrolls) { scrolls = true }
                            .accessibilityAddTraits(scrolls ? [.isSelected] : [])
                    }
                }
                if isBook, !plainText {
                    Menu {
                        Picker("Font", selection: $face) {
                            ForEach(ReadingTypography.Face.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        HStack {
                            Text("Font")
                            Spacer()
                            Text(face.rawValue).foregroundStyle(theme.textSecondary.color)
                        }
                        .padding(Space.s4)
                        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(Space.s4)
            .fitsSheet()
        }
        .font(Typeface.body)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .sheetHeader("Text", onClose: { dismiss() })
        .underGrabber()
    }

    private func setting(_ name: String, value: Binding<Double>, range: ClosedRange<Double>, display: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(name)
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
                .accessibilityHidden(true)
            Slider(value: value, in: range)
                .accessibilityLabel(name)
                .accessibilityValue(display)
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    }
}
