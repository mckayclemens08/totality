import SwiftUI

// The module screens of the glass canvas (2026-12-02): every module's first page has the same header (a
// glass back button, the module's name centred in the serif, one glass action) and lays its content
// out as glass cards and small stat tiles on the backdrop.

/// A module screen's header: back on the left, the title centred, the screen's actions on the right.
/// A sheet closes instead of going back: name its button Close, Cancel or Done, and it's an ✕.
public struct ModuleHeader<Trailing: View>: View {
    let title: String
    let subtitle: String?
    let onBack: (() -> Void)?
    let backTitle: String
    let isBackDisabled: Bool
    let isSmall: Bool
    let trailing: Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(
        _ title: String, subtitle: String? = nil, backTitle: String = "Home", isBackDisabled: Bool = false, isSmall: Bool = false,
        onBack: (() -> Void)?, @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.backTitle = backTitle
        self.isBackDisabled = isBackDisabled
        self.isSmall = isSmall
        self.onBack = onBack
        self.trailing = trailing()
    }

    public var body: some View {
        if typeSize.isAccessibilitySize {
            // The largest text sizes give the name its own lines, so it's never shrunk or cut off.
            VStack(spacing: Space.s2) {
                HStack(spacing: Space.s2) {
                    back
                    Spacer(minLength: 0)
                    // Beside the back button there's room for its words up to here.
                    trailing.dynamicTypeSize(...DynamicTypeSize.accessibility1)
                }
                name.multilineTextAlignment(.center)
            }
        } else {
            HStack(spacing: Space.s2) {
                HStack(spacing: Space.s2) {
                    back
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
                name
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .layoutPriority(1)
                HStack(spacing: Space.s2) {
                    Spacer(minLength: 0)
                    trailing
                }
                .frame(maxWidth: .infinity)
            }
            .frame(minHeight: Metric.headerButton)
        }
    }

    @ViewBuilder private var back: some View {
        if let onBack {
            HeaderButton(backTitle, systemImage: ["Close", "Cancel", "Done"].contains(backTitle) ? "xmark" : "chevron.left", action: onBack)
                .disabled(isBackDisabled)
        }
    }

    private var name: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(subtitle == nil && !isSmall ? Typeface.screenTitle : Typeface.headline)
                .foregroundStyle(Theme.current.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            }
        }
    }
}

extension ModuleHeader where Trailing == EmptyView {
    public init(_ title: String, backTitle: String = "Home", isBackDisabled: Bool = false, onBack: (() -> Void)?) {
        self.init(title, backTitle: backTitle, isBackDisabled: isBackDisabled, onBack: onBack) { EmptyView() }
    }
}

extension EnvironmentValues {
    /// Set by `halfSheet`: the system draws a grabber over the top of the sheet, so its header starts lower.
    @Entry var isUnderGrabber = false
}

/// How far below the top of a page or sheet its header starts.
private struct HeaderTop: ViewModifier {
    @Environment(\.isUnderGrabber) private var isUnderGrabber

    func body(content: Content) -> some View {
        content.padding(.top, isUnderGrabber ? Space.s5 : Space.s2)
    }
}

private struct FitsSheet: ViewModifier {
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .presentationDetents(height > 0 ? [.height(height + Metric.headerButton + Space.s5 + Space.s2), .large] : [.medium, .large])
            .presentationDragIndicator(.visible)
    }
}

extension View {
    /// The margins of a page or sheet that starts with a `ModuleHeader`, so every header sits at the same
    /// height.
    public func headerPageInsets() -> some View {
        padding(.horizontal, Space.s4)
            .modifier(HeaderTop())
            .padding(.bottom, Space.s4)
    }

    /// The same, opening a little taller than half when that's what shows all of it.
    public func halfSheet(_ height: PresentationDetent) -> some View {
        environment(\.isUnderGrabber, true)
            .presentationDetents([height, .large])
            .presentationDragIndicator(.visible)
    }

    /// A sheet that opens at half height and can be pulled up. Its header sits clear of the grabber.
    public func halfSheet() -> some View {
        environment(\.isUnderGrabber, true)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
    }

    /// The same sheet for one that changes its own size, or opens full height when there's no page behind it
    /// to look at.
    public func halfSheet(_ isHalf: Bool, selection: Binding<PresentationDetent>) -> some View {
        environment(\.isUnderGrabber, isHalf)
            .presentationDetents(isHalf ? [.medium, .large] : [.large], selection: selection)
            .presentationDragIndicator(isHalf ? .visible : .automatic)
    }

    /// For a sheet that `fitsSheet` sizes: the header starts clear of the grabber.
    public func underGrabber() -> some View { environment(\.isUnderGrabber, true) }

    /// Goes on what a sheet's `ScrollView` holds, padding and all. The sheet then rises only as far as that
    /// and its header need, and can still be pulled to full height.
    public func fitsSheet() -> some View { modifier(FitsSheet()) }

    /// The space above a header that isn't placed by `sheetHeader`.
    public func headerTop() -> some View { modifier(HeaderTop()) }
}

extension View {
    /// The one header every sheet has: ✕ on the left, what it is in the middle, and at most one action on the
    /// right. Goes inside the sheet's `NavigationStack`, where the system's title bar would.
    public func sheetHeader<Action: View>(
        _ title: String, close: String = "Close", isCloseDisabled: Bool = false, onClose: @escaping () -> Void,
        @ViewBuilder action: () -> Action
    ) -> some View {
        modifier(SheetHeaderLayout(title: title, close: close, isCloseDisabled: isCloseDisabled, onClose: onClose, action: action()))
    }

    public func sheetHeader(_ title: String, close: String = "Close", isCloseDisabled: Bool = false, onClose: @escaping () -> Void) -> some View {
        sheetHeader(title, close: close, isCloseDisabled: isCloseDisabled, onClose: onClose) { EmptyView() }
    }

    /// The same header for a page pushed inside a sheet or a list: a chevron that goes back.
    public func pushedHeader<Action: View>(
        _ title: String, isBackDisabled: Bool = false, @ViewBuilder action: () -> Action
    ) -> some View {
        modifier(PushedHeader(title: title, isBackDisabled: isBackDisabled, action: action()))
    }

    public func pushedHeader(_ title: String, isBackDisabled: Bool = false) -> some View {
        pushedHeader(title, isBackDisabled: isBackDisabled) { EmptyView() }
    }
}

private struct SheetHeaderLayout<Action: View>: ViewModifier {
    let title: String
    let close: String
    let isCloseDisabled: Bool
    let onClose: () -> Void
    let action: Action
    /// The height the sheet opens at, when that's less than all of the screen.
    @State private var fitted: CGFloat?

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            ModuleHeader(title, backTitle: close, isBackDisabled: isCloseDisabled, onBack: onClose, trailing: { action })
                .padding(.horizontal, Space.s4)
                .modifier(HeaderTop())
                // A sheet that isn't full has a grabber over its top.
                .transformEnvironment(\.isUnderGrabber) { if fitted != nil { $0 = true } }
                // Its buttons' shadows fall over what's under them, not behind it.
                .zIndex(1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                // What scrolls under the header softens out instead of being cut off.
                .overlay(alignment: .top) {
                    Backdrop()
                        .mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
                        .frame(height: Space.s3)
                }
        }
        .background(Backdrop())
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .modifier(FittedSheet(fitted: $fitted))
    }
}

private struct PushedHeader<Action: View>: ViewModifier {
    let title: String
    let isBackDisabled: Bool
    let action: Action
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .sheetHeader(title, close: "Back", isCloseDisabled: isBackDisabled, onClose: { dismiss() }) { action }
            .edgeSwipeBack(isBackDisabled ? nil : { dismiss() })
    }
}

/// The header of a page opened from a list, such as a doc or a file: Back, what's open in small type with a
/// line under it, and the page's buttons. The name keeps to the middle however many buttons there are.
public struct PageBar<Middle: View, Trailing: View>: View {
    let onBack: () -> Void
    let middle: Middle
    let trailing: Trailing

    public init(onBack: @escaping () -> Void, @ViewBuilder middle: () -> Middle, @ViewBuilder trailing: () -> Trailing) {
        self.onBack = onBack
        self.middle = middle()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: Space.s2) {
            HStack(spacing: 0) {
                HeaderButton("Back", systemImage: "chevron.left", action: onBack)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            middle.layoutPriority(1)
            HStack(spacing: Space.s2) {
                Spacer(minLength: 0)
                trailing
            }
            .frame(maxWidth: .infinity)
        }
        .frame(minHeight: Metric.headerButton)
    }
}

/// A page's name and one line about it, for the middle of a `PageBar`.
public struct PageBarTitle: View {
    let title: String
    let detail: String?

    public init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    public var body: some View {
        VStack(spacing: Space.hairline) {
            Text(title)
                .font(Typeface.tileRow.weight(.medium))
                .foregroundStyle(Theme.current.textPrimary.color)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .font(Typeface.tileDetail)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Puts a page's own header where the system's bar would be, at the height every module's header has.
    /// Swiping from the left edge still goes back.
    public func pageHeader(onBack: (() -> Void)?, @ViewBuilder _ header: () -> some View) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            header()
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .edgeSwipeBack(onBack)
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

    /// Where `item` falls in the whole list, for rows drawn without an index.
    public init<Item: Identifiable>(_ item: Item, in items: [Item]) {
        self = switch (items.first?.id == item.id, items.last?.id == item.id) {
        case (true, true): .only
        case (true, false): .first
        case (false, true): .last
        case (false, false): .middle
        }
    }

    var roundsTop: Bool { self == .only || self == .first }
    var roundsBottom: Bool { self == .only || self == .last }
}

extension View {
    /// A `List` row with no card of its own, such as a heading or a line of status: it starts where the
    /// cards around it start, not at the list's own margin.
    public func bareListRow() -> some View {
        listRowInsets(EdgeInsets(top: Space.s1, leading: Space.s4, bottom: Space.s1, trailing: Space.s4))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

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

extension View {
    /// A short sheet's content: it sits still while it fits, and scrolls once large text makes it taller
    /// than the sheet.
    public func fitsItsSheet() -> some View {
        ScrollView { self }
            .scrollBounceBehavior(.basedOnSize)
    }
}

/// The name above a group of rows in a `List`. A row and not a section header, which would bring the
/// system's own font and band.
public struct ListHeading: View {
    let title: String

    public init(_ title: String) { self.title = title }

    public var body: some View {
        SectionLabel(title)
            .padding(.top, Space.s3)
            .padding(.bottom, Space.s1)
            .bareListRow()
    }
}

/// The line under a group of rows in a `List`.
public struct ListNote: View {
    let text: String
    let systemImage: String?

    public init(_ text: String, systemImage: String? = nil) {
        self.text = text
        self.systemImage = systemImage
    }

    public var body: some View {
        Group {
            if let systemImage { Label(text, systemImage: systemImage) } else { Text(text) }
        }
        .font(Typeface.caption)
        .foregroundStyle(Theme.current.textSecondary.color)
        .bareListRow()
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
    @Environment(\.dynamicTypeSize) private var typeSize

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
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(0.6)
            if let detail {
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
        }
        .padding(isCompact ? Metric.tileGap : Space.s4)
        .frame(maxWidth: .infinity, minHeight: isCompact ? Space.s8 + Space.s5 : Space.s8 * 2, alignment: .topLeading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
