import SwiftUI
import TotalityCore

/// The fixed home page matching the owner-approved mockup (2026-12-26).
/// Reader hero first, then Today, Friends, Outside, and Anytime. Web and Ask live in the 5-icon bottom bar.
/// Old `removed` / `onRemove` / `onRestore` / `onLayoutChanged` parameters are kept as no-ops so callers
/// compile cleanly while old saved layouts remain untouched on servers.
public struct HomeView: View {
    let modules: [ModuleEntry]
    private let glances: [ModuleID: ModuleGlance]
    private let bigTile: (ModuleID, TileSize) -> AnyView?
    private let lineLink: (ModuleID, Int) -> (@MainActor () -> Void)?
    private let tileActions: (ModuleID) -> [HomeTileAction]
    private let onOpen: (ModuleID) -> Void
    private let onSearch: () -> Void
    private let onWeb: (() -> Void)?
    private let onAsk: (() -> Void)?
    private let onAccount: (() -> Void)?
    private let onActivity: (() -> Void)?
    private let groupBar: AnyView?
    private let onOutbox: (() -> Void)?
    private let notices: AnyView?
    private let greeting: String?
    private let groupScreen: AnyView?
    private let onRefresh: (() async -> Void)?
    private let onLeaveGroup: (() -> Void)?
    #if DEBUG
    private let debugScroll: String?
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The pill bar is frosted at the top of Home and while scrolling back up, and clear while scrolling down.
    @State private var pillFrosted = true
    @State private var lastScroll: CGFloat = 0

    private static let topBarHeight = Space.s4 + Metric.headerButton
    private static let noticeSlotHeight: CGFloat = 132
    private static let topID = "home.top"
    private static let middleID = "home.middle"
    private static let bottomID = "home.bottom"

    public init(
        modules: [ModuleEntry] = ModuleEntry.onHome,
        glances: [ModuleID: ModuleGlance] = [:],
        bigTile: @escaping (ModuleID, TileSize) -> AnyView? = { _, _ in nil },
        lineLink: @escaping (ModuleID, Int) -> (@MainActor () -> Void)? = { _, _ in nil },
        tileActions: @escaping (ModuleID) -> [HomeTileAction] = { _ in [] },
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
        debugScroll: String? = nil,
        onOpen: @escaping (ModuleID) -> Void,
        onSearch: @escaping () -> Void = {},
        onWeb: (() -> Void)? = nil,
        onAsk: (() -> Void)? = nil,
        onAccount: (() -> Void)? = nil,
        onActivity: (() -> Void)? = nil
    ) {
        self.modules = FixedHomeLayout.allModules.compactMap { id in
            modules.first { $0.id == id } ?? ModuleEntry.all.first { $0.id == id }
        }
        self.glances = glances
        self.bigTile = bigTile
        self.lineLink = lineLink
        self.tileActions = tileActions
        self.groupBar = groupBar
        self.groupScreen = groupScreen
        self.notices = notices
        self.greeting = greeting
        self.onRefresh = onRefresh
        self.onLeaveGroup = onLeaveGroup
        #if DEBUG
        self.debugScroll = debugScroll
        #endif
        self.onOutbox = onOutbox
        self.onOpen = onOpen
        self.onSearch = onSearch
        self.onWeb = onWeb
        self.onAsk = onAsk
        self.onAccount = onAccount
        self.onActivity = onActivity
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Backdrop().ignoresSafeArea()
            GeometryReader { proxy in
                let width = min(proxy.size.width - Space.s4 * 2, Space.s8 * 8)
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(spacing: Space.s4) {
                            if let onOutbox, OutboxBanner.shows() {
                                OutboxBanner(onOpen: onOutbox)
                                    .frame(width: width)
                            }
                            if let groupBar {
                                groupBar
                                    .frame(width: width)
                            }
                            if let groupScreen {
                                groupScreen
                                    .frame(width: width)
                            } else {
                                heading
                                    .frame(width: width)
                                if typeSize.isAccessibilitySize {
                                    // Per Closing decisions #2 & #4: never clip notices at AX-XXXL; let the notice take full height.
                                    if let notices {
                                        notices
                                            .frame(width: width, alignment: .leading)
                                    } else {
                                        Color.clear
                                            .frame(width: width, height: Space.s4)
                                            .accessibilityHidden(true)
                                    }
                                } else {
                                    // Keep standard notices aligned inside a consistent minimum height without clipping wrapped cards.
                                    Group {
                                        if let notices {
                                            notices
                                                .frame(width: width, alignment: .leading)
                                        } else {
                                            Color.clear
                                                .frame(width: width, height: Self.noticeSlotHeight)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .frame(width: width, alignment: .center)
                                    .frame(minHeight: Self.noticeSlotHeight, alignment: .center)
                                }
                                Color.clear.frame(height: 0).id(Self.middleID)
                                FixedHomeGrid(
                                    modules: modules,
                                    glances: glances,
                                    bigTile: bigTile,
                                    lineLink: lineLink,
                                    tileActions: tileActions,
                                    width: width,
                                    onOpen: onOpen
                                )
                                // Keep the last tile completely clear above the floating 5-icon pill bar.
                                Color.clear
                                    .frame(height: HomePillBar.height + Space.s6)
                                    .id(Self.bottomID)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, Space.s4)
                        .id(Self.topID)
                    }
                    .safeAreaPadding(.top, Self.topBarHeight)
                    .refreshable { await onRefresh?() }
                    .onChange(of: groupScreen == nil) { scroller.scrollTo(Self.topID, anchor: .top) }
                    #if DEBUG
                    .task(id: debugScroll) {
                        guard let debugScroll else { return }
                        try? await Task.sleep(for: .milliseconds(350))
                        switch debugScroll {
                        case "middle": scroller.scrollTo(Self.middleID, anchor: .top)
                        case "bottom": scroller.scrollTo(Self.bottomID, anchor: .bottom)
                        default: break
                        }
                    }
                    #endif
                    .modifier(ScrollOffsetWatcher { offset in
                        let frosted = HomePillBar.isFrosted(offset: offset, previous: lastScroll, wasFrosted: pillFrosted)
                        lastScroll = offset
                        if frosted != pillFrosted { withMotion(Motion.smooth) { pillFrosted = frosted } }
                    })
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
                        MainNavBar(
                            current: .home,
                            onHome: {
                                withMotion(Motion.smooth) {
                                    if groupScreen != nil { onLeaveGroup?() }
                                    scroller.scrollTo(Self.topID, anchor: .top)
                                }
                            },
                            onSearch: onSearch,
                            onWeb: onWeb ?? { onOpen(.web) },
                            onAsk: onAsk,
                            onAccount: onAccount,
                            isFrosted: pillFrosted
                        )
                        .padding(.bottom, Space.s2)
                        .transition(.opacity)
                    }
                }
            }
            topBar
        }
    }

    private var heading: some View {
        TimelineView(.everyMinute) { context in
            let title = greeting ?? HomeGreeting.title(at: context.date)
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

    private var topBar: some View {
        HStack(spacing: Space.s3) {
            TimelineView(.everyMinute) { context in
                DatePill(HomeGreeting.date(context.date))
            }
            Spacer()
            if let onActivity { ActivityButton(action: onActivity) }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s4)
        .padding(.bottom, Space.s2)
    }
}

/// Today's date on a small glass pill, top left of Home.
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

/// Main destinations in the shared 5-icon floating bar (HOME-15).
public enum MainNavTab: Sendable, Equatable {
    case home, search, web, ask, account
}

/// Shared floating 5-icon glass bar (HOME-15): Home, Search, Web, Ask, Account.
/// Shown on Home and main module screens so navigation stays consistent everywhere.
public struct MainNavBar: View {
    public static let height = Metric.headerButton + Space.s3 * 2

    public let current: MainNavTab
    public let onHome: () -> Void
    public let onSearch: () -> Void
    public let onWeb: (() -> Void)?
    public let onAsk: (() -> Void)?
    public let onAccount: (() -> Void)?
    public var isFrosted = true

    public init(
        current: MainNavTab = .home,
        onHome: @escaping () -> Void,
        onSearch: @escaping () -> Void,
        onWeb: (() -> Void)? = nil,
        onAsk: (() -> Void)? = nil,
        onAccount: (() -> Void)? = nil,
        isFrosted: Bool = true
    ) {
        self.current = current
        self.onHome = onHome
        self.onSearch = onSearch
        self.onWeb = onWeb
        self.onAsk = onAsk
        self.onAccount = onAccount
        self.isFrosted = isFrosted
    }

    public static func isFrosted(offset: CGFloat, previous: CGFloat, wasFrosted: Bool) -> Bool {
        if offset <= Space.s6 { return true }
        if offset < previous - Space.s1 { return true }
        if offset > previous + Space.s1 { return false }
        return wasFrosted
    }

    public var body: some View {
        HStack(spacing: Space.s1) {
            item("Home", systemImage: "house.fill", isCurrent: current == .home, action: onHome)
            item("Search", systemImage: "magnifyingglass", isCurrent: current == .search, action: onSearch)
            if let onWeb {
                item("Web", systemImage: "globe", isCurrent: current == .web, action: onWeb)
            }
            if let onAsk {
                item("Ask Totality", systemImage: "sparkles", isCurrent: current == .ask, action: onAsk)
            }
            if let onAccount {
                item("Account", systemImage: "person.fill", isCurrent: current == .account, action: onAccount)
            }
        }
        .padding(Space.s2)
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
                .frame(width: Metric.headerButton + Space.s2, height: Metric.headerButton)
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

/// Alias kept for existing internal Home tests.
typealias HomePillBar = MainNavBar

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
