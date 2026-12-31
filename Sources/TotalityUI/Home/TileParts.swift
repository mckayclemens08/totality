import SwiftUI
import TotalityCore

/// Pieces the big home tiles share, so Mail and Messages draw faces, counts and buttons alike without
/// importing each other (issue 127).

/// A person on a tile: their face, a count of what's unread from them, and their first name under it.
public struct TileFace: View {
    let photo: Data?
    let name: String
    let count: Int
    let diameter: CGFloat

    public init(photo: Data?, name: String, count: Int = 0, diameter: CGFloat = Space.s7) {
        self.photo = photo
        self.name = name
        self.count = count
        self.diameter = diameter
    }

    /// A first name, or the whole of a name that's one word, such as an address.
    public static func shortName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(separator: " ").first.map(String.init) ?? trimmed
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s1) {
            PersonFace(photo: photo, name: name, diameter: diameter)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        TileCount(count)
                            .offset(x: Space.s1, y: -Space.s1)
                    }
                }
            Text(Self.shortName(name))
                .font(Typeface.micro)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
        }
        .frame(width: diameter + Space.s4)
    }
}

/// A number on the one accent colour, as on a face or a chip.
public struct TileCount: View {
    let count: Int

    public init(_ count: Int) {
        self.count = count
    }

    public var body: some View {
        let theme = Theme.current
        Text(count > 99 ? "99+" : "\(count)")
            .font(Typeface.micro)
            .monospacedDigit()
            .foregroundStyle(theme.accentOn.color)
            .padding(.horizontal, Space.s1 + Space.s1 / 2)
            .frame(minWidth: Space.s5 - Space.s1, minHeight: Space.s5 - Space.s1)
            .background(theme.accent.color, in: Capsule())
            .accessibilityHidden(true)
    }
}

/// One account's name and its unread count, on a soft chip.
public struct TileChip: View {
    let name: String
    let count: Int

    public init(_ name: String, count: Int) {
        self.name = name
        self.count = count
    }

    public var body: some View {
        GlassChip("\(name) \(count)")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name), \(count) unread")
    }
}

/// A small soft button on a tile. Put `tileControl()` on it so it hears its press.
public struct TileButton: View {
    let title: String
    let systemImage: String
    let isProminent: Bool
    let action: () -> Void

    public init(_ title: String, systemImage: String, isProminent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isProminent = isProminent
        self.action = action
    }

    public var body: some View {
        let theme = Theme.current
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(Typeface.callout)
                .foregroundStyle(isProminent ? theme.accent.color : theme.textSecondary.color)
                .lineLimit(1)
                .padding(.horizontal, Space.s3)
                .padding(.vertical, Space.s2)
                .neumorphic(.subtle, in: Capsule())
        }
        .buttonStyle(SoftPress())
    }
}

private struct IsArrangingHome: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True on Home's tiles while they're being arranged, when each has a remove button on its corner.
    public var isArrangingHome: Bool {
        get { self[IsArrangingHome.self] }
        set { self[IsArrangingHome.self] = newValue }
    }
}

/// A small icon inside a colored rounded square, matching `.sq` in the approved mockup (2026-12-26).
public struct TileIconSquare: View {
    let systemImage: String
    let color: Color
    let size: CGFloat

    public init(_ systemImage: String, color: Color, size: CGFloat = 40) {
        self.systemImage = systemImage
        self.color = color
        self.size = size
    }

    public var body: some View {
        let iconColor = Theme.current == .dark ? Color(red: 0.08, green: 0.08, blue: 0.09) : .white
        Image(systemName: systemImage)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(iconColor)
            .fixedIcon()
            .frame(width: size, height: size)
            .background(color, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Dual concentric progress ring for Health, matching the approved mockup (2026-12-26).
public struct DualProgressRing: View {
    let outerProgress: Double
    let innerProgress: Double
    let centerValue: String
    let centerLabel: String
    let size: CGFloat

    var stroke: CGFloat = Metric.ringStroke

    public init(
        outerProgress: Double,
        innerProgress: Double,
        centerValue: String,
        centerLabel: String,
        size: CGFloat = 90,
        stroke: CGFloat = Metric.ringStroke
    ) {
        self.stroke = stroke
        self.outerProgress = outerProgress
        self.innerProgress = innerProgress
        self.centerValue = centerValue
        self.centerLabel = centerLabel
        self.size = size
    }

    public var body: some View {
        let theme = Theme.current
        let innerInset = stroke + 2.5
        ZStack {
            Circle()
                .stroke(theme.clay.color.opacity(0.18), lineWidth: stroke)
            Circle()
                .trim(from: 0, to: min(max(outerProgress, 0), 1))
                .stroke(theme.ringWarm.color, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .stroke(theme.teal.color.opacity(0.18), lineWidth: stroke)
                .padding(innerInset)
            Circle()
                .trim(from: 0, to: min(max(innerProgress, 0), 1))
                .stroke(theme.teal.color, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(innerInset)
            VStack(spacing: 0) {
                Text(centerValue)
                    .font(.custom(Typeface.sans, size: size / 4.4, relativeTo: .headline).weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(centerLabel)
                    .font(.custom(Typeface.sans, size: max(11, size / 8.5), relativeTo: .caption2))
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, stroke + innerInset)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(centerValue) \(centerLabel)")
    }
}

/// The plain-case label at the top of a tile, like "Reader" or "Messages" (approved mockup, 2026-12-26).
public struct TileHeader: View {
    let title: String
    let systemImage: String
    let isTinted: Bool
    let onPhoto: Bool
    @Environment(\.isArrangingHome) private var isArranging

    public init(_ title: String, systemImage: String, isTinted: Bool = false, onPhoto: Bool = false) {
        self.title = title
        self.systemImage = systemImage
        self.isTinted = isTinted
        self.onPhoto = onPhoto
    }

    public var body: some View {
        let theme = Theme.current
        Text(title)
            .font(Typeface.tileName)
            .lineLimit(1)
            .foregroundStyle(onPhoto ? PhotoOverlay.ink.color : (isTinted ? theme.accent.color : theme.textSecondary.color))
            .padding(.leading, isArranging ? Space.s3 : 0)
            .motion(Motion.snappy, value: isArranging)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(title)
    }
}

/// A tile's quiet line when there's little or nothing to show, as on the canvas's little-content
/// boards: small, soft, and at the bottom of the tile, so the tile stays calm and never looks stretched.
public struct TileCalm: View {
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A whole tile with nothing to show yet: its label at the top and one calm line at the bottom, the
/// same in every module, as on the canvas.
public struct TileQuiet: View {
    let title: String
    let line: String

    public init(_ title: String, line: String) {
        self.title = title
        self.line = line
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            TileHeader(title, systemImage: "")
            Spacer(minLength: 0)
            TileCalm(line)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A figure on a tile, like "3" tasks or "41°": thin Geist Light, never cartoonish (owner, 2026-12-02).
public struct TileNumber: View {
    let text: String

    public init(_ text: String) {
        self.text = text
    }

    /// Whether a glance line is a figure to show big: digits with at most a unit or separator, like
    /// "12", "41°" or "7:00".
    public static func isFigure(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 6, trimmed.first?.isNumber == true else { return false }
        return trimmed.allSatisfy { $0.isNumber || "°:.,%+".contains($0) }
    }

    public var body: some View {
        Text(text)
            .font(Typeface.number)
            .monospacedDigit()
            .foregroundStyle(Theme.current.textPrimary.color)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

extension View {
    /// A tile's content inset from its edge, filling the tile from the top.
    public func tilePadding() -> some View {
        padding(Metric.tileGap)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // A tile can't grow, so past this its words would spill onto the next one. Widgets stop here too.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

}

/// A tile's list: as many rows as fit, always at the same gap and from the top, like the canvas.
/// Rows never spread to fill the tile: stretched gaps looked loose (owner, 2026-11-18).
/// A centred list sits in the middle of the space it's given, so a tile showing fewer rows than it
/// holds has no empty band at the bottom (owner, 2026-11-20).
public struct TileList<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let spacing: CGFloat
    let isCentered: Bool
    /// Lets a full-width tile end under its last row, so it has no empty band and the last row's
    /// corner nests in the tile's. Home moves the tiles below up.
    let shrinksTile: Bool
    /// With `shrinksTile`, the tile keeps room for this many rows when fewer are filled.
    let holdsRows: Int
    let sparseDetail: String?
    let row: (Item) -> Row

    public init(
        _ items: [Item],
        spacing: CGFloat = Metric.tileRowGap,
        isCentered: Bool = false,
        shrinksTile: Bool = false,
        holdsRows: Int = 0,
        sparseDetail: String? = nil,
        @ViewBuilder row: @escaping (Item) -> Row
    ) {
        self.items = items
        self.spacing = spacing
        self.isCentered = isCentered
        self.shrinksTile = shrinksTile
        self.holdsRows = holdsRows
        self.sparseDetail = sparseDetail
        self.row = row
    }

    @ViewBuilder public var body: some View {
        if let sparseDetail, items.count == 1 {
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: spacing) {
                    rows(1)
                    Spacer(minLength: Space.s1)
                    TileCalm(sparseDetail)
                }
                rows(1)
            }
        } else if shrinksTile, holdsRows > 0 {
            // A fixed number of rows: the tile is always as tall as they are.
            rows(min(items.count, holdsRows))
        } else {
            fittingRows
        }
    }

    @ViewBuilder private var fittingRows: some View {
        let list = ViewThatFits(in: .vertical) {
            ForEach(Array(stride(from: items.count, to: 0, by: -1)), id: \.self) { count in
                rows(count)
            }
        }
        if isCentered {
            list.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            list
        }
    }

    private func rows(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(items.prefix(count))) { item in
                row(item)
            }
            // Empty slots the size of a row, so the tile's height doesn't follow how many there are.
            if let first = items.first, count < holdsRows {
                ForEach(count..<holdsRows, id: \.self) { _ in
                    row(first).hidden().accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .anchorPreference(key: TileUsedKey.self, value: .bounds) { shrinksTile ? $0 : nil }
    }
}

/// Where a tile's content ends, for a tile that ends there instead of at its grid height.
struct TileUsedKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// The height each shrinking tile needs, measured from its top: its content plus the bottom padding.
struct TileNeedsKey: PreferenceKey {
    static let defaultValue: [ModuleID: CGFloat] = [:]
    static func reduce(value: inout [ModuleID: CGFloat], nextValue: () -> [ModuleID: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Calendar and Clock use the same compact hour cycle, in the displayed time zone.
public enum HomeTime {
    public static func compact(_ date: Date, in calendar: Calendar) -> String {
        let style = Date.FormatStyle(
            locale: calendar.locale ?? .autoupdatingCurrent,
            calendar: calendar,
            timeZone: calendar.timeZone
        ).hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits)
        let text = date.formatted(style)
        if text.first == "0", text.dropFirst().first?.isNumber == true {
            return String(text.dropFirst())
        }
        return text
    }
}
