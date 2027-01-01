import SwiftUI
import TotalityCore

/// End the pull gesture as soon as fresh data arrives. A slow sync continues
/// after the spinner disappears, even when the person leaves Home.
@MainActor
public enum HomeRefresh {
    public static func run(limit: Duration = .milliseconds(900),
                           _ refresh: @escaping @MainActor () async -> Void) async {
        let spinner = Task { try await Task.sleep(for: limit) }
        Task {
            await refresh()
            spinner.cancel()
        }
        await withTaskCancellationHandler {
            _ = await spinner.result
        } onCancel: {
            spinner.cancel()
        }
    }
}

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
    private let onOpenReference: ((ContentRef) -> Void)?
    private let onAddReading: () -> Void
    private let onSearch: () -> Void
    private let onWeb: (() -> Void)?
    private let onAsk: (() -> Void)?
    private let onAccount: (() -> Void)?
    private let onActivity: (() -> Void)?
    private let groupBar: AnyView?
    /// A page inside the group has a header of its own.
    @State private var hidesGroupBar = false
    private let onOutbox: (() -> Void)?
    private let notices: AnyView?
    private let greeting: String?
    private let groupScreen: AnyView?
    private let onRefresh: (() async -> Void)?
    private let onLeaveGroup: (() -> Void)?
    private let readerCoverImage: CGImage?
    private let onHomeAppear: (() -> Void)?
    #if DEBUG
    private let debugScroll: String?
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The bar's height with whatever floats above it, so the last row can be scrolled clear of both.
    @State private var barHeight = MainNavBar.height
    /// The pill bar is frosted at the top of Home and while scrolling back up, and clear while scrolling down.
    @State private var pillFrosted = true
    @State private var lastScroll: CGFloat = 0

    private static let topBarHeight = Space.s2 + Metric.headerButton + Space.s2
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
        onAddReading: (() -> Void)? = nil,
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
        readerCoverImage: CGImage? = nil,
        onHomeAppear: (() -> Void)? = nil,
        onOpen: @escaping (ModuleID) -> Void,
        onOpenReference: ((ContentRef) -> Void)? = nil,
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
        self.readerCoverImage = readerCoverImage
        self.onHomeAppear = onHomeAppear
        #if DEBUG
        self.debugScroll = debugScroll
        #endif
        self.onOutbox = onOutbox
        self.onOpen = onOpen
        self.onOpenReference = onOpenReference
        self.onAddReading = onAddReading ?? { onOpen(.reader) }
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
                        VStack(spacing: Metric.tileGap) {
                            if let onOutbox, OutboxBanner.shows() {
                                OutboxBanner(onOpen: onOutbox)
                                    .frame(width: width)
                            }
                            if let groupScreen {
                                groupScreen
                                    .frame(width: width)
                            } else {
                                heading
                                    .frame(width: width)
                                if let notices {
                                    if typeSize.isAccessibilitySize {
                                        // Never clip notices at AX sizes; let the notice take full height.
                                        notices
                                            .frame(width: width, alignment: .leading)
                                    } else {
                                        // Fixed, scrollable notice region at standard sizes so taller invitations never move the grid (HOME-13).
                                        ViewThatFits(in: .vertical) {
                                            // Let a fitting card cast its shadow beyond the slot.
                                            notices
                                                .frame(width: width, alignment: .leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                            ScrollView(.vertical) {
                                                notices
                                                    .frame(width: width, alignment: .leading)
                                            }
                                        }
                                        .frame(width: width, height: Self.noticeSlotHeight, alignment: .top)
                                    }
                                }
                                FixedHomeGrid(
                                    modules: modules,
                                    glances: glances,
                                    bigTile: bigTile,
                                    lineLink: lineLink,
                                    tileActions: tileActions,
                                    width: width,
                                    onOpen: onOpen,
                                    onAddReading: onAddReading,
                                    onOpenReference: onOpenReference,
                                    readerCoverImage: readerCoverImage
                                )
                                .id(Self.middleID)
                                .onAppear { onHomeAppear?() }
                                #if DEBUG
                                // Leave enough scroll range to align even the final heading at the top.
                                if let debugScroll, FixedHomeLayout.scrollSection(named: debugScroll) != nil {
                                    Color.clear.frame(height: proxy.size.height).accessibilityHidden(true)
                                }
                                #endif
                            }
                            // Keeps the last tile, or a group's last control, clear above the floating bar.
                            Color.clear
                                .frame(height: HomePillBar.height + Space.s6)
                                .padding(.bottom, max(0, barHeight - HomePillBar.height))
                                .id(Self.bottomID)
                                .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, Space.s4)
                        .id(Self.topID)
                    }
                    .safeAreaPadding(.top, hidesGroupBar ? Space.s2 : Self.topBarHeight)
                    .onPreferenceChange(HidesHomeGroupBar.self) { hides in Task { @MainActor in hidesGroupBar = hides } }
                    .refreshable { await onRefresh?() }
                    .onChange(of: groupScreen == nil) { scroller.scrollTo(Self.topID, anchor: .top) }
                    #if DEBUG
                    .task(id: debugScroll) {
                        guard let debugScroll else { return }
                        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                        switch debugScroll {
                        case "middle": scroller.scrollTo(Self.middleID, anchor: .top)
                        case "bottom": scroller.scrollTo(Self.bottomID, anchor: .bottom)
                        default:
                            if let section = FixedHomeLayout.scrollSection(named: debugScroll) {
                                scroller.scrollTo(section.scrollID, anchor: .top)
                            }
                        }
                    }
                    #endif
                    .modifier(NoticeScrollPreserver(
                        hasNotice: notices != nil,
                        isAccessibilitySize: typeSize.isAccessibilitySize,
                        noticeHeight: Self.noticeSlotHeight + Metric.tileGap,
                        currentOffset: lastScroll
                    ))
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
                            .frame(height: hidesGroupBar ? Space.s4 : Self.topBarHeight + Space.s4)
                            Color.black
                        }
                        .ignoresSafeArea(edges: .bottom)
                    }
                    .overlay(alignment: .top) { if groupScreen != nil { topBar } }
                    .modifier(GroupNavigation(active: groupScreen != nil, barHeight: barHeight))
                    .overlay(alignment: .bottom) {
                        MainNavBar(
                            current: groupScreen == nil ? .home : MainNavTab.lit(in: .groups),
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
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                        .padding(.bottom, Space.s2)
                        .transition(.opacity)
                    }
                }
            }
            if groupScreen == nil { topBar }
        }
    }

    private var heading: some View {
        TimelineView(.everyMinute) { context in
            let title = greeting ?? HomeGreeting.title(at: context.date)
            #if DEBUG
            let date = DebugSampleAssets.isSample ? DebugSampleAssets.homeDate : context.date
            #else
            let date = context.date
            #endif
            let weekday = HomeGreeting.weekday(date)
            let shortDate = HomeGreeting.shortDate(date)
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(title)
                            .font(Typeface.hero)
                            .foregroundStyle(Theme.current.textPrimary.color)
                        Text("\(weekday), \(shortDate)")
                            .font(Typeface.callout)
                            .foregroundStyle(Theme.current.textSecondary.color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(alignment: .bottom, spacing: Space.s3) {
                        Text(title)
                            .font(Typeface.hero)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(Theme.current.textPrimary.color)
                        Spacer(minLength: 0)
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(weekday)
                            Text(shortDate)
                        }
                        .font(.custom(Typeface.sans, size: 14, relativeTo: .footnote))
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.bottom, 4)
                    }
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(weekday) \(shortDate)")
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var topBar: some View {
        Group {
            if let groupBar {
                // Kept in place, so the sheets it holds stay up.
                groupBar
                    .frame(height: hidesGroupBar ? 0 : nil)
                    // Room for the buttons' shadows, which were cut off in a straight line.
                    .clipShape(Rectangle().inset(by: hidesGroupBar ? 0 : -Space.s6))
                    .opacity(hidesGroupBar ? 0 : 1)
                    .accessibilityHidden(hidesGroupBar)
            } else {
                HStack(spacing: Space.s2) {
                    FilterPill("Home", isSelected: true) {}
                    Spacer(minLength: 0)
                    if let onActivity { ActivityButton(action: onActivity) }
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .padding(.top, Space.s2)
        .padding(.bottom, Space.s2)
    }
}

/// Keep the floating bar outside the stack so pushed group pages share it.
private struct GroupNavigation: ViewModifier {
    let active: Bool
    let barHeight: CGFloat

    func body(content: Content) -> some View {
        if active {
            NavigationStack {
                content
                    .background(Backdrop().ignoresSafeArea())
                    #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                    #endif
            }
            .environment(\.bottomBarInset, barHeight + Space.s6)
        } else {
            content
        }
    }
}

/// The words at the top of Home.
enum HomeGreeting {
    static func title(at date: Date, calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    static func weekday(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide))
    }

    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}

/// Main destinations in the shared 5-icon floating bar (HOME-15).
public enum MainNavTab: Sendable, Equatable {
    case home, search, web, ask, account

    /// A button is lit only on its own screen, so inside any other module nothing is.
    public static func lit(in module: ModuleID) -> MainNavTab? {
        switch module {
        case .web: .web
        case .ai: .ask
        default: nil
        }
    }

    /// The bar floats over a module's front page. A page with its own back arrow and no bar in the
    /// design (a chat, a mail being read, Calls) shows none.
    public static func showsBar(in module: ModuleID, inChatList: Bool, inMailList: Bool, inSocialList: Bool = true) -> Bool {
        switch module {
        case .social: inSocialList
        case .calls: false
        case .messages: inChatList
        case .mail: inMailList
        default: true
        }
    }
}

/// Shared floating 5-icon glass bar (HOME-15): Home, Search, Web, Ask, Account.
/// Shown on Home and main module screens so navigation stays consistent everywhere.
public struct MainNavBar: View {
    public static let height = Metric.headerButton + Space.s3 * 2

    public let current: MainNavTab?
    public let onHome: () -> Void
    public let onSearch: () -> Void
    public let onWeb: (() -> Void)?
    public let onAsk: (() -> Void)?
    public let onAccount: (() -> Void)?
    public var isFrosted = true
    @Environment(\.aboveBar) private var aboveBar

    public init(
        current: MainNavTab? = .home,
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
        VStack(spacing: Space.s2) {
            if let aboveBar { aboveBar }
            pill
        }
    }

    private var pill: some View {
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
        .accessibilityIdentifier(title == "Home" && isCurrent ? "mainBar.top" : "mainBar.\(title)")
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

/// Preserves the visible Reader/tile scroll position when the first notice appears or the last clears
/// while the user has scrolled down (HOME-13 carry).
private struct NoticeScrollPreserver: ViewModifier {
    let hasNotice: Bool
    let isAccessibilitySize: Bool
    let noticeHeight: CGFloat
    let currentOffset: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.modifier(NoticeScrollPreserver18(
                hasNotice: hasNotice,
                isAccessibilitySize: isAccessibilitySize,
                noticeHeight: noticeHeight,
                currentOffset: currentOffset
            ))
        } else {
            content
        }
    }
}

@available(iOS 18, macOS 15, *)
private struct NoticeScrollPreserver18: ViewModifier {
    let hasNotice: Bool
    let isAccessibilitySize: Bool
    let noticeHeight: CGFloat
    let currentOffset: CGFloat

    @State private var position = ScrollPosition(edge: .top)
    @State private var previousHasNotice = false

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onAppear { previousHasNotice = hasNotice }
            .onChange(of: hasNotice) { _, nowHas in
                defer { previousHasNotice = nowHas }
                guard !isAccessibilitySize, nowHas != previousHasNotice, currentOffset > 8 else { return }
                let delta = nowHas ? noticeHeight : -noticeHeight
                position.scrollTo(y: max(0, currentOffset + delta))
            }
    }
}
