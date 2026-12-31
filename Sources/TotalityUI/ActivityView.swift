import SwiftUI
import TotalityCore

/// The in-app list of what's happened: Home's bell shows every module, Social's heart shows Social only.
/// It reads `ActivityLog`, which the notifications hub fills on this phone.
public struct ActivityView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.peopleFaces) private var faces
    private let backTitle: String
    /// Photos the screen it's opened from already holds. Nothing is asked for.
    private let photos: (@MainActor (String) -> Data?)?
    /// Nil is everything (the bell); a module is that module only (Social's heart).
    private let module: ModuleID?
    private let title: String
    private let transient: [ActivityLog.Entry]
    private let localLog: ActivityLog?
    private let localAction: ((NotificationTarget, NotificationAction) async -> Void)?
    /// Opened on one module's pill (Social's). Every other way in is as before.
    private let selected: ModuleID?
    /// What "Mark all read" covers: the pill in view when opened on one, else the whole screen.
    private var readScope: ModuleID? {
        if selected != nil, case .module(let shown) = filter { return shown }
        return module
    }
    private let onOpen: (ActivityLog.Entry) -> Void
    private let onClose: () -> Void
    @State private var filter: Filter = .all
    @State private var refreshing = false
    @State private var undoIDs: Set<String> = []
    @State private var notice: ToastNotice?

    public enum Filter: Hashable, Sendable {
        case all, mentions, module(ModuleID)
    }

    public init(module: ModuleID? = nil, title: String = "Activity",
                transient: [ActivityLog.Entry] = [], selected: ModuleID? = nil, backTitle: String = "Close",
                photos: (@MainActor (String) -> Data?)? = nil, localLog: ActivityLog? = nil,
                localAction: ((NotificationTarget, NotificationAction) async -> Void)? = nil, onOpen: @escaping (ActivityLog.Entry) -> Void, onClose: @escaping () -> Void) {
        self.module = module
        self.backTitle = backTitle
        self.photos = photos
        self.title = title
        self.transient = transient
        self.localLog = localLog
        self.localAction = localAction
        self.selected = selected
        _filter = State(initialValue: selected.map(Filter.module) ?? .all)
        self.onOpen = onOpen
        self.onClose = onClose
    }

    private var log: ActivityLog { localLog ?? NotificationHub.shared.activity }

    private var scoped: [ActivityLog.Entry] {
        let saved = log.entries.filter { module == nil || $0.module == module }
        guard !transient.isEmpty else { return saved }
        // Both sources arrive newest first. Room-only rows never enter the saved log.
        var remaining = transient[...]
        var result: [ActivityLog.Entry] = []
        for entry in saved {
            while let first = remaining.first, first.date >= entry.date { result.append(remaining.removeFirst()) }
            result.append(entry)
        }
        result.append(contentsOf: remaining)
        return result
    }

    private var shown: [ActivityLog.Entry] {
        switch filter {
        case .all: scoped
        case .mentions: scoped.filter(\.isMention)
        case .module(let id): scoped.filter { $0.module == id }
        }
    }

    /// All, Mentions when there are any, then one per module that has something, in the order Home uses.
    private var filters: [Filter] {
        guard module == nil else { return [] }
        // The pill it opened on stays even with nothing in it.
        let present = Set(scoped.map(\.module)).union(selected.map { [$0] } ?? [])
        let modules = ModuleEntry.all.map(\.id).filter(present.contains)
        return [.all] + (scoped.contains(where: \.isMention) ? [.mentions] : []) + modules.map(Filter.module)
    }

    private func name(_ filter: Filter) -> String {
        switch filter {
        case .all: "All"
        case .mentions: "Mentions"
        case .module(let id): ModuleEntry.all.first { $0.id == id }?.name ?? id.rawValue.capitalized
        }
    }

    static func pillIcon(_ filter: Filter) -> String? {
        guard case .module(let id) = filter else { return nil }
        return id == .social ? "heart" : ModuleEntry.all.first { $0.id == id }?.systemImage
    }

    /// Who the entry is about, when it's about one person: named by whoever wrote it, or the username a
    /// profile or request opens.
    static func person(of entry: ActivityLog.Entry) -> String? {
        if let person = entry.person { return person }
        guard entry.target.module == .social, ["profile", "request"].contains(entry.target.kind) else { return nil }
        return entry.target.item
    }

    /// Each module's color, as on Home.
    private static func tint(_ module: ModuleID, _ theme: Theme) -> Color {
        switch module {
        case .messages, .mail, .weather: theme.blue.color
        case .tasks: theme.teal.color
        case .social, .health, .calendar: theme.clay.color
        case .reader, .photos: theme.gold.color
        case .contacts, .player, .groups: theme.plum.color
        case .hiking, .news: theme.pine.color
        default: theme.textSecondary.color
        }
    }

    @ViewBuilder
    private func mark(_ entry: ActivityLog.Entry) -> some View {
        if let person = Self.person(of: entry) {
            PersonFace(photo: photos?(person) ?? faces?.photo(of: person), name: faces?.shownName(of: person) ?? person, diameter: Self.markSide)
                .accessibilityHidden(true)
        } else {
            TileIconSquare(ModuleEntry.all.first { $0.id == entry.module }?.systemImage ?? "bell",
                           color: Self.tint(entry.module, Theme.current), size: Self.markSide)
        }
    }

    private static let markSide: CGFloat = 40

    public var body: some View {
        let theme = Theme.current
        ZStack {
            Backdrop().ignoresSafeArea()
            VStack(spacing: Space.s3) {
                ModuleHeader(title, backTitle: backTitle, onBack: onClose) {
                    if log.unreadCount(module: readScope) > 0 {
                        HeaderButton("Mark all read", systemImage: "checkmark") {
                            let changed = withMotion(Motion.snappy) { log.markAllRead(module: readScope) }
                            guard !changed.isEmpty else { return }
                            undoIDs = changed
                            Haptics.play(.done)
                            notice = ToastNotice(message: "Marked all read", hasUndo: true)
                        }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
                // The pills, and the list without them, bring some of the usual gap themselves.
                .padding(.bottom, -Space.s1)
                if filters.count > 2 || selected != nil {
                    FilterPills(filters, selection: $filter, icon: Self.pillIcon, title: name)
                        .padding(.horizontal, Space.s4)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.s3) {
                        if shown.isEmpty {
                            if refreshing && scoped.isEmpty {
                                SkeletonList(rows: 4)
                            } else {
                                EmptyCard(
                                    filter == .all ? "All caught up" : "Nothing here",
                                    systemImage: module == .social ? "heart" : "bell"
                                )
                            }
                        } else {
                            ForEach(ActivitySections.group(shown, now: Date()), id: \.title) { section in
                                SectionLabel(section.title)
                                GlassGroup {
                                    ForEach(Array(section.entries.enumerated()), id: \.element.id) { index, entry in
                                        if index > 0 { Divider().overlay(theme.textPrimary.color.opacity(Glass.chip)) }
                                        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                                        layout {
                                            row(entry)
                                            if Self.canApprove(entry) {
                                                HeaderPill("Approve", isProminent: true) {
                                                    Task {
                                                        let target = entry.target.owned(by: log.owner)
                                                        if let localAction { await localAction(target, .approve) }
                                                        else if localLog == nil { await NotificationHub.shared.respond(to: target, action: .approve, text: nil) }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.top, Space.s2)
                    .padding(.bottom, Space.s6)
                }
                .refreshable { if localLog == nil { await Self.refresh() } }
            }
        }
        .task {
            // What's already here shows at once; a slow module (a Matrix sync) fills in as it arrives,
            // and the loading card gives way after a few seconds either way.
            guard localLog == nil else { return }
            refreshing = true
            await Self.refresh()
            refreshing = false
        }
        .onChange(of: log.unreadCount(module: .social)) { _, _ in
            if localLog == nil { Task { await NotificationHub.shared.updateBadge() } }
        }
        .onChange(of: filters) { if !filters.contains(filter) { filter = .all } }
        .toastNotice($notice, onUndo: {
            withMotion(Motion.snappy) { log.restoreUnread(undoIDs) }
            undoIDs = []
        })
    }

    /// Asks every module what's new, but gives up waiting after a few seconds. A slow module (a Matrix
    /// sync) still adds its items when it answers; they appear in place.
    static func refresh(waiting seconds: Double = 4) async {
        // Whichever ends first: a task group would wait for the slow fetch too.
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        Task { @MainActor in
            await NotificationHub.shared.refreshActivity()
            end.finish()
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            end.finish()
        }
        for await _ in ended {}
    }

    private func row(_ entry: ActivityLog.Entry) -> some View {
        let theme = Theme.current
        #if DEBUG
        let showsPrivate = localLog != nil || NotificationHub.shared.preferences.showsPrivateText
        #else
        let showsPrivate = NotificationHub.shared.preferences.showsPrivateText
        #endif
        let text = entry.shownBody(showsPrivateText: showsPrivate)
        return Button {
            if !transient.contains(where: { $0.id == entry.id }) { log.markRead(entry.id) }
            onOpen(entry)
        } label: {
            HStack(alignment: .center, spacing: Space.s3) {
                mark(entry)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(entry.title)
                        .font(Typeface.callout.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(typeSize.isAccessibilitySize ? 6 : 2)
                    if !text.isEmpty {
                        Text(text)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(typeSize.isAccessibilitySize ? 6 : 2)
                    }
                    if typeSize.isAccessibilitySize { time(entry) }
                }
                Spacer(minLength: 0)
                // A row with Approve has no room for the time beside it, as in the mockup.
                if !typeSize.isAccessibilitySize && !Self.canApprove(entry) { time(entry) }
                // At the end of the row, so read and unread titles start at the same place.
                Circle().fill(theme.accent.color)
                    .frame(width: Space.s2, height: Space.s2)
                    .opacity(entry.read ? 0 : 1)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, Space.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
        .accessibilityHint(entry.read ? "Opens it" : "Unread. Opens it")
    }

    private func time(_ entry: ActivityLog.Entry) -> some View {
        Text(ActivitySections.when(entry.date, now: Date()))
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .fixedSize()
    }

    private static func canApprove(_ entry: ActivityLog.Entry) -> Bool {
        entry.module == .social && entry.target.kind == "request" && entry.target.event != nil
    }
}

/// Today, This week, Earlier.
public enum ActivitySections {
    public struct Section {
        public let title: String
        public let entries: [ActivityLog.Entry]
    }

    public static func group(_ entries: [ActivityLog.Entry], now: Date, calendar: Calendar = .current) -> [Section] {
        let today = entries.filter { calendar.isDate($0.date, inSameDayAs: now) }
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)) ?? now
        let week = entries.filter { !calendar.isDate($0.date, inSameDayAs: now) && $0.date >= weekAgo }
        let earlier = entries.filter { $0.date < weekAgo }
        return [("Today", today), ("This week", week), ("Earlier", earlier)]
            .filter { !$0.1.isEmpty }
            .map { Section(title: $0.0, entries: $0.1) }
    }

    public static func when(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Now" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) min" }
        if Calendar.current.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
}

/// The bell on Home and the heart on Social: a glass round button with a dot while anything is unread.
public struct ActivityButton: View {
    private let module: ModuleID?
    private let action: () -> Void

    public init(module: ModuleID? = nil, action: @escaping () -> Void) {
        self.module = module
        self.action = action
    }

    public var body: some View {
        #if DEBUG
        let unread = DebugSampleAssets.activityUnreadOverride ?? NotificationHub.shared.activity.unreadCount(module: module)
        #else
        let unread = NotificationHub.shared.activity.unreadCount(module: module)
        #endif
        HeaderButton(
            unread > 0 ? "Activity, \(unread) unread" : "Activity",
            systemImage: module == .social ? "heart" : "bell",
            action: action
        )
        .overlay(alignment: .topTrailing) {
            if unread > 0 {
                Circle()
                    .fill(Theme.current.clay.color)
                    .frame(width: Space.s2, height: Space.s2)
                    .offset(x: -10, y: 9)
                    .accessibilityHidden(true)
            }
        }
    }
}
