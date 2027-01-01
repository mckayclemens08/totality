import AuthenticationServices
import SwiftUI
import TotalityCore
import TotalityUI

/// The Calendar's front screen: one header, and whichever of the four views is showing.
public struct CalendarHomeView: View {
    /// How far a swipe has to go, so a scroll that drifts sideways doesn't change the page.
    private static let swipeDistance = Space.s7

    @Bindable private var model: CalendarModel
    private let onClose: (() -> Void)?
    private let onOpen: (ContentRef) -> Void
    @State private var path: [CalendarEntry] = []
    @State private var creating: EventDraft?
    @State private var showingSources = false
    @State private var showingAlerts = false
    @State private var searching = false
    #if DEBUG
    @State private var showingSampleInvite = false
    #endif
    @State private var nowRequest = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var movingForward = true
    @State private var hasLoaded = false
    @Environment(\.calendarHandoffs) private var calendarHandoffs
    @Environment(\.isOffline) private var isOffline

    private struct ForecastRequest: Equatable {
        let day: CalendarDay
        let locations: [String]
    }

    public init(model: CalendarModel, onClose: (() -> Void)? = nil, onOpen: @escaping (ContentRef) -> Void = { _ in }) {
        self.model = model
        self.onClose = onClose
        self.onOpen = onOpen
    }

    public var body: some View {
        let theme = Theme.current
        return NavigationStack(path: $path) {
            content
                .background(Backdrop())
                .edgeSwipeBack(onClose, closesModule: true)
                .clearsBottomBar()
                .navigationDestination(for: CalendarEntry.self) { entry in
                    EventDetailView(entry: entry, model: model, onOpen: onOpen) { path.removeAll() }
                        .clearsBottomBar()
                }
                .navigationDestination(isPresented: $searching) {
                    CalendarSearchView(model: model) { entry in path.append(entry) } onBack: { searching = false }
                        .clearsBottomBar()
                }
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                // The Calendar draws its own header (redesign, 2026-11-17).
                .toolbar(.hidden, for: .navigationBar)
                #else
                .navigationTitle("Calendar")
                #endif
        }
        .tint(theme.accent.color)
        .onHomeShortcut(.newEvent, ready: model.phase == .ready) { creating = model.newDraft() }
        .safeAreaInset(edge: .bottom) {
            if model.skippedAlerts > 0, path.isEmpty {
                Text("\(model.skippedAlerts) \(model.skippedAlerts == 1 ? "alert is" : "alerts are") waiting. Totality keeps \(ReminderPlanner.limit) calendar alerts set at once. The rest are set up as these ring and when you open Calendar.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(Space.s4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .padding(.horizontal, Space.s4)
            }
        }
        .pageCover(isPresented: isCreating) {
            if let creating {
                NavigationStack {
                    EventEditorView(model: model, draft: creating, occurrence: nil, onDone: { self.creating = nil })
                }
                .tint(theme.accent.color)
            }
        }
        .sheet(isPresented: $showingSources) {
            NavigationStack {
                DeviceCalendarsView(model: model) { showingSources = false }
            }
            .tint(theme.accent.color)
        }
        .sheet(isPresented: $showingAlerts) {
            DefaultAlertsSheet(model: model) { showingAlerts = false }
                .tint(theme.accent.color)
                .presentationDetents([.medium, .large])
        }
        .alert("Calendar", isPresented: noticeShown) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
        #if DEBUG
        .sheet(isPresented: $showingSampleInvite) {
            CalendarInviteSheet(data: CalendarModel.sampleInvite, sender: CalendarFileSender(address: "school@example.com", name: "Utah Snow School", proved: true), model: model,
                                onClose: { showingSampleInvite = false }, onOpen: { _ in showingSampleInvite = false })
        }
        #endif
        .task {
            model.showFront()
            await model.load()
            guard !Task.isCancelled else { return }
            model.takeRequestedDay()
            hasLoaded = true
            #if DEBUG
            model.openDebugMode()
            switch model.debugRoute {
            case "calendars": showingSources = true
            case "cal-alerts": showingAlerts = true
            case "cal-search": searching = true
            case "event-new", "m-repeat-new": creating = model.newDraft()
            case "cal-event", "cal-del", "guests", "m-repeat", "m-event":
                // m-event is the hold menu, which a photograph can't open; the list it hangs from is shown.
                if model.debugRoute != "m-event", let first = model.debugEntry ?? model.connectionSampleEntry { path = [first] }
            case "invite-in": showingSampleInvite = true
            default: break
            }
            #endif
            if let entry = model.takeRequestedEntry() { path = [entry] }
        }
        .onChange(of: model.requestedHit) {
            guard hasLoaded, let entry = model.takeRequestedEntry() else { return }
            path = [entry]
        }
        .onChange(of: model.events.map { "\($0.id):\($0.updatedAt.timeIntervalSince1970)" }) {
            guard hasLoaded, model.requestedHit != nil, let entry = model.takeRequestedEntry() else { return }
            path = [entry]
        }
        .task(id: ForecastRequest(day: model.selectedDay, locations: model.forecastLocations)) { await model.reloadDayForecast() }
        .task(id: [model.today, model.selectedDay]) { await model.loadForecasts() }
        // The app keeps every source fresh before the Calendar opens. Pulling down asks straight away.
        .pullsToRefresh(with: model.refresher)
    }

    private var isCreating: Binding<Bool> {
        Binding(get: { creating != nil }, set: { if !$0 { creating = nil } })
    }

    private var noticeShown: Binding<Bool> {
        Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })
    }

    /// As on the mockup's front page: the large title at the left, New event and More at the right, and
    /// the four views as pills under it. Home is on the bottom bar, and the edge swipe still goes back.
    @ViewBuilder private var header: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack(spacing: Space.s2) {
                    Spacer(minLength: 0)
                    buttons.dynamicTypeSize(...DynamicTypeSize.accessibility1)
                }
                largeTitle
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
        } else {
            HStack(spacing: Space.s2) {
                largeTitle.lineLimit(1).minimumScaleFactor(0.6)
                Spacer(minLength: Space.s2)
                buttons
            }
            .frame(minHeight: Metric.headerButton)
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
        }
    }

    private var largeTitle: some View {
        Text(model.phase == .ready ? model.frontTitle : "Calendar")
            .font(Typeface.hero)
            .foregroundStyle(Theme.current.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
            .accessibilityAction(named: "Previous") { move(by: -1) }
            .accessibilityAction(named: "Next") { move(by: 1) }
    }

    @ViewBuilder private var buttons: some View {
        if model.phase == .ready {
            #if os(macOS)
            if model.canMove {
                HeaderButton("Previous", systemImage: "chevron.left") { move(by: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                HeaderButton("Next", systemImage: "chevron.right") { move(by: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
            #endif
            HeaderButton("New event", systemImage: "plus") { creating = model.newDraft() }
                .keyboardShortcut("n", modifiers: .command)
            HeaderMenu("More", systemImage: "ellipsis") {
                Button("Search", systemImage: "magnifyingglass") { searching = true }
                Button("Calendars", systemImage: "calendar") { showingSources = true }
                Button("Default alerts", systemImage: "bell") { showingAlerts = true }
                if model.mode == .day || (model.mode == .week && model.weekSpan == 7), model.visibleDays.contains(model.today) {
                    Button("Now", systemImage: "clock") { nowRequest += 1 }
                }
                if model.mode == .day, case .noMatch = model.placeForecast, let choose = calendarHandoffs.chooseWeatherPlace {
                    Button("Choose weather place", systemImage: "cloud.sun", action: choose)
                }
                Toggle("Week number", isOn: $model.showsWeekNumber)
                if let source = model.groupSource, !source.groupLayers.isEmpty {
                    Section("Groups") {
                        ForEach(source.groupLayers) { layer in
                            Toggle(layer.name, isOn: Binding(get: { layer.visible }, set: { source.setVisible($0, group: layer.id) }))
                        }
                    }
                }
                AskTotalityMenuButton(context: AIAskContext(module: .calendar))
            }
        }
    }

    private func pillName(_ mode: CalendarModel.Mode) -> String {
        switch mode {
        case .month, .day: model.name(of: mode)
        case .week: model.weekSpan == 7 ? "Week" : "\(model.weekSpan) days"
        case .schedule: "List"
        }
    }

    @ViewBuilder private var content: some View {
        VStack(spacing: Space.s3) {
            header
            if model.phase == .ready {
                FilterPills(CalendarModel.Mode.allCases, selection: $model.mode, title: pillName)
                    .contentMargins(.horizontal, Space.s4, for: .scrollContent)
            }
            phaseContent
        }
        // The month and the list show tasks and birthdays too; the day pages ask for their own.
        .task(id: LinkedRequest(ready: model.phase == .ready, days: model.linkedDays)) {
            let days = model.linkedDays
            if model.phase == .ready, !days.isEmpty { await model.loadLinked(days: days) }
        }
    }

    private struct LinkedRequest: Equatable {
        let ready: Bool
        let days: [CalendarDay]
    }

    private func open(_ entry: CalendarEntry) {
        if !model.openLinked(entry) { path.append(entry) }
    }

    /// With no weather line to share, Today sits beside the week strip instead of taking a line of its own.
    private var isTodayBesideStrip: Bool {
        model.mode == .day && model.dayForecast == nil && model.forecastLocations.isEmpty && !typeSize.isAccessibilitySize
    }

    private var todayPill: some View {
        HeaderPill("Today") {
            movingForward = model.selectedDay < model.today
            withMotion(Motion.snappy) { model.showToday() }
            nowRequest += 1
        }
        .padding(.trailing, Space.s4)
    }

    /// The day's forecast with Today beside it on the day; elsewhere Today only when it has somewhere to go.
    @ViewBuilder private var todayRow: some View {
        if !isTodayBesideStrip, model.mode == .day || !model.isShowingToday {
            HStack(spacing: Space.s2) {
                if model.mode == .day { forecastRow }
                Spacer(minLength: 0)
                todayPill
            }
        }
    }

    @ViewBuilder private var phaseContent: some View {
        switch model.phase {
        case .loading:
            SkeletonList(rows: 6)
                .statePage(top: 0)
        case .failed:
            ProblemCard(
                "Your calendar didn't open", systemImage: "exclamationmark.triangle",
                detail: "This device's storage couldn't be read. Close the Calendar and try again."
            )
            .statePage(top: 0)
        case .ready:
            VStack(spacing: Space.s3) {
                if isOffline {
                    OfflineLine()
                        .padding(.horizontal, Space.s4)
                }
                if model.refreshFailed {
                    FailedRefreshCard(hasSaved: !model.events.isEmpty) { Task { await model.load() } }
                        .padding(.horizontal, Space.s4)
                }
                if model.mode == .day {
                    HStack(spacing: 0) {
                        WeekStrip(model: model)
                        if isTodayBesideStrip { todayPill }
                    }
                }
                todayRow
                UnreadableNote(model: model)
                RefreshStatusLine(model.refresher)
                GoogleSyncNote(model: model)
                page
                    .id(model.title)
                    .transition(Motion.isReduced ? .opacity : .push(from: movingForward ? .trailing : .leading))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Keeps a page sliding in from the side under the header, and still runs behind the
                    // home indicator like every other page.
                    .mask { Rectangle().ignoresSafeArea(edges: .bottom) }
            }
            #if os(iOS)
            .simultaneousGesture(swipe)
            #endif
        }
    }

    @ViewBuilder private var forecastRow: some View {
        if model.mode == .day, !model.forecastLocations.isEmpty {
            if model.isCheckingPlaceForecast || model.placeForecast == nil {
                forecastStatus("Checking event weather…", checking: true)
            } else {
                switch model.placeForecast {
                case .ready(let result): DayForecastChip(forecast: result.day, matchedToEvent: true)
                case .stale(let result):
                    forecastStatus("\(result.day.place) forecast is out of date.", action: checkEventWeather)
                case .missing(let place):
                    forecastStatus("No cached forecast for \(place).", action: checkEventWeather)
                case .outsideForecast(let place):
                    forecastStatus("No forecast for \(place) on this date.")
                // No saved place: no line at all. Choosing one is in More.
                case .noMatch: EmptyView()
                case .failed(let place):
                    forecastStatus("Couldn’t check weather for \(place).", action: checkEventWeather)
                case nil: EmptyView()
                }
            }
        } else if let forecast = model.dayForecast {
            DayForecastChip(forecast: forecast)
        }
    }

    private func forecastStatus(_ status: String, checking: Bool = false, action: (() -> Void)? = nil) -> some View {
        HStack(spacing: Space.s2) {
            if checking { ProgressView().accessibilityHidden(true) }
            Text(status).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
            if let action { HeaderPill("Check weather", action: action) }
        }
        .padding(.horizontal, Space.s4)
    }

    private func checkEventWeather() {
        Task { await model.checkEventWeather() }
    }

    @ViewBuilder private var page: some View {
        switch model.mode {
        case .month:
            MonthView(
                model: model, onOpen: { open($0) },
                onNew: { creating = model.newDraft() }
            )
        case .week where model.weekSpan < 7:
            DayColumnsView(model: model, onOpen: { path.append($0) }) { creating = model.newDraft(on: $0, hour: $1) }
        case .day, .week:
            DayTimelineView(
                model: model, onOpen: { path.append($0) }, onNew: { creating = model.newDraft(on: $0, hour: $1) },
                onSpan: { creating = model.newDraft(on: $0, fromMinute: $1, toMinute: $2) }, nowRequest: nowRequest
            )
        case .schedule:
            schedule
        }
    }

    private func move(by steps: Int) {
        guard model.canMove else { return }
        movingForward = steps > 0
        withMotion(Motion.snappy) { model.move(by: steps) }
    }

    #if os(iOS)
    private var swipe: some Gesture {
        DragGesture(minimumDistance: Space.s5).onEnded { drag in
            let across = drag.translation.width
            guard abs(across) > Self.swipeDistance, abs(across) > abs(drag.translation.height) * 2 else { return }
            move(by: across < 0 ? 1 : -1)
        }
    }
    #endif

    @ViewBuilder private var schedule: some View {
        let theme = Theme.current
        let days = model.listDays
        if days.isEmpty && model.unreadable == 0 {
            EmptyCard(
                "Nothing coming up", systemImage: "calendar",
                detail: model.isSynced
                    ? "Events you add here are encrypted, and sync between your devices."
                    : "Events you add here are encrypted and aren't synced between your devices yet."
            ) {
                HeaderPill("New event", isProminent: true) { creating = model.newDraft() }
            }
            .statePage(top: 0)
        } else {
            let next = model.nextEntry?.id
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.s3, pinnedViews: .sectionHeaders) {
                    ForEach(days, id: \.day) { day in
                        Section {
                            ForEach(day.entries) { entry in
                                EventTile(entry: entry, isNext: entry.id == next, detail: scheduleDetail(entry, on: day.day))
                                    .tappable { open(entry) }
                                    .eventHoldMenu(entry, model: model)
                            }
                        } header: {
                            Text(scheduleHeading(day.day))
                                .font(Typeface.caption.weight(.semibold))
                                .foregroundStyle(theme.textSecondary.color)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, Space.s1)
                                .background(Backdrop())
                        }
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s6)
            }
            .topScrollFade()
        }
    }

    /// "Today", "Saturday", and the date once a weekday alone would be unclear.
    private func scheduleHeading(_ day: CalendarDay) -> String {
        if day == model.today { return "Today" }
        if day < model.today.adding(days: 7, in: model.display) { return model.written(day, .dateTime.weekday(.wide)) }
        return model.written(day, .dateTime.weekday(.wide).month(.wide).day())
    }

    private func scheduleDetail(_ entry: CalendarEntry, on day: CalendarDay) -> String {
        guard let forecast = model.forecasts[day] else { return model.detail(of: entry) }
        return "\(model.detail(of: entry)) · \(forecast.high)° and \(forecast.conditions.lowercased())"
    }
}

/// The groups that see free time without asking each time. Stopping one takes effect at once.
struct FreeTimeSheet: View {
    let shares: (@MainActor @Sendable () -> [FreeTimeShare])?
    let stop: (@MainActor @Sendable (String) -> Void)?
    let onDone: () -> Void

    var body: some View {
        let current = shares?() ?? []
        VStack(spacing: Space.s3) {
            ModuleHeader("Who sees when I’m free", backTitle: "Close", onBack: onDone)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            ScrollView {
                if current.isEmpty {
                    EmptyCard("Nobody", systemImage: "eye.slash")
                        .padding(Space.s4)
                } else {
                    GlassGroup {
                        LazyVStack(spacing: Space.s3) {
                            ForEach(current) { share in
                                HStack(spacing: Space.s2) {
                                    Text(share.name).font(Typeface.body).frame(maxWidth: .infinity, alignment: .leading)
                                    HeaderPill("Stop") { stop?(share.id) }
                                        .accessibilityLabel("Stop showing \(share.name) when I’m free")
                                }
                            }
                        }
                        .padding(.vertical, Space.s2)
                    }
                    .padding(Space.s4)
                }
            }
            .topScrollFade()
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop())
    }
}

/// The week around the chosen day, over the Day view: the chosen day filled with the accent, and a dot
/// under each day that has something on it.
struct WeekStrip: View {
    let model: CalendarModel

    var body: some View {
        HStack(spacing: Space.s1 / 2) {
            ForEach(model.stripDays, id: \.self) { day in
                cell(day)
            }
        }
        .padding(Space.s1 + Space.s1 / 2)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
        .padding(.horizontal, Space.s4)
        // Seven to a row only fit up to here.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func cell(_ day: CalendarDay) -> some View {
        let theme = Theme.current
        let isChosen = day == model.selectedDay
        let hasEvents = !model.entries(on: day).isEmpty
        return VStack(spacing: Space.s1 / 2) {
            Text(model.written(day, .dateTime.weekday(.narrow)))
                .font(Typeface.micro)
                .foregroundStyle(isChosen ? theme.accentOn.color : theme.textSecondary.color)
            Text("\(day.day)")
                .font(Typeface.callout)
                .monospacedDigit()
                .foregroundStyle(isChosen ? theme.accentOn.color : theme.textPrimary.color)
            Circle()
                .fill(isChosen ? theme.accentOn.color : theme.accent.color)
                .frame(width: Space.s1, height: Space.s1)
                .opacity(hasEvents ? 1 : 0)
        }
        .padding(.vertical, Space.s1)
        .frame(maxWidth: .infinity)
        .background {
            if isChosen {
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous).fill(theme.accent.color)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.written(day, .dateTime.weekday(.wide).month(.wide).day()))
        .accessibilityValue(hasEvents ? "Has events" : "")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .tappable { withMotion(Motion.snappy) { model.select(day) } }
    }
}

/// The one note that stays on the main screen, because it's a problem the person should see.
struct UnreadableNote: View {
    let model: CalendarModel

    private var text: String {
        model.unreadable == 1
            ? "1 event can't be opened on this device."
            : "\(model.unreadable) events can't be opened on this device."
    }

    var body: some View {
        if model.unreadable > 0 {
            Label(text, systemImage: "lock.slash")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.danger.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.s4)
        }
    }
}

/// Says when Google Calendar couldn't be read, and why.
struct GoogleSyncNote: View {
    let model: CalendarModel

    var body: some View {
        // RefreshStatusLine already covers connection problems common to every calendar.
        if model.refresher.problem == nil, let status = model.googleStatus {
            StateBanner(status, systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                .padding(.horizontal, Space.s4)
        }
    }
}

struct CalendarMessage: View {
    let systemImage: String
    let title: String
    var detail: String? = nil

    var body: some View {
        EmptyCard(title, systemImage: systemImage, detail: detail)
            .statePage(top: 0)
    }
}

struct DeviceCalendarsView: View {
    @Environment(\.calendarHandoffs) private var handoffs
    @State private var showingFreeTime = false
    let model: CalendarModel
    let onDone: () -> Void
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var disconnecting: String?
    @State private var disconnectingAlsoEnds: Set<GoogleUse> = []

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Calendars", backTitle: "Close", onBack: onDone)
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    GlassGroup {
                        VStack(alignment: .leading, spacing: Space.s3) {
                            Toggle("Totality", isOn: Binding(get: { model.showsOwnEvents }, set: { model.setShowsOwnEvents($0) }))
                            if let source = model.groupSource {
                                ForEach(source.groupLayers) { layer in
                                    Toggle(layer.name, isOn: Binding(get: { layer.visible }, set: { source.setVisible($0, group: layer.id) }))
                                }
                            }
                            // Said only where it warns of a loss.
                            if !model.isSynced {
                                Text("Events you add here are encrypted, and can't be recovered on a new device yet.")
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        .padding(.vertical, Space.s2)
                    }
                    if model.canUseGoogle { GoogleCalendarsSection(model: model, signingIn: signIn, disconnect: askToDisconnect) }
                    switch model.deviceAccess {
                    case .notAsked:
                        GlassGroup {
                            VStack(alignment: .leading, spacing: Space.s3) {
                                Text("Calendars on this iPhone are read only, and Totality doesn't encrypt them.")
                                    .font(Typeface.body)
                                    .foregroundStyle(theme.textSecondary.color)
                                HeaderPill("Show my calendars") { Task { await model.allowDeviceCalendars() } }
                            }
                            .padding(.vertical, Space.s2)
                        }
                    case .denied:
                        GlassGroup {
                            VStack(alignment: .leading, spacing: Space.s3) {
                                Text("Totality can't see this device's calendars. You can allow it in Settings. Totality's own events and Google calendars still work.")
                                    .font(Typeface.body)
                                    .foregroundStyle(theme.textSecondary.color)
                                SystemSettingsPill()
                            }
                            .padding(.vertical, Space.s2)
                        }
                    case .allowed:
                        VStack(alignment: .leading, spacing: Space.s2) {
                            SectionLabel("On this iPhone")
                            GlassGroup {
                                VStack(alignment: .leading, spacing: Space.s3) {
                                    if model.deviceCalendars.isEmpty {
                                        Text("There are no calendars on this device yet.")
                                            .font(Typeface.body)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                    ForEach(model.deviceCalendars) { calendar in
                                        Toggle(isOn: visible(calendar)) {
                                            VStack(alignment: .leading, spacing: Space.s1) {
                                                Text(calendar.title).font(Typeface.body)
                                                Text(calendar.account.isEmpty || calendar.account == calendar.title ? "Read only" : "Read only · \(calendar.account)")
                                                    .font(Typeface.caption)
                                                    .foregroundStyle(theme.textSecondary.color)
                                            }
                                        }
                                    }
                                }
                                .padding(.vertical, Space.s2)
                            }
                        }
                    }
                    if let shares = handoffs.freeTimeShares?() { freeTimeRow(shares) }
                }
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
            }
            .topScrollFade()
        }
        .background(Backdrop())
        .tint(Theme.current.accent.color)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .confirmationDialog(
            "Disconnect \(disconnecting ?? "this Google account")?", isPresented: isDisconnecting, titleVisibility: .visible,
            presenting: disconnecting
        ) { account in
            Button("Disconnect", role: .destructive) { Task { await model.disconnectGoogle(account) } }
        } message: { _ in
            Text(GoogleCalendarWording.disconnecting(alsoEnds: disconnectingAlsoEnds))
        }
    }

    private func freeTimeRow(_ shares: [FreeTimeShare]) -> some View {
        GlassGroup {
            Button {
                showingFreeTime = true
            } label: {
                SideBySide {
                    Text("Who sees when I’m free").frame(maxWidth: .infinity, alignment: .leading)
                    Text(shares.isEmpty ? "Nobody" : shares.map(\.name).formatted(.list(type: .and)))
                        .foregroundStyle(Theme.current.textSecondary.color)
                }
                .padding(.vertical, Space.s2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .sheet(isPresented: $showingFreeTime) {
            FreeTimeSheet(shares: handoffs.freeTimeShares, stop: handoffs.stopSharingFreeTime) { showingFreeTime = false }
                .presentationDetents([.medium, .large])
        }
    }

    private var signIn: GoogleWebSignIn {
        let session = webAuthenticationSession
        return { page, scheme in
            try await session.authenticate(using: page, callbackURLScheme: scheme, preferredBrowserSession: .shared)
        }
    }

    private func askToDisconnect(_ account: String) {
        Task {
            disconnectingAlsoEnds = await model.googleAlsoEnds(account)
            disconnecting = account
        }
    }

    private var isDisconnecting: Binding<Bool> {
        Binding(get: { disconnecting != nil }, set: { if !$0 { disconnecting = nil } })
    }

    private func visible(_ calendar: DeviceCalendar) -> Binding<Bool> {
        Binding(
            get: { !model.hiddenCalendars.contains(calendar.id) },
            set: { model.setVisible($0, calendar: calendar) }
        )
    }
}
