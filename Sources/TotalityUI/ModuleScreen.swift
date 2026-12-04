import SwiftUI

// The module screens of the glass canvas (2026-12-02): every module's first page has the same header (a
// glass back button, the module's name centred in the serif, one glass action) and lays its content
// out as glass cards and small stat tiles on the backdrop.

/// A module screen's header: back on the left, the title centred, the screen's actions on the right.
public struct ModuleHeader<Trailing: View>: View {
    let title: String
    let onBack: (() -> Void)?
    let backTitle: String
    let trailing: Trailing

    public init(
        _ title: String, backTitle: String = "Home", onBack: (() -> Void)?,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.backTitle = backTitle
        self.onBack = onBack
        self.trailing = trailing()
    }

    public var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                if let onBack {
                    HeaderButton(backTitle, systemImage: "chevron.left", action: onBack)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            Text(title)
                .font(Typeface.screenTitle)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: Space.s2) {
                Spacer(minLength: 0)
                trailing
            }
            .frame(maxWidth: .infinity)
        }
        .frame(minHeight: Metric.headerButton)
    }
}

extension ModuleHeader where Trailing == EmptyView {
    public init(_ title: String, backTitle: String = "Home", onBack: (() -> Void)?) {
        self.init(title, backTitle: backTitle, onBack: onBack) { EmptyView() }
    }
}

/// Rows that sit together in one glass card, as the canvas groups a module's list.
public struct GlassGroup<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// Where a row sits in a `GlassGroup` drawn inside a `List`, which can't wrap its rows in one card.
public enum GlassGroupPosition: Sendable {
    case only, first, middle, last

    public init(index: Int, count: Int) {
        switch (index, count) {
        case (_, ...1): self = .only
        case (0, _): self = .first
        case (count - 1, _): self = .last
        default: self = .middle
        }
    }

    var roundsTop: Bool { self == .only || self == .first }
    var roundsBottom: Bool { self == .only || self == .last }
}

extension View {
    /// A `List` row's share of one glass card: the rows of a section join into a single card, rounded
    /// only at its top and bottom, with the light edge only on the outside.
    public func glassGroupRow(_ position: GlassGroupPosition) -> some View {
        listRowBackground(GlassGroupSlice(position: position).padding(.horizontal, Space.s4))
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(
                // Every row keeps room above and below, so icons never touch (flat tile content rule).
                top: position.roundsTop ? Space.s3 : Space.s1 + Space.s1 / 2, leading: Space.s4 * 2,
                bottom: position.roundsBottom ? Space.s3 : Space.s1 + Space.s1 / 2, trailing: Space.s4 * 2
            ))
    }
}

private struct GlassGroupSlice: View {
    let position: GlassGroupPosition

    var body: some View {
        let theme = Theme.current
        let radius = Radius.tile
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: position.roundsTop ? radius : 0, bottomLeadingRadius: position.roundsBottom ? radius : 0,
            bottomTrailingRadius: position.roundsBottom ? radius : 0, topTrailingRadius: position.roundsTop ? radius : 0,
            style: .continuous
        )
        // No sheen: each slice is only one row tall, so a sheen would stop in a hard line at the next row.
        shape.fill(theme.surface.color.opacity(theme.glassFill))
            .overlay { SliceEdge(position: position, radius: radius).stroke(theme.glassEdge, lineWidth: Space.hairline) }
    }
}

/// The outside edge of one slice: its sides, plus the rounded top or bottom where the card ends.
private struct SliceEdge: Shape {
    let position: GlassGroupPosition
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let top = position.roundsTop ? radius : 0
        let bottom = position.roundsBottom ? radius : 0
        // Left side, bottom to top, then over the top if this slice starts the card.
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - bottom))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + top))
        if position.roundsTop {
            path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + radius), control: CGPoint(x: rect.maxX, y: rect.minY))
        } else {
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottom))
        if position.roundsBottom {
            path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
        }
        return path
    }
}

/// A small glass tile with a label, a big light number or word, and a line under it, such as Mail's
/// unread count.
public struct StatTile: View {
    let label: String
    let value: Text
    let valueFont: Font
    let detail: String?
    let isCompact: Bool

    public init(_ label: String, value: String, detail: String? = nil, isNumber: Bool = true) {
        self.label = label
        self.value = Text(value)
        self.valueFont = isNumber ? Typeface.statNumber : Typeface.tileRow
        self.detail = detail
        self.isCompact = false
    }

    /// A short stat tile for a grid of live readings, with inline units where needed.
    public init(_ label: String, compactValue: Text, emphasized: Bool = false) {
        self.label = label
        self.value = compactValue.monospacedDigit()
        self.valueFont = emphasized ? Typeface.number : Typeface.statNumber
        self.detail = nil
        self.isCompact = true
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(label.uppercased())
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .foregroundStyle(theme.textSecondary.color)
            value
                .font(valueFont)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let detail {
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(2)
            }
        }
        .padding(isCompact ? Metric.tileGap : Space.s4)
        .frame(maxWidth: .infinity, minHeight: isCompact ? Space.s8 + Space.s5 : Space.s8 * 2, alignment: .topLeading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A small glass chip with a word or two, like "Week 49" or "in 40 min" on the canvas.
public struct GlassChip: View {
    let text: String
    let showsStatusDot: Bool
    let wraps: Bool

    public init(_ text: String, showsStatusDot: Bool = false, wraps: Bool = false) {
        self.text = text
        self.showsStatusDot = showsStatusDot
        self.wraps = wraps
    }

    public var body: some View {
        let theme = Theme.current
        HStack(spacing: Metric.tileBleed) {
            if showsStatusDot {
                Circle()
                    .fill(theme.textPrimary.color)
                    .frame(width: Metric.tileBleed, height: Metric.tileBleed)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(Typeface.micro)
                .monospacedDigit()
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(wraps ? nil : 1)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: wraps)
        }
        .padding(.horizontal, Metric.tileItemGap)
        .padding(.vertical, wraps ? Space.s1 : 0)
        .frame(minHeight: Space.s5)
        .background(theme.textPrimary.color.opacity(Glass.chip), in: Capsule())
    }
}
