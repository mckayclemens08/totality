import SwiftUI
import TotalityCore

/// The home page: a dashboard of tiles. The arrangement is
/// saved on this device.
public struct HomeView: View {
    private let modules: [ModuleEntry]
    private let glances: [ModuleID: ModuleGlance]
    private let bigTile: (ModuleID, TileSize) -> AnyView?
    private let lineLink: (ModuleID, Int) -> (@MainActor () -> Void)?
    private let onOpen: (ModuleID) -> Void
    private let onSearch: () -> Void
    private let onAsk: (() -> Void)?
    private let onAccount: (() -> Void)?
    private let onActivity: (() -> Void)?
    /// Modules taken off Home. Their data stays, and links to them still open them.
    private let removed: Set<ModuleID>
    private let onRemove: (ModuleID) -> Void
    private let onRestore: (ModuleID) -> Void
    private let onLayoutChanged: ((Data) -> Void)?
    /// The row of group pills under the date, when there's one (Groups, mockup screen 1).
    private let groupBar: AnyView?
    private let onOutbox: (() -> Void)?
    /// Cards that need something from the person, between the greeting and the tiles.
    private let notices: AnyView?
    /// In place of the time of day, for someone back on a new phone.
    private let greeting: String?
    /// A group opened from its pill, shown in place of the greeting and tiles.
    private let groupScreen: AnyView?
    /// Pulling down fetches what's new, on Home and on an open group.
    private let onRefresh: (() async -> Void)?
    private let onLeaveGroup: (() -> Void)?
    // Module names and sizes, never content.
    @AppStorage("home.layout") private var savedLayout = Data()
    @State private var isEditing = false
    @State private var adding = false
    /// The pill bar is frosted at the top of Home and while scrolling back up, and clear while scrolling down.
    @State private var pillFrosted = true
    @State private var lastScroll: CGFloat = 0

    private static let topBarHeight = Space.s4 + Metric.headerButton
    private static let topID = "home.top"

    public init(
        modules: [ModuleEntry] = ModuleEntry.onHome,
        glances: [ModuleID: ModuleGlance] = [:],
        bigTile: @escaping (ModuleID, TileSize) -> AnyView? = { _, _ in nil },
        lineLink: @escaping (ModuleID, Int) -> (@MainActor () -> Void)? = { _, _ in nil },
        removed: Set<ModuleID> = [],
        onRemove: @escaping (ModuleID) -> Void = { _ in },
        onRestore: @escaping (ModuleID) -> Void = { _ in },
        onLayoutChanged: ((Data) -> Void)? = nil,
        groupBar: AnyView? = nil,
        groupScreen: AnyView? = nil,
        notices: AnyView? = nil,
        greeting: String? = nil,
        onRefresh: (() async -> Void)? = nil,
        onLeaveGroup: (() -> Void)? = nil,
        onOutbox: (() -> Void)? = nil,
        onOpen: @escaping (ModuleID) -> Void,
        onSearch: @escaping () -> Void = {},
        onAsk: (() -> Void)? = nil,
        onAccount: (() -> Void)? = nil,
        onActivity: (() -> Void)? = nil
    ) {
        self.onActivity = onActivity
        self.onAsk = onAsk
        self.onAccount = onAccount
        self.removed = removed
        self.onRemove = onRemove
        self.onRestore = onRestore
        self.onLayoutChanged = onLayoutChanged
        self.groupBar = groupBar
        self.onOutbox = onOutbox
        self.groupScreen = groupScreen
        self.notices = notices
        self.greeting = greeting
        self.onRefresh = onRefresh
        self.onLeaveGroup = onLeaveGroup
        self.modules = modules
        self.glances = glances
        self.bigTile = bigTile
        self.lineLink = lineLink
        self.onOpen = onOpen
        self.onSearch = onSearch
    }

    private var layout: Binding<HomeLayout> {
        Binding { [removed] in
            var layout = HomeLayout(saved: savedLayout, modules: modules.map(\.id))
            layout.hidden = removed
            return layout
        } set: {
            savedLayout = $0.saved
        }
    }

    private var shown: [ModuleEntry] {
        modules.filter { !removed.contains($0.id) }
    }

    private var takenOff: [ModuleEntry] {
        modules.filter { removed.contains($0.id) }
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Backdrop().ignoresSafeArea()
            GeometryReader { proxy in
                let width = min(proxy.size.width - Space.s4 * 2, Space.s8 * 8)
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(spacing: Space.s4) {
                            if let onOutbox, !isEditing, OutboxBanner.shows() {
                                OutboxBanner(onOpen: onOutbox)
                                    .frame(width: width)
                            }
                            if let groupBar, !isEditing {
                                groupBar
                                    .frame(width: width)
                            }
                            if let groupScreen, !isEditing {
                                groupScreen
                                    .frame(width: width)
                            } else {
                                heading
                                    .frame(width: width)
                                if let notices, !isEditing {
                                    notices
                                        .frame(width: width)
                                }
                            }
                            if groupScreen != nil, !isEditing {
                                EmptyView()
                            } else if shown.isEmpty {
                                EmptyHome(width: width) { adding = true }
                            } else {
                                BentoGrid(
                                    layout: layout, modules: shown, glances: glances, bigTile: bigTile, lineLink: lineLink,
                                    width: width, isEditing: $isEditing, onOpen: onOpen, onRemove: onRemove,
                                    onAdd: !takenOff.isEmpty && shown.count <= HomeLayout.starter.count ? { adding = true } : nil
                                )
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, Space.s4)
                        .id(Self.topID)
                        // Room for the last tile to scroll clear of the pill bar.
                        .padding(.bottom, isEditing ? Space.s6 : HomePillBar.height + Space.s6)
                    }
                    // Everything, the refresh spinner included, starts under the round buttons.
                    .safeAreaPadding(.top, Self.topBarHeight)
                    .refreshable { await onRefresh?() }
                    // Opening or closing a group starts at its pills, not partway down.
                    .onChange(of: groupScreen == nil) { scroller.scrollTo(Self.topID, anchor: .top) }
                    .modifier(ScrollOffsetWatcher { offset in
                        let frosted = HomePillBar.isFrosted(offset: offset, previous: lastScroll, wasFrosted: pillFrosted)
                        lastScroll = offset
                        if frosted != pillFrosted { withMotion(Motion.smooth) { pillFrosted = frosted } }
                    })
                    // Tiles fade out as they scroll up under the buttons, over the one backdrop behind.
                    // The mask starts at the safe area, so nothing shows under the status bar, and is clear
                    // behind the buttons before it fades in under them.
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(
                                stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.55), .init(color: .black, location: 1)],
                                startPoint: .top, endPoint: .bottom
                            )
                            .frame(height: Self.topBarHeight + Space.s4)
                            Color.black
                        }
                        .ignoresSafeArea(edges: .bottom)
                    }
                    .overlay(alignment: .bottom) {
                        if !isEditing {
                            HomePillBar(
                                // Home again: out of an open group, or back to the top.
                                onHome: {
                                    withMotion(Motion.smooth) {
                                        if groupScreen != nil { onLeaveGroup?() }
                                        scroller.scrollTo(Self.topID, anchor: .top)
                                    }
                                },
                                onSearch: onSearch,
                                onAsk: onAsk,
                                onAccount: onAccount,
                                isFrosted: pillFrosted
                            )
                            .padding(.bottom, Space.s2)
                            .transition(.opacity)
                        }
                    }
                }
            }
            topBar
        }
        // Entering and leaving edit mode, including from a hold on a tile.
        .motion(Motion.smooth, value: isEditing)
        .sheet(isPresented: $adding) {
            AddModulesView(modules: takenOff) { module in
                onRestore(module)
            } onDone: {
                adding = false
            }
        }
        .onChange(of: takenOff.isEmpty) { if takenOff.isEmpty { adding = false } }
        .onChange(of: isEditing) { wasEditing, editing in
            if wasEditing, !editing, !savedLayout.isEmpty { onLayoutChanged?(savedLayout) }
        }
        .onChange(of: savedLayout) { _, updated in
            if !isEditing, !updated.isEmpty { onLayoutChanged?(updated) }
        }
    }

    /// The greeting. It stays while Home is being edited, so nothing jumps.
    private var heading: some View {
        // The canvas's greeting: big Geist Serif, broken after its first word ("Good / afternoon").
        TimelineView(.everyMinute) { context in
            let title = greeting ?? HomeGreeting.title(at: context.date)
            // Two tight lines, as on the canvas (line height about 1.0). Its left edge is the tiles' left edge.
            VStack(alignment: .leading, spacing: -Space.s3) {
                ForEach(title.split(separator: " ", maxSplits: 1).map(String.init), id: \.self) { line in
                    Text(line)
                }
            }
            .font(Typeface.hero)
            .foregroundStyle(Theme.current.textPrimary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)
        }
    }

    /// Floats over the page; the page fades out under it instead of stopping at a hard edge.
    private var topBar: some View {
        HStack(spacing: Space.s3) {
            if isEditing {
                HeaderPill("Add a tile", systemImage: "plus") { adding = true }
                Spacer()
                HeaderPill("Done", isProminent: true) { withMotion(Motion.smooth) { isEditing = false } }
            } else {
                TimelineView(.everyMinute) { context in
                    DatePill(HomeGreeting.date(context.date))
                }
                Spacer()
                if let onActivity { ActivityButton(action: onActivity) }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s4)
        .padding(.bottom, Space.s2)
    }
}

/// Today's date on a small glass pill, top left of Home, as on the canvas.
private struct DatePill: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(Typeface.micro)
            .foregroundStyle(Theme.current.textSecondary.color)
            .lineLimit(1)
            .padding(.horizontal, Space.s3)
            .padding(.vertical, Space.s1 + Space.s1 / 2)
            .neumorphic(.subtle, in: Capsule())
            // It floats over the page beside the bell, so it can't grow past that row.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// The words at the top of Home.
enum HomeGreeting {
    static func title(at date: Date, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }

    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}

/// Home's floating glass bar: Home (where you are), Search, Ask Totality and Account.
/// Modules still open from their tiles.
struct HomePillBar: View {
    static let height = Metric.headerButton + Space.s3 * 2

    let onHome: () -> Void
    let onSearch: () -> Void
    let onAsk: (() -> Void)?
    let onAccount: (() -> Void)?
    var isFrosted = true

    /// Frosted near the top of the page and once scrolling heads back up; clear once it heads down.
    /// Small jitters keep whatever it was.
    static func isFrosted(offset: CGFloat, previous: CGFloat, wasFrosted: Bool) -> Bool {
        if offset <= Space.s6 { return true }
        if offset < previous - Space.s1 { return true }
        if offset > previous + Space.s1 { return false }
        return wasFrosted
    }

    var body: some View {
        HStack(spacing: Space.s1) {
            item("Home", systemImage: "house.fill", isCurrent: true, action: onHome)
            item("Search", systemImage: "magnifyingglass", action: onSearch)
            if let onAsk {
                item("Ask Totality", systemImage: "sparkles", action: onAsk)
            }
            if let onAccount {
                item("Account", systemImage: "person.fill", action: onAccount)
            }
        }
        .padding(Space.s2)
        // Frosted, so tiles scrolling under it blur instead of showing through.
        .background(.regularMaterial.opacity(isFrosted ? 1 : 0), in: Capsule())
        .neumorphic(.raised, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Main")
    }

    private func item(_ title: String, systemImage: String, isCurrent: Bool = false, action: @escaping () -> Void) -> some View {
        let theme = Theme.current
        return Button(action: action) {
            Image(systemName: systemImage)
                .font(Typeface.body.weight(.medium))
                .foregroundStyle(isCurrent ? theme.accentOn.color : theme.textPrimary.color)
                .fixedIcon()
                .frame(width: Metric.headerButton + Space.s3, height: Metric.headerButton)
                .background {
                    if isCurrent { Capsule().fill(theme.accent.color) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// Reports how far a scroll view has scrolled. Before iOS 18 it reports nothing, so the pill stays frosted.
private struct ScrollOffsetWatcher: ViewModifier {
    let onChange: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                onChange(offset)
            }
        } else {
            content
        }
    }
}
