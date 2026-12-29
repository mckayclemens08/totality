import SwiftUI
import TotalityCore

/// One action in a Home tile's contextual hold menu (HOME-07).
public struct HomeTileAction: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let isDestructive: Bool
    public let action: @MainActor () -> Void

    public init(
        _ title: String,
        systemImage: String,
        isDestructive: Bool = false,
        action: @escaping @MainActor () -> Void
    ) {
        self.id = title
        self.title = title
        self.systemImage = systemImage
        self.isDestructive = isDestructive
        self.action = action
    }

    /// Approved Reader tile hold menu (`m-tile-light.jpg`): Listen/Pause (when offered), Open, Add to Tasks.
    public static func readerMenu(
        offersListen: Bool,
        isPlaying: Bool,
        onListen: @escaping @MainActor () -> Void,
        onOpen: @escaping @MainActor () -> Void,
        onAddToTasks: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        var actions: [HomeTileAction] = []
        if offersListen {
            actions.append(HomeTileAction(
                isPlaying ? "Pause" : "Listen",
                systemImage: isPlaying ? "pause.fill" : "play.fill",
                action: onListen
            ))
        }
        actions.append(HomeTileAction("Open", systemImage: "book", action: onOpen))
        actions.append(HomeTileAction("Add to Tasks", systemImage: "checklist", action: onAddToTasks))
        return actions
    }

    /// Approved Messages hold menu (`t-messages-light.jpg`): New message, Mark all read, Search.
    public static func messagesMenu(
        onNewMessage: @escaping @MainActor () -> Void,
        onMarkAllRead: @escaping @MainActor () -> Void,
        onSearch: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        [
            HomeShortcut.newMessage.action { _ in onNewMessage() },
            HomeTileAction("Mark all read", systemImage: "checkmark", action: onMarkAllRead),
            HomeShortcut.searchMessages.action { _ in onSearch() },
        ]
    }

    /// Approved Calendar hold menu (`t-calendar-light.jpg`): New event, Today.
    public static func calendarMenu(
        onNewEvent: @escaping @MainActor () -> Void,
        onToday: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        [
            HomeShortcut.newEvent.action { _ in onNewEvent() },
            HomeTileAction("Today", systemImage: "calendar", action: onToday),
        ]
    }

    /// Approved Tasks hold menu (`t-tasks-light.jpg`): Add a task, Upcoming.
    public static func tasksMenu(
        onAddTask: @escaping @MainActor () -> Void,
        onUpcoming: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        [
            HomeTileAction("Add a task", systemImage: "plus", action: onAddTask),
            HomeShortcut.upcoming.action { _ in onUpcoming() },
        ]
    }

    /// Approved Mail hold menu (`t-mail-light.jpg`): Write, Mark all read (when unread), plus item actions.
    public static func mailMenu(
        hasUnread: Bool,
        onWrite: @escaping @MainActor () -> Void,
        onMarkAllRead: @escaping @MainActor () -> Void,
        itemActions: [HomeTileAction] = []
    ) -> [HomeTileAction] {
        var actions = [HomeShortcut.write.action { _ in onWrite() }]
        if hasUnread {
            actions.append(HomeTileAction("Mark all read", systemImage: "checkmark", action: onMarkAllRead))
        }
        actions.append(contentsOf: itemActions)
        return actions
    }

    /// Approved Photos hold menu (`t-photos-light.jpg`): Add photos, Albums.
    public static func photosMenu(
        onAddPhotos: @escaping @MainActor () -> Void,
        onAlbums: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        [
            HomeShortcut.addPhotos.action { _ in onAddPhotos() },
            HomeShortcut.albums.action { _ in onAlbums() },
        ]
    }

    /// Approved People hold menu (`t-people-light.jpg`): Add a person, Call <name> (or Open People).
    public static func peopleMenu(
        callName: String? = nil,
        onAddPerson: @escaping @MainActor () -> Void,
        onSecondary: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        if let callName {
            return [
                HomeShortcut.addPerson.action { _ in onAddPerson() },
                HomeTileAction("Call \(callName)", systemImage: "phone", action: onSecondary),
            ]
        }
        return [
            HomeShortcut.addPerson.action { _ in onAddPerson() },
            HomeTileAction("Open People", systemImage: "person.crop.circle", action: onSecondary),
        ]
    }

    /// Approved Health hold menu (`t-health-light.jpg`): Add food, Start a workout.
    public static func healthMenu(
        onAddFood: @escaping @MainActor () -> Void,
        onWorkout: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        [
            HomeShortcut.addFood.action { _ in onAddFood() },
            HomeShortcut.workout.action { _ in onWorkout() },
        ]
    }

    /// Approved Music hold menu (`t-music-light.jpg`): Play, Liked, Up next.
    public static func musicMenu(
        onPlay: @escaping @MainActor () -> Void,
        onLiked: @escaping @MainActor () -> Void,
        onUpNext: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        [
            HomeTileAction("Play", systemImage: "play.fill", action: onPlay),
            HomeShortcut.liked.action { _ in onLiked() },
            HomeShortcut.upNext.action { _ in onUpNext() },
        ]
    }

    /// Approved News hold menu (`t-news-light.jpg`): Saved, Search.
    public static func newsMenu(
        onSaved: @escaping @MainActor () -> Void,
        onSearch: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        [
            HomeShortcut.savedNews.action { _ in onSaved() },
            HomeShortcut.searchNews.action { _ in onSearch() },
        ]
    }

    /// Approved Clock hold menu (`t-clock-light.jpg`): optional preset, New alarm, New timer.
    public static func clockMenu(
        presetName: String? = nil,
        onPreset: @escaping @MainActor () -> Void = {},
        onNewAlarm: @escaping @MainActor () -> Void,
        onNewTimer: @escaping @MainActor () -> Void
    ) -> [HomeTileAction] {
        var actions = [
            HomeShortcut.newAlarm.action { _ in onNewAlarm() },
            HomeShortcut.newTimer.action { _ in onNewTimer() },
        ]
        if let presetName {
            actions.insert(HomeTileAction("Start \(presetName)", systemImage: "play.fill", action: onPreset), at: 0)
        }
        return actions
    }
}

/// The single fixed Home arrangement approved by the owner on 2026-12-26 (HOME-01).
/// Reader hero first, then Today, Friends, Outside, and Anytime. Web and Ask live in the bottom bar;
/// Groups live in the pill bar at the top. No editing, no sizes, no hidden tiles.
public enum FixedHomeLayout {
    public struct Section: Equatable, Sendable, Identifiable {
        public let title: String
        public let rows: [Row]
        public var id: String { title }
        var scrollID: String { "home.section.\(title)" }
    }

    public enum Row: Equatable, Sendable, Identifiable {
        case full(ModuleID, height: CGFloat)
        case pair(ModuleID, ModuleID, height: CGFloat)

        public var id: String {
            switch self {
            case .full(let id, _): id.rawValue
            case .pair(let left, let right, _): "\(left.rawValue)+\(right.rawValue)"
            }
        }

        public var modules: [ModuleID] {
            switch self {
            case .full(let id, _): [id]
            case .pair(let left, let right, _): [left, right]
            }
        }
    }

    public static let hero = ModuleID.reader
    public static let heroHeight: CGFloat = 224

    public static let sections: [Section] = [
        Section(title: "Today", rows: [
            .full(.messages, height: 158),
            .pair(.calendar, .tasks, height: 172),
            .full(.mail, height: 154),
        ]),
        Section(title: "Friends", rows: [
            .full(.social, height: 252),
            .pair(.photos, .contacts, height: 172),
        ]),
        Section(title: "Outside", rows: [
            .full(.weather, height: 252),
            .pair(.hiking, .health, height: 172),
        ]),
        Section(title: "Anytime", rows: [
            .full(.player, height: 110),
            .full(.news, height: 118),
            .full(.clock, height: 110),
        ]),
    ]

    /// Every module shown on Home, in exact fixed order.
    public static let allModules: [ModuleID] = [hero] + sections.flatMap { $0.rows.flatMap(\.modules) }

    /// Modules that may render their encrypted HomeSnapshot fallback while their live model is still loading (HOME-17).
    public static func acceptsSavedSnapshot(_ id: ModuleID) -> Bool {
        switch id {
        case .reader, .messages, .calendar, .tasks, .mail, .weather, .hiking, .health, .player, .news, .clock:
            true
        default:
            false
        }
    }

    static func containsControl(_ frame: CGRect, in size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0, frame.width > 1, frame.height > 1 else { return false }
        // Allow subpixel rounding at an edge, but never lift an anchor from a different tile.
        return CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(frame)
    }

    #if DEBUG
    static func scrollSection(named name: String) -> Section? {
        sections.first { $0.title.lowercased() == name.lowercased() }
    }
    #endif
}

/// Renders the fixed Home sections and tiles with per-module hold menus, live content, and calm first-use states.
struct FixedHomeGrid: View {
    let modules: [ModuleEntry]
    let glances: [ModuleID: ModuleGlance]
    let bigTile: (ModuleID, TileSize) -> AnyView?
    let lineLink: (ModuleID, Int) -> (@MainActor () -> Void)?
    let tileActions: (ModuleID) -> [HomeTileAction]
    let width: CGFloat
    let onOpen: (ModuleID) -> Void
    let onAddReading: () -> Void
    var onOpenReference: ((ContentRef) -> Void)? = nil
    var readerCoverImage: CGImage? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let tileShape = RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: Metric.tileGap) {
            heroTile
            ForEach(FixedHomeLayout.sections) { section in
                Text(section.title)
                    .font(Typeface.title)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .padding(.top, Space.s3)
                    .accessibilityAddTraits(.isHeader)
                    .id(section.scrollID)
                ForEach(section.rows) { row in
                    switch row {
                    case .full(let id, let height):
                        tileView(id, size: .medium, height: height, width: width)
                    case .pair(let left, let right, let height):
                        let cellWidth = max(0, (width - Metric.tileGap) / 2)
                        if typeSize.isAccessibilitySize {
                            VStack(spacing: Metric.tileGap) {
                                tileView(left, size: .small, height: height, width: width)
                                tileView(right, size: .small, height: height, width: width)
                            }
                        } else {
                            HStack(spacing: Metric.tileGap) {
                                tileView(left, size: .small, height: height, width: cellWidth)
                                tileView(right, size: .small, height: height, width: cellWidth)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    @ViewBuilder private var heroTile: some View {
        let entry = entry(for: FixedHomeLayout.hero)
        let glance = glances[FixedHomeLayout.hero]
        if let glance, glance.isSaved, !glance.lines.isEmpty {
            let customOpen = glance.reference.flatMap { ref in
                onOpenReference.map { handler in { handler(ref) } }
            }
            tileContainer(entry: entry, height: FixedHomeLayout.heroHeight, width: width, customOpen: customOpen) {
                ReaderSavedHeroCard(entry: entry, lines: glance.lines, hero: glance.hero, coverImage: readerCoverImage)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else if let glance, !glance.isQuiet, let content = bigTile(FixedHomeLayout.hero, .large) {
            tileContainer(entry: entry, height: FixedHomeLayout.heroHeight, width: width) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else {
            tileContainer(entry: entry, height: FixedHomeLayout.heroHeight, width: width) {
                ReaderFirstUseCard(onAdd: onAddReading)
            }
        }
    }

    private func tileView(_ id: ModuleID, size: TileSize, height: CGFloat, width: CGFloat) -> some View {
        let entry = entry(for: id)
        let glance = glances[id]
        let isSaved = glance?.isSaved == true && !(glance?.lines.isEmpty ?? true)
        let isQuiet = glance == nil || (glance?.isQuiet == true && !isSaved)
        let hasSavedCard = isSaved && (id == .messages || id == .mail || id == .calendar || id == .tasks)
        let content = (isSaved && !hasSavedCard) || (isQuiet && id != .clock) ? nil : bigTile(id, size)
        return tileContainer(entry: entry, height: height, width: width) {
            if let content {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if isSaved, let lines = glance?.lines, !lines.isEmpty {
                TileLabel(
                    module: entry,
                    glance: ModuleGlance(lines: lines, isQuiet: false, isSaved: true, lineTargets: glance?.lineTargets ?? []),
                    size: size,
                    content: nil, isEditing: false, lineLink: { lineLink(id, $0) },
                    layoutHeight: height
                )
            } else if let lines = glance?.lines, !lines.isEmpty, !(glance?.isQuiet ?? true) {
                TileLabel(
                    module: entry, glance: glance, size: size,
                    content: nil, isEditing: false, lineLink: { lineLink(id, $0) },
                    layoutHeight: height
                )
            } else {
                FirstUseTile(module: entry)
            }
        }
    }

    private func tileContainer<Content: View>(
        entry: ModuleEntry,
        height: CGFloat,
        width: CGFloat,
        customOpen: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let actions = tileActions(entry.id)
        let shape = RoundedRectangle(
            cornerRadius: entry.id == FixedHomeLayout.hero ? Radius.lg : Radius.tile,
            style: .continuous
        )
        return Button {
            if let customOpen { customOpen() } else { onOpen(entry.id) }
        } label: {
            content()
                .frame(width: width, alignment: .topLeading)
                .frame(minHeight: height, maxHeight: typeSize.isAccessibilitySize ? nil : height, alignment: .topLeading)
                .clipShape(shape)
                .neumorphic(.raised, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(SoftPress())
        .environment(\.liftsTileControls, true)
        .overlayPreferenceValue(TileLinkKey.self) { links in
            GeometryReader { proxy in
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                    let frame = proxy[link.bounds]
                    if FixedHomeLayout.containsControl(frame, in: proxy.size) {
                        Button(action: link.action) {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(link.name)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                    }
                }
            }
        }
        .overlayPreferenceValue(TileControlKey.self) { controls in
            GeometryReader { proxy in
                ForEach(Array(controls.enumerated()), id: \.offset) { _, control in
                    let frame = proxy[control.bounds]
                    if FixedHomeLayout.containsControl(frame, in: proxy.size) {
                        control.view
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                    }
                }
            }
            .clipped()
        }
        .reportTileFrame(id: entry.id.rawValue)
        .contextMenu {
            ForEach(actions) { item in
                Button(role: item.isDestructive ? .destructive : nil, action: item.action) {
                    Label(item.title, systemImage: item.systemImage)
                }
            }
            if actions.isEmpty {
                Button { onOpen(entry.id) } label: {
                    Label("Open \(entry.name)", systemImage: entry.systemImage)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(entry.name)
    }

    private func entry(for id: ModuleID) -> ModuleEntry {
        modules.first { $0.id == id } ?? ModuleEntry(id: id, name: id.rawValue.capitalized, systemImage: "square.grid.2x2")
    }
}

/// Saved Reader hero card reusing the live full-bleed cover/scene layout so opening never flashes gray (HOME-17 / Closing 13).
private struct ReaderSavedHeroCard: View {
    let entry: ModuleEntry
    let lines: [String]
    let hero: GlanceHero?
    var coverImage: CGImage? = nil

    var body: some View {
        let title = hero?.title ?? lines.first ?? ""
        let detail = hero?.detail ?? ""
        let progress = hero?.progress ?? 0
        let sceneName = SceneArt.scene(for: (hero?.itemID.uuidString ?? title))
        let isLightTop = sceneName.hasPrefix("dawn")
        ZStack {
            if let coverImage {
                Image(decorative: coverImage, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(1.18)
                    .blur(radius: 26)
                Color.black.opacity(0.46)
            } else {
                SceneArt(sceneName)
                LinearGradient(
                    colors: [
                        Color(red: 10/255, green: 24/255, blue: 24/255, opacity: 0.62),
                        Color(red: 10/255, green: 24/255, blue: 24/255, opacity: 0.82),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            HStack(alignment: .top, spacing: 18) {
                Group {
                    if let coverImage {
                        Image(decorative: coverImage, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack(alignment: .topLeading) {
                            SceneArt(sceneName)
                            Text(title)
                                .font(.custom("Geist Serif", size: 19, relativeTo: .headline))
                                .foregroundStyle(isLightTop ? Color(red: 61/255, green: 44/255, blue: 58/255) : .white)
                                .shadow(color: isLightTop ? .clear : Color.black.opacity(0.35), radius: 4, x: 0, y: 1)
                                .padding(10)
                                .multilineTextAlignment(.leading)
                        }
                    }
                }
                .frame(width: 126, height: 184)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: Color.black.opacity(0.28), radius: 10, x: 0, y: 6)

                VStack(alignment: .leading, spacing: 0) {
                    TileHeader(entry.name, systemImage: entry.systemImage, onPhoto: true)
                    Text(title)
                        .font(.custom("Geist Serif", size: 30, relativeTo: .title))
                        .lineSpacing(-2)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.custom("Geist", size: 14, relativeTo: .subheadline))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if progress > 0 {
                        GeometryReader { proxy in
                            Capsule()
                                .fill(Color.white.opacity(0.3))
                                .overlay(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white)
                                        .frame(width: max(4, proxy.size.width * min(max(progress, 0), 1)))
                                }
                        }
                        .frame(height: 4)
                        .padding(.bottom, 14)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.caption.weight(.bold))
                        Text("Listen")
                            .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                    }
                    .foregroundStyle(Color(red: 17/255, green: 17/255, blue: 17/255))
                    .padding(.horizontal, 16)
                    .frame(height: 42)
                    .background(Color.white, in: Capsule())
                    .shadow(color: Color.black.opacity(0.18), radius: 8, x: 0, y: 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

/// Saved Calendar tile matching the live card layout while Calendar loads (HOME-17).
public struct SavedCalendarHomeTile: View {
    private let lines: [String]

    public init(lines: [String]) {
        self.lines = lines
    }

    /// Parses `CalendarModel.glanceLine(for:at:)` ("Dentist, 10:41 AM") or legacy "Title · Time".
    static func parseFirstLine(_ line: String) -> (title: String, time: String) {
        if let range = line.range(of: "·") {
            return (
                line[..<range.lowerBound].trimmingCharacters(in: .whitespaces),
                line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            )
        }
        if let range = line.range(of: ", ", options: .backwards) {
            return (
                line[..<range.lowerBound].trimmingCharacters(in: .whitespaces),
                line[range.upperBound...].trimmingCharacters(in: .whitespaces)
            )
        }
        return (line, "")
    }

    public var body: some View {
        let theme = Theme.current
        let parsed = Self.parseFirstLine(lines.first ?? "")
        let eventTitle = parsed.title
        let eventTime = parsed.time
        let subtitle = lines.dropFirst().first ?? ""
        VStack(alignment: .leading, spacing: 0) {
            TileHeader("Calendar", systemImage: "calendar")
            if !eventTime.isEmpty {
                Text(eventTime)
                    .font(.custom("Geist", size: 38, relativeTo: .largeTitle).weight(.light))
                    .tracking(-1.0)
                    .monospacedDigit()
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.top, Space.s2)
            }
            Spacer(minLength: Space.s2)
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(theme.eventBar.color)
                    .frame(width: 4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(eventTitle)
                        .font(.custom("Geist", size: 15, relativeTo: .subheadline).weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.custom("Geist", size: 13, relativeTo: .footnote))
                            .foregroundStyle(theme.eventDetail.color)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.eventFill.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .tilePadding()
    }
}

/// Saved Tasks tile matching the live card layout while Tasks loads (HOME-17).
public struct SavedTasksHomeTile: View {
    private let lines: [String]

    public init(lines: [String]) {
        self.lines = lines
    }

    public var body: some View {
        let theme = Theme.current
        let countLine = lines.first.flatMap { $0.contains(" of ") || $0.contains(" left") ? $0 : nil }
        let items = Array((countLine == nil ? lines : Array(lines.dropFirst())).prefix(4))
        let colors = [theme.teal.color, theme.gold.color, theme.clay.color, theme.plum.color]
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s1) {
                TileHeader("Tasks", systemImage: "checklist")
                if let countLine {
                    Text(countLine)
                        .font(Typeface.tileName)
                        .monospacedDigit()
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, title in
                    HStack(spacing: Space.s2) {
                        Circle()
                            .strokeBorder(colors[index % colors.count], lineWidth: 1.8)
                            .frame(width: Space.s4 + Space.s1 / 2, height: Space.s4 + Space.s1 / 2)
                        Text(title)
                            .font(Typeface.tileRow)
                            .foregroundStyle(theme.textPrimary.color)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(minHeight: Space.s5 + Space.s1 / 2)
                    }
                    .frame(minHeight: Space.s5 + Space.s1 / 2)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tilePadding()
    }
}

/// First-use Reader hero card matching `homeNew()` in the approved mockup.
private struct ReaderFirstUseCard: View {
    let onAdd: () -> Void

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            Image(systemName: "book")
                .font(.title2)
                .foregroundStyle(theme.textPrimary.color)
                .frame(width: Space.s8, height: Space.s8)
                .background(theme.chip.color, in: Circle())
                .accessibilityHidden(true)
            Text("Start reading")
                .font(Typeface.title)
                .foregroundStyle(theme.textPrimary.color)
            HeaderPill("Add a book or file", isProminent: true, action: onAdd)
                .tileControl()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Space.s4)
    }
}

/// Calm first-use content for every non-hero tile on a new account (HOME-04, approved mockup).
private struct FirstUseTile: View {
    let module: ModuleEntry

    var body: some View {
        let theme = Theme.current
        let spec = firstUse(for: module.id, theme: theme)
        VStack(alignment: .leading, spacing: Space.s2) {
            TileHeader(module.name, systemImage: module.systemImage)
            if module.id == .calendar {
                TimelineView(.everyMinute) { context in
                    let day = Calendar.current.component(.day, from: context.date)
                    Text("\(day)")
                        .font(Typeface.number)
                        .foregroundStyle(theme.textPrimary.color)
                        .monospacedDigit()
                }
                Spacer(minLength: Space.s1)
                Text("Nothing today")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
            } else if module.id == .clock {
                TimelineView(.everyMinute) { context in
                    Text(context.date.formatted(.dateTime.hour().minute()))
                        .font(Typeface.number)
                        .foregroundStyle(theme.textPrimary.color)
                        .monospacedDigit()
                }
            } else {
                Spacer(minLength: 0)
                VStack(spacing: Space.s2) {
                    Image(systemName: spec.icon)
                        .font(.title2)
                        .foregroundStyle(spec.color)
                        .accessibilityHidden(true)
                    Text(spec.label)
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textPrimary.color)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
        }
        .tilePadding()
    }

    private func firstUse(for id: ModuleID, theme: Theme) -> (icon: String, color: Color, label: String) {
        switch id {
        case .messages: ("bubble.left", theme.blue.color, "Message someone")
        case .tasks: ("checklist", theme.teal.color, "Add a task")
        case .mail: ("envelope", theme.blue.color, "Your address is ready")
        case .social: ("person.2", theme.clay.color, "Find people")
        case .photos: ("photo.on.rectangle", theme.gold.color, "Add photos")
        case .contacts: ("person.crop.circle", theme.plum.color, "Add a person")
        case .weather: ("cloud.sun", theme.blue.color, "Add a place")
        case .hiking: ("figure.hiking", theme.pine.color, "Find trails")
        case .health: ("heart", theme.clay.color, "Set a goal")
        case .player: ("music.note", theme.plum.color, "Add music")
        case .news: ("newspaper", theme.pine.color, "Choose sources")
        default: (module.systemImage, theme.textSecondary.color, "Open \(module.name)")
        }
    }
}
