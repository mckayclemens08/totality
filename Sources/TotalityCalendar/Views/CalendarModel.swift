import AuthenticationServices
import Foundation
import Observation
import TotalityCore

/// Opens Google's page in the system's web sign-in sheet and hands back where Google sent the person.
public typealias GoogleWebSignIn = @MainActor (_ page: URL, _ callbackScheme: String) async throws -> URL

/// One row on a calendar: either the person's own event or one read from the device.
public struct CalendarEntry: Identifiable, Sendable, Hashable {
    public enum Source: Sendable, Hashable {
        case own(EventOccurrence)
        case device(DeviceEvent)
        /// Another module's item with a time, like a task (step 4 of issue 123). Shown on the day's
        /// timeline only, lighter than events, and opened by its own module.
        case linked(AgendaItem)
    }

    public let source: Source

    public var id: String {
        switch source {
        case .own(let occurrence): "own-\(occurrence.id)"
        case .device(let event): "device-\(event.id)"
        case .linked(let item): "linked-\(item.module?.rawValue ?? "")-\(item.id)"
        }
    }

    public var title: String {
        switch source {
        case .own(let occurrence): occurrence.event.displayTitle
        case .device(let event): event.title.isEmpty ? "Untitled event" : event.title
        case .linked(let item): item.title
        }
    }

    public var notes: String {
        switch source {
        case .own(let occurrence): occurrence.event.notes
        case .device(let event): event.notes
        case .linked: ""
        }
    }

    public var location: String {
        switch source {
        case .own(let occurrence): occurrence.event.location
        case .device(let event): event.location
        case .linked(let item): item.detail ?? ""
        }
    }

    public var isAllDay: Bool {
        switch source {
        case .own(let occurrence): occurrence.event.isAllDay
        case .device(let event): event.isAllDay
        case .linked(let item): item.isAllDay
        }
    }

    public var start: Date {
        switch source {
        case .own(let occurrence): occurrence.start
        case .device(let event): event.start
        case .linked(let item): item.start
        }
    }

    public var end: Date {
        switch source {
        case .own(let occurrence): occurrence.end
        case .device(let event): event.end
        case .linked(let item): item.end
        }
    }

    /// Totality and Google store inclusive all-day wall dates.
    public func dayBounds(in display: Calendar) -> (first: CalendarDay, last: CalendarDay) {
        if case .own(let occurrence) = source, occurrence.event.isAllDay {
            return (CalendarDay(start, in: occurrence.event.ownCalendar), CalendarDay(end, in: occurrence.event.ownCalendar))
        }
        if case .device(let event) = source, event.google != nil, isAllDay {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = .gmt
            return (CalendarDay(start, in: utc), CalendarDay(end, in: utc))
        }
        return (CalendarDay(start, in: display), CalendarDay(end > start ? end.addingTimeInterval(-1) : start, in: display))
    }

    func days(in display: Calendar) -> [CalendarDay] {
        let (first, last) = dayBounds(in: display)
        var days = [first]
        while let latest = days.last, latest < last, days.count < 366 {
            days.append(latest.adding(days: 1, in: display))
        }
        return days
    }
}

/// What the editor works on, in the person's own time.
public struct EventDraft: Equatable, Sendable {
    public var title = ""
    public var location = ""
    public var notes = ""
    public var start: Date
    public var end: Date
    public var isAllDay = false
    public var frequency: RepeatRule.Frequency?
    /// "Something else": every so many, and which weekdays.
    public var spacing = RepeatSpacing()
    var cameFrom: CalendarFileSource?
    public var until: Date?
    /// Minutes before the start for each alert, earliest ring first. All-day ones count back from the
    /// all-day hour on the Notifications page.
    public var alerts: [Int] = []
    public var attachments: [ContentRef] = []
    var inviteUID: String?
    var inviteRecurrenceID: Date?
    var importedTimeZoneID: String?
    var appointmentSource: AppointmentSource?
    var callRoomID: String?
    var organizer: String?
    var inviteSequence: Int?
    var skipped: Set<Date> = []
    /// People to invite once the event is saved. Keeping them sends nothing.
    var guests: [EventGuest] = []

    /// The first alert alone, for callers that only know one.
    public var reminderMinutes: Int? {
        get { alerts.first }
        set { alerts = newValue.map { [$0] } ?? [] }
    }

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    init(_ occurrence: EventOccurrence, display: Calendar) {
        let event = occurrence.event
        title = event.title
        location = event.location
        notes = event.notes
        isAllDay = event.isAllDay
        if event.isAllDay {
            start = CalendarDay(occurrence.start, in: event.ownCalendar).start(in: display)
            end = CalendarDay(occurrence.end, in: event.ownCalendar).start(in: display)
        } else {
            start = occurrence.start
            end = occurrence.end
        }
        frequency = event.repeatRule?.frequency
        spacing = event.repeatRule?.spacing ?? RepeatSpacing()
        cameFrom = event.cameFrom
        until = event.repeatRule?.until?.start(in: display)
        alerts = event.alerts
        attachments = event.attachments
        inviteUID = event.inviteUID
        inviteRecurrenceID = event.inviteRecurrenceID
        appointmentSource = event.appointmentSource
        callRoomID = event.callRoomID
        organizer = event.organizer
        inviteSequence = event.inviteSequence
        skipped = event.skipped
    }
}

public enum EditScope: String, Codable, Sendable, Hashable {
    case thisOccurrence, thisAndLater, allOccurrences
}

/// A change waiting for the person's press on Save to Google, with what the confirm sheet shows.
public struct GoogleChange: Identifiable, Sendable, Equatable {
    public enum Action: Sendable, Equatable {
        case create(GoogleTarget)
        case update(GoogleEventKey, EditScope)
    }

    public let id = UUID()
    public let action: Action
    public let body: GoogleEventBody
    public let account: String
    public let calendarTitle: String
    /// Google won't email them, and the sheet says so.
    public let hasGuests: Bool
    /// Later changed occurrences the person agreed to set back to the series.
    public var reverting = 0
}

/// What the Calendar screens show. Own events live in the vault. Device events stay in memory here.
@MainActor
@Observable
public final class CalendarModel {
    public enum Phase: Equatable {
        case loading, ready, failed
    }

    public enum Mode: String, CaseIterable, Sendable {
        case month, day, week, schedule

        public var systemImage: String {
            switch self {
            case .month: "calendar"
            case .day: "calendar.day.timeline.left"
            case .week: "rectangle.split.3x1"
            case .schedule: "list.bullet"
            }
        }

        /// The same idea for the toolbar's raised disc: filled where a fill exists, never inside its own circle.
        public var toolbarImage: String {
            switch self {
            case .month: "calendar"
            case .day: "calendar.day.timeline.left"
            case .week: "rectangle.split.3x1.fill"
            case .schedule: "list.bullet"
            }
        }
    }

    public static let reminderChoices: [Int?] = [nil, 0, 5, 10, 15, 30, 60, 1_440]
    private static let scheduleDays = 90
    private nonisolated static let hiddenKey = "calendar.hiddenDeviceCalendars"
    /// Seven columns can't be read on a phone.
    public nonisolated static var platformWeekSpan: Int {
        #if os(macOS)
        7
        #else
        3
        #endif
    }

    public private(set) var alertRevision = 0
    public internal(set) var phase = Phase.loading {
        didSet { if (phase == .ready) != (oldValue == .ready) { alertRevision += 1 } }
    }
    public internal(set) var events: [CalendarEvent] = [] {
        didSet { if events != oldValue { alertRevision += 1 } }
    }
    public internal(set) var refreshFailed = false
    public private(set) var unreadable = 0 {
        didSet { if unreadable != oldValue { alertRevision += 1 } }
    }
    public internal(set) var deletedEventIDs: Set<UUID> = [] {
        didSet { if deletedEventIDs != oldValue { alertRevision += 1 } }
    }
    public internal(set) var deviceAccess = DeviceCalendarAccess.notAsked {
        didSet { if deviceAccess != oldValue { alertRevision += 1 } }
    }
    public internal(set) var deviceCalendars: [DeviceCalendar] = []
    public internal(set) var hiddenCalendars: Set<String>
    /// The week number on the month, which More can turn off.
    public var showsWeekNumber: Bool {
        didSet { defaults.set(!showsWeekNumber, forKey: Self.hidesWeekNumberKey) }
    }
    /// Google events whose alerts the person removed, so the defaults don't bring them back.
    private var silencedGoogle: Set<String> = []
    private nonisolated static let hidesWeekNumberKey = "calendar.hidesWeekNumber"
    public private(set) var month: CalendarDay
    public private(set) var selectedDay: CalendarDay
    public var mode: Mode {
        // The month needs its neighbours in hand before its first swipe.
        didSet { if mode == .month, oldValue != .month, phase == .ready { fillIn() } }
    }
    /// A problem to show the person, cleared when they dismiss it.
    public var notice: String?
    /// True once this device syncs, which decides what the screen can truthfully say about recovery.
    public var isSynced = false
    /// A search result to open. The home screen takes it from here.
    public var requestedHit: SearchHit?
    /// Alerts the last sync left out because iOS holds only so many at once (the Calendar says so).
    public private(set) var skippedAlerts = 0
    /// What new events start with and when all-day alerts ring, read from the Notifications page. A test
    /// can replace it.
    @ObservationIgnored public var alertDefaults: () -> CalendarAlertDefaults = { NotificationHub.shared.preferences.calendarAlerts }
    private nonisolated static let deviceAlertsKey = "calendar.deviceAlerts"
    private var requestedDay: CalendarDay?
    @ObservationIgnored public var saveAlertDefaults: (CalendarAlertDefaults) -> Void = { NotificationHub.shared.preferences.calendarAlerts = $0 }
    /// Cached forecasts for the days showing, only within ten days of today.
    var forecasts: [CalendarDay: DayForecast] = [:]

    public let display: Calendar
    public let weekSpan: Int
    let vault: CalendarVault
    let devices: any DeviceCalendarSource
    private let reminders: any ReminderScheduler
    let registry: ModuleRegistry?
    /// The Clock, reached only through the registry, for "Set an alarm" on an event (issue 204).
    var taskMaker: (any TaskMaker)? { registry?.taskMaker }
    /// Mail, for invitations and answers. Set by the app.
    @ObservationIgnored public var invitationMailer: (any InvitationMailer)?
    /// Invitations going out now, and answers already sent, so a second tap sends nothing.
    @ObservationIgnored var sendingInvitations: Set<String> = []
    @ObservationIgnored var sentAnswers: Set<String> = []
    public var alarmMaker: (any AlarmMaker)? { registry?.alarmMaker }
    private let defaults: UserDefaults
    private let clock: @Sendable () -> Date
    #if DEBUG
    private var homeSampleDate: Date?
    /// The sample event a photographed event page opens, even when the state shown has no events.
    var debugEntry: CalendarEntry?
    /// Which mockup page a photograph asked for.
    @ObservationIgnored var debugRoute: String?
    /// What the sample event shows where a sample can't ask: travel, weather and its attached file.
    @ObservationIgnored var sampleTravel: TimeInterval?
    @ObservationIgnored var sampleWeather: HourForecast?
    @ObservationIgnored var sampleFile: UUID?

    func setHomeSampleDate(_ date: Date) {
        homeSampleDate = date
        selectedDay = today
        month = today.firstOfMonth
    }
    #else
    // No samples outside test builds: travel and weather always come from the phone.
    var sampleTravel: TimeInterval? { nil }
    var sampleWeather: HourForecast? { nil }
    #endif
    /// A new event closed without being saved, in memory only, so the next New event has it.
    @ObservationIgnored var keptNewEvent: KeptNewEvent?

    private func now() -> Date {
        #if DEBUG
        if let homeSampleDate { return homeSampleDate }
        #endif
        return clock()
    }
    private var deviceEvents: [DeviceEvent] = [] {
        didSet { if deviceEvents != oldValue { alertRevision += 1 } }
    }
    private let google: GoogleCalendars?
    /// Connected Google accounts and their calendars, as last kept on this device.
    public internal(set) var googleAccounts: [GoogleCalendarAccount] = [] {
        didSet { if googleAccounts != oldValue { alertRevision += 1 } }
    }
    /// Google accounts connected for Mail or Photos that haven't allowed Calendar yet.
    public private(set) var googleNeedsAllowing: [String] = []
    /// Accounts the last sync couldn't read. What was kept from before still shows.
    public private(set) var googleProblems: [String: GoogleCalendarProblem] = [:]
    /// True while Google Calendar is being read, for the spinner.
    public private(set) var isSyncingGoogle = false
    /// True while Google's page is open or its answer is being checked.
    public private(set) var isConnectingGoogle = false
    /// Accounts that allow changing events on their own calendars, and those calendars.
    public private(set) var googleEditable: Set<String> = []
    public private(set) var googleTargets: [GoogleTarget] = []
    /// True from the press on Save to Google until Google answers.
    public private(set) var isSendingToGoogle = false
    /// Changes waiting for Google, shown in the Outbox.
    public private(set) var queuedGoogle: [QueuedGoogleChange] = []
    private var googleEvents: [DeviceEvent] = [] {
        didSet { if googleEvents != oldValue { alertRevision += 1 } }
    }
    private var entriesByDay: [CalendarDay: [CalendarEntry]] = [:]
    /// Other modules' timed items, like tasks, by day. Held in memory only, never stored or sent.
    private var linkedByDay: [CalendarDay: [CalendarEntry]] = [:]
    /// What's planned for the selected day with no time yet, which can be dragged onto one (step 4).
    public internal(set) var unplanned: [AgendaItem] = []
    /// The selected day's weather from Weather's last forecast, through the registry (issue 203). In
    /// memory only; asking never fetches.
    public private(set) var dayForecast: DayForecast?
    private var forecastRead = UUID()
    private(set) var placeForecast: PlaceForecastState?
    private(set) var isCheckingPlaceForecast = false

    var forecastLocations: [String] {
        guard mode == .day, registry?.placeForecaster != nil else { return [] }
        let locations = entries(on: selectedDay).map { $0.location.trimmingCharacters(in: .whitespacesAndNewlines) }
        return Set(locations.filter { !$0.isEmpty }).sorted()
    }
    private(set) var connectionsClosed = false
    /// Opens another module's item, like a task, in its own module. Set by the app.
    @ObservationIgnored public var onOpenLinked: ((AgendaItem) -> Void)?
    private var built: (first: CalendarDay, last: CalendarDay)?

    @ObservationIgnored public let alertsBook: GoogleEventAlertsBook?
    /// In-memory copy of Google event alerts backed by the sealed synced `alertsBook` (CAL-15).
    @ObservationIgnored private var syncedDeviceAlerts: [String: [Int]]?

    public init(
        vault: CalendarVault, devices: any DeviceCalendarSource, reminders: any ReminderScheduler,
        registry: ModuleRegistry? = nil, google: GoogleCalendars? = nil, alertsBook: GoogleEventAlertsBook? = nil,
        startingMode: Mode = .month, display: Calendar = CalendarModel.personalCalendar,
        weekSpan: Int = CalendarModel.platformWeekSpan, defaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.vault = vault
        self.devices = devices
        self.reminders = reminders
        self.registry = registry
        self.google = google
        self.alertsBook = alertsBook
        self.mode = startingMode
        self.display = display
        self.weekSpan = weekSpan
        self.defaults = defaults
        self.clock = now
        let today = CalendarDay(now(), in: display)
        month = today.firstOfMonth
        selectedDay = today
        hiddenCalendars = Self.hiddenCalendars(in: defaults)
        showsWeekNumber = !defaults.bool(forKey: Self.hidesWeekNumberKey)
        refresher.add("device") { [weak self] in
            self?.refreshDeviceCalendars()
            await self?.deviceRead?.value
            return .done
        }
        refresher.add("google") { [weak self] in
            guard let self else { return .done }
            await self.refreshGoogle()
            // Passing problems show only once they last. The ones the person has to act on have their
            // own line, which shows straight away.
            let passing = self.googleProblems.values.filter(\.isPassing)
            if passing.contains(.offline) { return .offline }
            return passing.first.map { .failed($0.message) } ?? .done
        }
    }

    /// Brings every source up to date: this device's calendars, Google, and, added by the app, the
    /// person's other devices.
    public let refresher = Refresher()

    /// Reads this device's calendars again, which is quick and needs no network.
    public func refreshDeviceCalendars() {
        guard phase == .ready else { return }
        refreshDevice()
        rebuild()
    }

    /// Opaque IDs from the system, not calendar names.
    public nonisolated static func hiddenCalendars(in defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: hiddenKey) ?? [])
    }

    public nonisolated static var personalCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        calendar.locale = .autoupdatingCurrent
        return calendar
    }

    public var today: CalendarDay {
        CalendarDay(now(), in: display)
    }

    public var currentDate: Date {
        now()
    }

    public func entries(on day: CalendarDay) -> [CalendarEntry] {
        let own = entriesByDay[day] ?? []
        let overlay = groupEntries(from: day, through: day)
        return overlay.isEmpty ? own : (own + overlay).sorted(by: Self.entryOrder)
    }

    var groupSource: (any GroupEventSource)? { registry?.groupEvents }

    private func groupEntries(from first: CalendarDay, through last: CalendarDay) -> [CalendarEntry] {
        let end = last.adding(days: 1, in: display).start(in: display)
        return groupSource?.groupEvents(from: first.start(in: display), to: end).map {
            CalendarEntry(source: .linked($0))
        } ?? []
    }

    private nonisolated static func entryOrder(_ a: CalendarEntry, _ b: CalendarEntry) -> Bool {
        (a.isAllDay ? 0 : 1, a.start, a.title) < (b.isAllDay ? 0 : 1, b.start, b.title)
    }

    /// Today's week, starting where the device says weeks start.
    public var thisWeek: [CalendarDay] {
        let weekday = display.component(.weekday, from: today.start(in: display))
        let first = today.adding(days: -((weekday - display.firstWeekday + 7) % 7), in: display)
        return (0..<7).map { first.adding(days: $0, in: display) }
    }

    /// The weekday letters in the order the device starts its week.
    public var weekdayLetters: [String] {
        let symbols = display.veryShortStandaloneWeekdaySymbols
        let first = display.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    /// Days from today on that have something on them.
    public var schedule: [(day: CalendarDay, entries: [CalendarEntry])] {
        let start = today
        let end = start.adding(days: Self.scheduleDays, in: display)
        var days = entriesByDay
        for entry in groupEntries(from: start, through: end) {
            for day in entry.days(in: display) { days[day, default: []].append(entry) }
        }
        return days.keys.filter { $0 >= start && $0 <= end }.sorted().map { ($0, (days[$0] ?? []).sorted(by: Self.entryOrder)) }
    }

    /// The timed event on now, or the soonest one after it.
    public var nextEntry: CalendarEntry? {
        let current = now()
        for (_, entries) in schedule {
            if let next = entries.filter({ !$0.isAllDay && $0.end > current }).min(by: { $0.start < $1.start }) {
                return next
            }
        }
        return nil
    }

    /// For the home tile: what's next, how much is on today, then the rest of today. Nil until the
    /// Calendar opens, so a tile can't say nothing's on while it's loading.
    public var glance: ModuleGlance? {
        guard phase == .ready else { return nil }
        let current = now()
        let next = nextEntry
        let todays = entries(on: today)
        let count = switch todays.count {
        case 0: "Nothing today"
        case 1: "1 thing today"
        default: "\(todays.count) things today"
        }
        let restEntries = restOfToday(after: next)
        let rest = restEntries.map { entry in
            entry.isAllDay ? entry.title : "\(entry.start.formatted(date: .omitted, time: .shortened)) \(entry.title)"
        }
        let targets: [NotificationTarget?] = (next.map { [NotificationTarget(module: .calendar, kind: "event", item: $0.id)] } ?? [])
            + [nil]
            + restEntries.map { NotificationTarget(module: .calendar, kind: "event", item: $0.id) }
        let hasTargets = targets.contains { $0 != nil }
        return ModuleGlance(
            lines: (next.map { [glanceLine(for: $0, at: current)] } ?? []) + [count] + rest,
            isQuiet: next == nil && todays.isEmpty,
            lineTargets: hasTargets ? targets : []
        )
    }

    private func restOfToday(after next: CalendarEntry?) -> [CalendarEntry] {
        let current = now()
        return entries(on: today).filter { $0.id != next?.id && ($0.isAllDay || $0.end > current) }
    }

    /// What a line of the glance is about: an event, or today for the line that counts them.
    public func glanceTarget(at line: Int) -> Target? {
        let next = nextEntry
        let targets = (next.map { [Target.entry($0)] } ?? []) + [.day(today)] + restOfToday(after: next).map { .entry($0) }
        return targets.indices.contains(line) ? targets[line] : nil
    }

    /// When the next event is, for the square's "Next up" card: "Now until 3:00 PM", "2:30 – 3:30 PM",
    /// or with the day when it isn't today.
    public func nextUpTime(_ entry: CalendarEntry) -> String {
        let current = now()
        if entry.isAllDay {
            let first = entry.dayBounds(in: display).first
            return first <= today ? "All day" : "\(written(first, .dateTime.weekday(.abbreviated).month(.abbreviated).day())) · All day"
        }
        let end = entry.end.formatted(date: .omitted, time: .shortened)
        if entry.start <= current { return "Now until \(end)" }
        let range = "\(entry.start.formatted(date: .omitted, time: .shortened)) – \(end)"
        let first = entry.dayBounds(in: display).first
        if first == today { return range }
        return "\(written(first, .dateTime.weekday(.abbreviated).month(.abbreviated).day())), \(range)"
    }

    private func glanceLine(for entry: CalendarEntry, at current: Date) -> String {
        if !entry.isAllDay, entry.start <= current { return "\(entry.title), now" }
        if entry.dayBounds(in: display).first == today {
            return entry.isAllDay ? "\(entry.title), today" : "\(entry.title), \(entry.start.formatted(date: .omitted, time: .shortened))"
        }
        if entry.isAllDay {
            return "\(entry.title), \(written(entry.dayBounds(in: display).first, .dateTime.month(.abbreviated).day()))"
        }
        return "\(entry.title), \(entry.start.formatted(.dateTime.month(.abbreviated).day().hour().minute()))"
    }

    public func name(of mode: Mode) -> String {
        switch mode {
        case .month: "Month"
        case .day: "Day"
        case .week: weekSpan == 7 ? "Week" : "\(weekSpan) Days"
        case .schedule: "Schedule"
        }
    }

    /// The columns of the day and week timelines. A full week starts where the device says weeks start.
    public var visibleDays: [CalendarDay] {
        guard mode == .week else { return [selectedDay] }
        var first = selectedDay
        if weekSpan == 7 {
            let weekday = display.component(.weekday, from: selectedDay.start(in: display))
            first = selectedDay.adding(days: -((weekday - display.firstWeekday + 7) % 7), in: display)
        }
        return (0..<weekSpan).map { first.adding(days: $0, in: display) }
    }

    public var title: String {
        switch mode {
        case .month:
            written(month, .dateTime.month(.wide).year())
        case .day:
            written(selectedDay, .dateTime.weekday(.wide).month(.abbreviated).day())
        case .week:
            weekTitle
        case .schedule:
            name(of: .schedule)
        }
    }

    private var weekTitle: String {
        let days = visibleDays
        guard let first = days.first, let last = days.last else { return "" }
        let end = first.month == last.month ? "\(last.day)" : written(last, .dateTime.month(.abbreviated).day())
        return "\(written(first, .dateTime.month(.abbreviated).day())) to \(end)"
    }

    public func heading(for day: CalendarDay) -> String {
        if day == today { return "Today" }
        if day == today.adding(days: 1, in: display) { return "Tomorrow" }
        return written(day, .dateTime.weekday(.wide).month(.wide).day())
    }

    /// Written in the calendar's own zone, or midnight can land on the day before.
    func written(_ day: CalendarDay, _ style: Date.FormatStyle) -> String {
        written(day.start(in: display), style)
    }

    func written(_ date: Date, _ style: Date.FormatStyle) -> String {
        var style = style
        style.timeZone = display.timeZone
        style.calendar = display
        return date.formatted(style)
    }

    /// Whether Today has anywhere to go.
    public var isShowingToday: Bool {
        switch mode {
        case .month: selectedDay == today
        case .day, .week: visibleDays.contains(today)
        case .schedule: true
        }
    }

    public var canMove: Bool {
        mode != .schedule
    }

    /// Stops anything that could write, for when every blob is about to be rewritten under a new key.
    public func stopForKeyChange() async {
        connectionsClosed = true
        deviceRead?.cancel()
        deviceRead = nil
        forecastRead = UUID()
        dayForecast = nil
        placeForecast = nil
        isCheckingPlaceForecast = false
        await vault.close()
        await google?.close()
        // What was loaded goes too, so a screen that outlives its account has nothing of it to show.
        events = []
        deletedEventIDs = []
        unreadable = 0
        deviceCalendars = []
        deviceEvents = []
        googleAccounts = []
        googleNeedsAllowing = []
        googleProblems = [:]
        googleEditable = []
        googleTargets = []
        googleEvents = []
        entriesByDay = [:]
        linkedByDay = [:]
        unplanned = []
        built = nil
        requestedHit = nil
        requestedDay = nil
        notice = nil
        phase = .loading
    }

    #if DEBUG
    @ObservationIgnored public var skipsAutomaticLoad = false
    /// The photographed sample's stand-ins for a connected Google account and unplanned tasks.
    @ObservationIgnored var debugShowsGoogle = false
    @ObservationIgnored var debugUnplanned: [AgendaItem]?
    #endif

    public func load() async {
        #if DEBUG
        if skipsAutomaticLoad { return }
        #endif
        do {
            let listing = try await vault.list()
            #if DEBUG
            if skipsAutomaticLoad { return }
            #endif
            guard !connectionsClosed else { return }
            events = listing.events
            unreadable = listing.unreadable
            deletedEventIDs.formUnion(listing.deleted)
            deletedEventIDs.subtract(listing.present)
            refreshFailed = false
            phase = .ready
            // Saved events are on screen before anything slower is read, so no page opens empty.
            rebuild()
        } catch {
            if !connectionsClosed {
                if phase == .ready { refreshFailed = true } else { phase = .failed }
            }
            return
        }
        if let google {
            googleAccounts = await google.kept()
            await keepGoogleEditing(google)
            refreshGoogleEvents()
            rebuild()
        }
        await loadDeviceAlerts()
        refreshDevice()
        await deviceRead?.value
        guard !connectionsClosed else { return }
        rebuild()
        await syncReminders()
    }

    public func show(monthsFromNow offset: Int) {
        let target = month.adding(months: offset, in: display)
        select(today.firstOfMonth == target ? today : target)
    }

    public func showToday() {
        select(today)
    }

    /// Opening the Calendar always lands on the month, with today's events below (owner, 2026-10-31).
    public func showFront() {
        mode = .month
        showToday()
    }

    public func select(_ day: CalendarDay) {
        if selectedDay != day {
            forecastRead = UUID()
            dayForecast = nil
            placeForecast = nil
            isCheckingPlaceForecast = false
        }
        selectedDay = day
        month = day.firstOfMonth
        fillIn()
    }

    /// Something on the home page to show once the Calendar is open.
    public enum Target: Sendable, Hashable {
        case entry(CalendarEntry)
        case day(CalendarDay)
    }

    /// An event goes the way a search result does, so it gets the same check that it's still there.
    public func request(_ target: Target) {
        switch target {
        case .entry(let entry):
            requestedHit = linkedHit(for: entry)
        case .day(let day):
            requestedDay = day
        }
    }

    public func takeRequestedDay() {
        guard let day = requestedDay else { return }
        requestedDay = nil
        select(day)
        mode = .day
    }

    /// Goes to the day of the requested result and hands back its event. Retains the request across
    /// cache misses so a subsequent load/sync can resolve it automatically (HOME-18, cause 3).
    public func takeRequestedEntry() -> CalendarEntry? {
        guard let hit = requestedHit else { return nil }
        if hit.itemID.hasPrefix("own-"), let entry = entryForAsk(hit.itemID), let date = entry.linkedDate(in: display) {
            requestedHit = nil
            select(CalendarDay(date, in: display))
            return entry
        }
        if let entry = cachedGoogleConnection(hit.itemID).entry, let date = entry.linkedDate(in: display) {
            requestedHit = nil
            select(CalendarDay(date, in: display))
            return entry
        }
        if let date = hit.date {
            let day = CalendarDay(date, in: display)
            select(day)
            finishDeviceRead()
            if let entry = entries(on: day).first(where: { $0.id == hit.itemID }) {
                requestedHit = nil
                return entry
            }
            if let entry = entryForAsk(hit.itemID), entry.isAllDay,
               let expected = entry.connectionDays(in: display), expected.first == day {
                requestedHit = nil
                return entry
            }
        }
        if let date = hit.date { select(CalendarDay(date, in: display)) }
        // Only clear and report gone when deletion or denied access is confirmed; retain on cache miss (#5).
        if hit.itemID.hasPrefix("own-"), phase == .ready, unreadable == 0, ownConnection(hit.itemID).availability == .missing {
            requestedHit = nil
            notice = "This event is no longer here."
        } else if hit.itemID.hasPrefix("device-"), devices.access() == .denied {
            requestedHit = nil
            notice = "This event is currently unavailable."
        }
        return nil
    }

    public func dismissRequestedHit() {
        requestedHit = nil
    }

    /// Reads the occurrence's day without changing the visible day or requesting provider permissions.
    func connectionEntries(on day: CalendarDay) async -> [CalendarEntry] {
        let from = day.start(in: display)
        let to = day.adding(days: 1, in: display).start(in: display)
        guard !connectionsClosed, !Task.isCancelled else { return [] }
        let hidden = hiddenCalendars
        let outside = await Task.detached(priority: .userInitiated) { [devices] in
            let chosen = Set(devices.calendars().map(\.id)).subtracting(hidden)
            return devices.events(from: from, to: to, calendarIDs: chosen)
        }.value
        guard !connectionsClosed, !Task.isCancelled, hidden == hiddenCalendars else { return [] }
        let connected = await google?.events(from: from, to: to, display: display) ?? []
        guard !connectionsClosed, !Task.isCancelled, hidden == hiddenCalendars else { return [] }
        return (outside + connected).map { CalendarEntry(source: .device($0)) }
    }

    func cachedGoogleConnection(_ id: String) -> (entry: CalendarEntry?, availability: TaskSourceAvailability) {
        guard id.hasPrefix("device-google-") else { return (nil, .unavailable) }
        let result = GoogleCalendars.connectionEvent(String(id.dropFirst("device-".count)), in: googleAccounts, editable: googleEditable)
        if let event = result.event { return (CalendarEntry(source: .device(event)), .available) }
        return (nil, result.cancelled ? .missing : .unavailable)
    }

    func currentGoogleConnection(_ id: String) async -> (entry: CalendarEntry?, availability: TaskSourceAvailability) {
        guard id.hasPrefix("device-google-"),
              let result = await google?.connectionEvent(String(id.dropFirst("device-".count))),
              !Task.isCancelled, !connectionsClosed else { return (nil, .unavailable) }
        if let event = result.event { return (CalendarEntry(source: .device(event)), .available) }
        return (nil, result.cancelled ? .missing : .unavailable)
    }

    func currentConnectionEntry(_ entry: CalendarEntry) async -> CalendarEntry? {
        guard phase == .ready, !connectionsClosed, let date = entry.linkedDate(in: display) else { return nil }
        let day = CalendarDay(date, in: display)
        let candidates: [CalendarEntry]
        switch entry.source {
        case .own:
            return await currentOwnConnection(entry.id).entry
        case .device(let event):
            if event.google != nil { return await currentGoogleConnection(entry.id).entry }
            candidates = await connectionEntries(on: day)
        case .linked: return nil
        }
        guard !Task.isCancelled, !connectionsClosed else { return nil }
        return candidates.first { $0.id == entry.id }
    }

    func ownConnection(_ id: String) -> (entry: CalendarEntry?, availability: TaskSourceAvailability) {
        ownConnection(id, in: events, deleted: deletedEventIDs)
    }

    func currentOwnConnection(_ id: String) async -> (entry: CalendarEntry?, availability: TaskSourceAvailability) {
        guard phase == .ready, !connectionsClosed, let listing = try? await vault.list(),
              !Task.isCancelled, !connectionsClosed else { return (nil, .unavailable) }
        let deleted = listing.deleted.union(deletedEventIDs).subtracting(listing.present)
        return ownConnection(id, in: listing.events, deleted: deleted)
    }

    public func currentlyLinksCall(occurrenceID: String, roomID: String) async -> Bool {
        guard let entry = await currentOwnConnection(occurrenceID).entry,
              case .own(let occurrence) = entry.source else { return false }
        return occurrence.event.callRoomID == roomID
    }

    private func ownConnection(_ id: String, in events: [CalendarEvent], deleted: Set<UUID>)
        -> (entry: CalendarEntry?, availability: TaskSourceAvailability) {
        guard let origin = OccurrenceOrigin(entryID: id) else { return (nil, .unavailable) }
        let original = events.first { $0.id == origin.eventID }
        let exceptions = events.filter { $0.occurrenceOrigin == origin }
            .sorted { ($0.updatedAt, $0.id.uuidString) > ($1.updatedAt, $1.id.uuidString) }
        var confirmedDeletion = false
        for event in exceptions + [original].compactMap({ $0 }) {
            let start = event.occurrenceOrigin == origin ? event.start : origin.start
            let calendar = event.isAllDay ? event.ownCalendar : display
            let day = CalendarDay(start, in: calendar)
            if let occurrence = event.occurrences(from: day, through: day, in: calendar).first(where: { $0.id == origin.id }) {
                return (CalendarEntry(source: .own(occurrence)), .available)
            }
            if event.deletedOccurrences?.contains(start) == true { confirmedDeletion = true }
        }
        let detachedID = original?.detachedOccurrences?[origin.start]
        let detachedDeleted = detachedID.map { deleted.contains($0) } ?? false
        if confirmedDeletion || detachedDeleted || (original == nil && deleted.contains(origin.eventID)) {
            return (nil, .missing)
        }
        return (nil, .unavailable)
    }

    func inviteDuplicate(_ invite: CalendarInvite) async throws -> CalendarEntry? {
        guard !connectionsClosed else { throw CalendarInvite.Problem.invalid }
        let own = try await vault.list()
        let day = CalendarDay(invite.draft(in: display, alerts: []).start, in: display)
        let candidates = own.events.flatMap { event in
            let calendar = event.isAllDay ? event.ownCalendar : display
            let lookupDay: CalendarDay
            if event.inviteUID == invite.uid {
                if event.repeatRule != nil, let original = invite.originalStart {
                    lookupDay = CalendarDay(original, in: calendar)
                } else {
                    lookupDay = CalendarDay(event.start, in: calendar)
                }
            } else {
                lookupDay = day
            }
            return event.occurrences(from: lookupDay, through: lookupDay, in: calendar)
        }.map { CalendarEntry(source: .own($0)) }
        let outside = await connectionEntries(on: day)
        try Task.checkCancellation()
        guard !connectionsClosed else { throw CalendarInvite.Problem.invalid }
        var uidMatches = await Task.detached(priority: .userInitiated) { [devices, hiddenCalendars, display] in
            let chosen = Set(devices.calendars().map(\.id)).subtracting(hiddenCalendars)
            var matches = devices.events(externalID: invite.uid, calendarIDs: chosen)
            if let original = invite.originalStart, original != invite.start {
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = .gmt
                let originalDay = CalendarDay(original, in: invite.isAllDay ? utc : display)
                matches += devices.events(from: originalDay.start(in: display),
                    to: originalDay.adding(days: 1, in: display).start(in: display), calendarIDs: chosen)
                    .filter { $0.externalID == invite.uid }
            }
            return matches
        }.value
        uidMatches += await google?.events(inviteUID: invite.uid) ?? []
        try Task.checkCancellation()
        guard !connectionsClosed else { throw CalendarInvite.Problem.invalid }
        let entries = candidates + uidMatches.map { CalendarEntry(source: .device($0)) } + outside
        return entries.first { CalendarInvite.uid(of: $0) == invite.uid && invite.matches($0, in: display) }
            ?? entries.first { invite.matches($0, in: display) }
    }

    /// Resolves an event occurrence ID (`own-…` or `device-…`) without moving the displayed day.
    public func entry(withID id: String, on date: Date? = nil) -> CalendarEntry? {
        if id.hasPrefix("device-google-") {
            let accounts = googleAccounts.filter { account in
                !googleNeedsAllowing.contains(account.address) && googleProblems[account.address]?.isPassing != false
            }
            return GoogleCalendars.event(withID: String(id.dropFirst("device-".count)), in: accounts, editable: googleEditable)
                .map { CalendarEntry(source: .device($0)) }
        }
        guard id.hasPrefix("device-") else { return entryForAsk(id) }
        guard devices.access() == .allowed else { return nil }
        let timestamp = id.firstMatch(of: /-(-?[0-9]+(?:\.[0-9]+)?)$/).flatMap { Double($0.1) }
        let dateFromID = timestamp.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
        guard let occurrence = dateFromID ?? date else { return entryForAsk(id) }
        let day = CalendarDay(occurrence, in: display)
        let events = devices.events(
            from: day.start(in: display), to: day.adding(days: 1, in: display).start(in: display),
            calendarIDs: Set(devices.calendars().map(\.id))
        )
        return events.first { "device-\($0.id)" == id }.map { CalendarEntry(source: .device($0)) }
    }

    /// Resolves the selected event locally without moving the calendar or loading another range.
    public func entryForAsk(_ id: String) -> CalendarEntry? {
        if id.hasPrefix("device-") {
            let identifier = id.dropFirst("device-".count)
            return (deviceEvents + googleEvents).first { $0.id == identifier }.map { CalendarEntry(source: .device($0)) }
        }
        return ownConnection(id).entry
    }

    /// In Month, the first tap picks a day and the second opens it.
    public func choose(_ day: CalendarDay) {
        if day == selectedDay {
            mode = .day
        } else {
            select(day)
        }
    }

    /// One swipe or arrow: forward with 1, back with -1.
    public func move(by steps: Int) {
        switch mode {
        case .month: show(monthsFromNow: steps)
        case .day: select(selectedDay.adding(days: steps, in: display))
        case .week: select(selectedDay.adding(days: steps * weekSpan, in: display))
        case .schedule: break
        }
    }

    /// The selected day means nothing in Schedule, which starts from now.
    public func newDraft() -> EventDraft {
        let day = mode == .schedule ? today : selectedDay
        if day == today {
            let base = display.nextDate(after: now(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? now()
            return withDefaultAlerts(EventDraft(start: base, end: base.addingTimeInterval(3_600)))
        }
        return newDraft(on: day, hour: 9)
    }

    /// For an hour tapped on the timeline.
    public func newDraft(on day: CalendarDay, hour: Int) -> EventDraft {
        let base = display.date(bySettingHour: hour, minute: 0, second: 0, of: day.start(in: display)) ?? now()
        return withDefaultAlerts(EventDraft(start: base, end: base.addingTimeInterval(3_600)))
    }

    /// New events start with the alerts chosen on the Notifications page. Events that already exist keep
    /// their own.
    private func withDefaultAlerts(_ draft: EventDraft) -> EventDraft {
        var draft = draft
        draft.alerts = alertDefaults().defaults(allDay: draft.isAllDay)
        return draft
    }

    /// What a new event starts with when it's switched between timed and all-day, if the alerts are still the
    /// ones the old kind started with.
    public func alertsAfterSwitching(_ alerts: [Int], toAllDay: Bool) -> [Int] {
        let settings = alertDefaults()
        return alerts == settings.defaults(allDay: !toAllDay) ? settings.defaults(allDay: toAllDay) : alerts
    }

    // MARK: Alerts on Google events

    /// Google's events can't hold Totality's alerts and Totality never writes them back, so they're stored
    /// sealed and synced across the person's Totality devices (CAL-15). Only offsets are stored, never words.
    private var deviceAlerts: [String: [Int]] {
        syncedDeviceAlerts ?? ((defaults.dictionary(forKey: Self.deviceAlertsKey) as? [String: [Int]]) ?? [:])
    }

    private func loadDeviceAlerts() async {
        guard let alertsBook else { return }
        if let stored = try? await alertsBook.load() {
            syncedDeviceAlerts = stored.asDictionary
            silencedGoogle = Set(stored.entries.filter { $0.value.minutes.isEmpty }.keys)
            return
        }
        let legacy = (defaults.dictionary(forKey: Self.deviceAlertsKey) as? [String: [Int]]) ?? [:]
        if !legacy.isEmpty {
            let stamp = now()
            let entries = legacy.mapValues { GoogleEventAlerts.Entry(minutes: $0, updatedAt: stamp) }
            _ = try? await alertsBook.save(GoogleEventAlerts(entries: entries))
        }
        syncedDeviceAlerts = legacy
    }

    /// The alerts that will ring: the event's own, or the defaults when Google events have them too.
    public func deviceAlerts(for key: GoogleEventKey) -> [Int] {
        let id = GoogleCalendars.deviceID(account: key.account, calendar: key.calendar, event: key.event.id)
        if let chosen = deviceAlerts[id] { return chosen }
        let settings = alertDefaults()
        guard settings.google, !silencedGoogle.contains(id) else { return [] }
        return settings.defaults(allDay: key.event.isAllDay)
    }

    public func setGoogleDefaultAlerts(_ on: Bool) async {
        var chosen = alertDefaults()
        chosen.google = on
        saveAlertDefaults(chosen)
        if on, await !reminders.requestPermission() {
            notice = "Notifications are off for Totality, so these alerts won't show."
        }
        await syncReminders()
    }

    public func setDeviceAlerts(_ alerts: [Int], for key: GoogleEventKey) async {
        var all = deviceAlerts
        let id = GoogleCalendars.deviceID(account: key.account, calendar: key.calendar, event: key.event.id)
        let list = Array(AlertOffset.sorted(alerts).prefix(AlertOffset.maxPerEvent))
        // Saving an event that never had alerts isn't the same as removing them.
        if list.isEmpty, all[id] == nil, !alertDefaults().google { return }
        all[id] = list.isEmpty ? nil : list
        if list.isEmpty { silencedGoogle.insert(id) } else { silencedGoogle.remove(id) }
        syncedDeviceAlerts = all
        defaults.set(all, forKey: Self.deviceAlertsKey)
        if let alertsBook {
            let stamp = now()
            var record = (try? await alertsBook.load()) ?? GoogleEventAlerts()
            record.entries[id] = GoogleEventAlerts.Entry(minutes: list, updatedAt: stamp)
            _ = try? await alertsBook.save(record)
        }
        if !list.isEmpty, await !reminders.requestPermission() {
            notice = "Notifications are off for Totality, so this event's alerts won't show."
        }
        await syncReminders()
    }

    /// A tap on an alert: opens the exact event it was for, normalizing legacy bare `UUID-timestamp` IDs
    /// to canonical `own-UUID-timestamp` IDs and matching `device-` Google IDs (alerts-check.md cause 5).
    public func requestAlertTarget(_ item: String) {
        guard let cut = item.lastIndex(of: "-"), let seconds = Double(item[item.index(after: cut)...]) else { return }
        let base = String(item[..<cut])
        let normalized: String
        if item.hasPrefix("own-") {
            normalized = item
        } else if item.hasPrefix("device-") {
            normalized = base
        } else if item.hasPrefix("google:") {
            normalized = "device-" + base
        } else if item.hasPrefix("group:") {
            normalized = item
        } else if UUID(uuidString: base) != nil {
            normalized = "own-" + item
        } else {
            normalized = "device-" + base
        }
        requestedHit = SearchHit(module: .calendar, itemID: normalized, title: "", date: Date(timeIntervalSince1970: seconds))
    }

    /// Recover a line-only Home copy from local events before connected calendars refresh.
    public func restoreHomeEvents() async {
        guard !connectionsClosed, phase == .loading, let listing = try? await vault.list(),
              !Task.isCancelled, !connectionsClosed, phase == .loading else { return }
        unreadable = listing.unreadable
        deletedEventIDs.formUnion(listing.deleted)
        deletedEventIDs.subtract(listing.present)
        applySavedEvents(listing.events)
    }

    /// Populates the live Calendar screen from its encrypted saved copy so real, tappable events
    /// show immediately while the vault refresh runs.
    public func applySavedEvents(_ saved: [CalendarEvent]) {
        guard !connectionsClosed, phase == .loading, events.isEmpty else { return }
        events = saved
        refreshFailed = false
        phase = .ready
        rebuild()
    }

    /// Marks refresh failed while keeping saved events interactive.
    public func markRefreshFailed() {
        guard !connectionsClosed else { return }
        if phase == .ready { refreshFailed = true } else { phase = .failed }
    }

    /// Seeds an empty ready Calendar screen for isolated state checks.
    public func applyEmptyReadyState() {
        guard !connectionsClosed else { return }
        events = []
        refreshFailed = false
        phase = .ready
        rebuild()
    }

    /// Marks an event UUID as confirmed deleted (e.g. from sync tombstone) for `AlertOpening`.
    public func markEventDeleted(_ id: UUID) {
        deletedEventIDs.insert(id)
    }

    public func draft(for occurrence: EventOccurrence) -> EventDraft {
        EventDraft(occurrence, display: display)
    }

    // MARK: Saving

    /// Returns false when nothing was saved, so the editor stays open with what was typed.
    public func create(_ draft: EventDraft) async -> Bool {
        if !showsOwnEvents { setShowsOwnEvents(true) }
        guard let times = times(from: draft, keeping: nil) else { return false }
        var event = CalendarEvent(
            title: Self.cleaned(draft.title), location: Self.cleaned(draft.location), notes: draft.notes,
            start: times.start, end: times.end, isAllDay: draft.isAllDay, timeZoneID: times.zone,
            repeatRule: rule(from: draft), alertMinutes: draft.alerts, attachments: draft.attachments,
            createdAt: now(), updatedAt: now()
        )
        event.inviteUID = draft.inviteUID
        event.inviteRecurrenceID = draft.inviteRecurrenceID
        event.appointmentSource = draft.appointmentSource
        event.cameFrom = draft.cameFrom
        event.callRoomID = draft.callRoomID
        event.organizer = draft.organizer
        event.inviteSequence = draft.inviteSequence
        event.skipped = draft.skipped
        event.guests = draft.guests.isEmpty ? nil : Array(draft.guests.prefix(EventGuest.maxPerEvent))
        return await commit(saving: [event], needsReminders: !draft.alerts.isEmpty)
    }

    /// What's on screen was older than what a sync brought in, so the latest shows first.
    private func showLatest() async {
        await load()
        notice = "This event changed on another device. Open it again to see the latest."
    }

    public func update(_ occurrence: EventOccurrence, with draft: EventDraft, scope: EditScope) async -> Bool {
        let detaching = scope == .thisOccurrence && occurrence.event.repeatRule != nil
        var draft = draft
        if detaching { draft.frequency = nil }
        guard let times = times(from: draft, keeping: occurrence.event) else { return false }
        var series = occurrence.event
        if detaching {
            // One occurrence leaves the series and becomes its own event. The copy is written first,
            // so a failure can leave a duplicate but can't lose the event.
            var single = CalendarEvent(
                title: Self.cleaned(draft.title), location: Self.cleaned(draft.location), notes: draft.notes,
                start: times.start, end: times.end, isAllDay: draft.isAllDay, timeZoneID: times.zone,
                alertMinutes: draft.alerts, attachments: draft.attachments,
                createdAt: now(), updatedAt: now()
            )
            single.inviteUID = draft.inviteUID
            single.inviteRecurrenceID = draft.inviteRecurrenceID
            single.occurrenceOrigin = occurrence.origin
            single.appointmentSource = draft.appointmentSource
            single.cameFrom = draft.cameFrom
            single.callRoomID = draft.callRoomID
            single.organizer = draft.organizer
            single.inviteSequence = draft.inviteSequence
            if series.detachedOccurrences == nil { series.detachedOccurrences = [:] }
            series.detachedOccurrences?[occurrence.start] = single.id
            series.skipped.insert(occurrence.start)
            series.updatedAt = now()
            return await commit(saving: [single, series], basedOn: occurrence.event, needsReminders: !draft.alerts.isEmpty)
        }

        // "This and later" from the first one is all of them.
        let splitting = scope == .thisAndLater && series.repeatRule != nil && occurrence.start > series.start
        let original = occurrence.event
        let shift = SeriesShift(
            from: occurrence.start, in: original.ownCalendar.timeZone,
            to: times.start, in: TimeZone(identifier: times.zone) ?? .gmt
        )
        var head: CalendarEvent?
        if splitting {
            // The series is ended before this one, and a new one carries on from here. Its ID comes from
            // what was split, so trying again after a failure writes over the first try.
            head = Self.ended(original, before: occurrence.start, at: now())
            var tail = CalendarEvent(
                id: UUID(derivedFrom: "\(original.id.uuidString)/later/\(occurrence.start.timeIntervalSince1970)"),
                title: "", start: times.start, end: times.end, timeZoneID: times.zone,
                createdAt: now(), updatedAt: now()
            )
            if original.isAllDay == draft.isAllDay {
                tail.skipped = Set(original.skipped.filter { $0 >= occurrence.start }.map { shift($0) })
                tail.deletedOccurrences = original.deletedOccurrences.map { Set($0.filter { $0 >= occurrence.start }.map { shift($0) }) }
                tail.detachedOccurrences = original.detachedOccurrences.map { detached in
                    Dictionary(detached.filter { $0.key >= occurrence.start }.map { (shift($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
                }
            }
            tail.inviteUID = original.inviteUID
            series = tail
        } else if series.repeatRule != nil, series.isAllDay == draft.isAllDay {
            // Moving one occurrence moves the whole series the same way.
            series.start = shift(series.start)
            series.end = series.start.addingTimeInterval(times.end.timeIntervalSince(times.start))
            series.skipped = Set(series.skipped.map { shift($0) })
            series.deletedOccurrences = series.deletedOccurrences.map { Set($0.map { shift($0) }) }
        } else {
            // Switching a series between timed and all-day starts it again from here.
            series.start = times.start
            series.end = times.end
            series.skipped = []
            series.deletedOccurrences = nil
        }
        series.title = Self.cleaned(draft.title)
        series.location = Self.cleaned(draft.location)
        series.notes = draft.notes
        series.isAllDay = draft.isAllDay
        series.timeZoneID = times.zone
        series.repeatRule = rule(from: draft)
        // Weekdays that were left alone move with the date.
        if let spacing = series.repeatRule?.spacing, spacing == original.repeatRule?.spacing {
            series.repeatRule?.spacing = spacing.rotated(by: shift.days)
        }
        // An end that was left alone moves with a new part, so moving a date past it can't lose the event.
        if splitting, shift.days > 0, let until = series.repeatRule?.until, until == original.repeatRule?.until {
            let own = series.ownCalendar
            series.repeatRule?.until = until.adding(days: shift.days, in: own)
        }
        series.alerts = draft.alerts
        series.attachments = draft.attachments
        series.appointmentSource = draft.appointmentSource
        series.cameFrom = draft.cameFrom
        series.callRoomID = draft.callRoomID
        series.organizer = draft.organizer
        series.inviteSequence = draft.inviteSequence
        series.skipped.formUnion(draft.skipped)
        series.updatedAt = now()
        // The new part is written first, so a failure can show a date twice but can't lose it.
        return await commit(saving: [series] + (head.map { [$0] } ?? []), basedOn: occurrence.event, needsReminders: !draft.alerts.isEmpty)
    }

    public func delete(_ occurrence: EventOccurrence, scope: EditScope) async {
        var event = occurrence.event
        do {
            if scope == .thisOccurrence, event.repeatRule != nil {
                event.skipped.insert(occurrence.start)
                event.deletedOccurrences = (event.deletedOccurrences ?? []).union([occurrence.start])
                event.updatedAt = now()
                try await vault.save([event], ifStillAt: occurrence.event)
            } else {
                let splitting = scope == .thisAndLater && event.repeatRule != nil && occurrence.start > event.start
                // Stops here if the series changed elsewhere.
                try await vault.save([], ifStillAt: occurrence.event)
                // Ones that were changed on their own go too, when they're among those chosen.
                if event.repeatRule != nil {
                    let from = splitting ? occurrence.start : .distantPast
                    let moved = Set((event.detachedOccurrences ?? [:]).filter { $0.key >= from }.values)
                    let own = events.filter {
                        $0.id != event.id && (moved.contains($0.id)
                            || ($0.occurrenceOrigin.map { $0.eventID == event.id && $0.start >= from } ?? false))
                    }
                    for single in own {
                        try await vault.delete(single.id)
                        deletedEventIDs.insert(single.id)
                    }
                }
                if splitting {
                    try await vault.save([Self.ended(event, before: occurrence.start, at: now())], ifStillAt: occurrence.event)
                } else {
                    try await vault.delete(event.id, ifStillAt: occurrence.event)
                    deletedEventIDs.insert(event.id)
                }
            }
        } catch CalendarError.changed, CalendarError.notFound {
            await showLatest()
            return
        } catch {
            notice = "\(event.displayTitle) couldn't be deleted."
        }
        await load()
    }

    /// The series as it was, stopping the day before `date`. Everything earlier stays as it is.
    private static func ended(_ event: CalendarEvent, before date: Date, at now: Date) -> CalendarEvent {
        var event = event
        let own = event.ownCalendar
        event.repeatRule?.until = CalendarDay(date, in: own).adding(days: -1, in: own)
        event.skipped = event.skipped.filter { $0 < date }
        event.deletedOccurrences = event.deletedOccurrences?.filter { $0 < date }
        event.detachedOccurrences = event.detachedOccurrences?.filter { $0.key < date }
        event.updatedAt = now
        return event
    }

    func commit(saving changed: [CalendarEvent], basedOn original: CalendarEvent? = nil, needsReminders: Bool) async -> Bool {
        do {
            if let original {
                try await vault.save(changed, ifStillAt: original)
            } else {
                for event in changed { try await vault.save(event) }
            }
        } catch CalendarError.changed, CalendarError.notFound {
            await showLatest()
            return false
        } catch {
            notice = "That event wasn't saved. Try again."
            return false
        }
        if needsReminders, await !reminders.requestPermission() {
            notice = "The event is saved, but notifications are off for Totality, so its alerts won't show."
        }
        await load()
        return true
    }

    private func times(from draft: EventDraft, keeping original: CalendarEvent?) -> (start: Date, end: Date, zone: String)? {
        let first = CalendarDay(draft.start, in: display)
        let zone = original.flatMap { $0.isAllDay ? nil : $0.timeZoneID } ?? draft.importedTimeZoneID ?? display.timeZone.identifier
        var eventCalendar = Calendar(identifier: .gregorian)
        eventCalendar.timeZone = TimeZone(identifier: zone) ?? display.timeZone
        // The date picker supplies a wall day. Timed repeats start on their own calendar's day.
        let repeatStart = draft.isAllDay ? first : CalendarDay(draft.start, in: eventCalendar)
        if let until = draft.until, draft.frequency != nil, CalendarDay(until, in: display) < repeatStart {
            notice = "A repeat can't end before the event starts."
            return nil
        }
        if draft.isAllDay {
            let last = CalendarDay(draft.end, in: display)
            guard last >= first else {
                notice = "An event can't end before it starts."
                return nil
            }
            var gmt = Calendar(identifier: .gregorian)
            gmt.timeZone = .gmt
            return (first.start(in: gmt), last.start(in: gmt), CalendarEvent.allDayZone)
        }
        guard draft.end >= draft.start else {
            notice = "An event can't end before it starts."
            return nil
        }
        return (draft.start, draft.end, zone)
    }

    private func rule(from draft: EventDraft) -> RepeatRule? {
        draft.frequency.map { RepeatRule(frequency: $0, until: draft.until.map { CalendarDay($0, in: display) }, spacing: draft.spacing) }
    }

    private static func cleaned(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Device calendars

    public func allowDeviceCalendars() async {
        if await devices.requestAccess() {
            refreshDevice()
            await deviceRead?.value
            rebuild()
        } else {
            deviceAccess = devices.access()
            notice = "Totality can't see your calendars. You can allow it in Settings."
        }
    }

    public func setVisible(_ visible: Bool, calendar: DeviceCalendar) {
        if visible {
            hiddenCalendars.remove(calendar.id)
        } else {
            hiddenCalendars.insert(calendar.id)
        }
        defaults.set(hiddenCalendars.sorted(), forKey: Self.hiddenKey)
        refreshDevice()
        rebuild()
    }

    /// The read of this device's calendars that's under way, for whoever has to have its answer.
    @ObservationIgnored private(set) var deviceRead: Task<Void, Never>?

    /// Reads this device's calendars off the main thread, where a busy one can take long enough to stutter,
    /// and fills the days in when it's done. What was read before stays up until then.
    private func refreshDevice() {
        refreshGoogleEvents()
        deviceRead?.cancel()
        deviceRead = nil
        deviceAccess = devices.access()
        guard deviceAccess == .allowed else {
            deviceCalendars = []
            deviceEvents = []
            return
        }
        let read = deviceReading()
        deviceRead = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { read() }.value
            // A newer read, another range or a closed Calendar has taken this one's place.
            guard let self, !Task.isCancelled, !connectionsClosed else { return }
            show(found)
        }
    }

    /// The same read, waited for here: opening one event has to find it now.
    private func finishDeviceRead() {
        guard let deviceRead else { return }
        deviceRead.cancel()
        show(deviceReading()())
    }

    private typealias DeviceListing = (calendars: [DeviceCalendar], events: [DeviceEvent])

    private func deviceReading() -> @Sendable () -> DeviceListing {
        let window = visibleWindow
        let from = window.first.start(in: display), to = window.last.adding(days: 1, in: display).start(in: display)
        return { [devices, hiddenCalendars] in
            let calendars = devices.calendars()
            let chosen = Set(calendars.map(\.id)).subtracting(hiddenCalendars)
            return (calendars, devices.events(from: from, to: to, calendarIDs: chosen))
        }
    }

    private func show(_ found: DeviceListing) {
        deviceRead = nil
        // Permission can go while the read runs.
        deviceAccess = devices.access()
        let allowed = deviceAccess == .allowed
        deviceCalendars = allowed ? found.calendars : []
        deviceEvents = allowed ? found.events : []
        rebuild()
    }

    private func refreshGoogleEvents() {
        let window = visibleWindow
        googleEvents = GoogleCalendars.events(
            in: googleAccounts, from: window.first.start(in: display), to: window.last.adding(days: 1, in: display).start(in: display),
            editable: googleEditable, display: display
        )
    }

    // MARK: Google Calendar

    /// Whether this build can connect Google Calendar.
    public var canUseGoogle: Bool {
        #if DEBUG
        if debugShowsGoogle { return true }
        #endif
        return google?.isAvailable == true
    }

    /// Reads Google Calendar again. Only changes come back after the first time. Runs when the Calendar
    /// opens, when it's pulled down, and every few minutes while it's open.
    public func refreshGoogle() async {
        guard let google, google.isAvailable, !isSyncingGoogle else { return }
        isSyncingGoogle = true
        defer { isSyncingGoogle = false }
        queuedGoogle = await google.queued()
        await google.sendQueued()
        let result = await google.sync()
        googleAccounts = result.accounts
        googleNeedsAllowing = result.needsAllowing
        googleProblems = result.problems
        queuedGoogle = await google.queued()
        await keepGoogleEditing(google)
        refreshGoogleEvents()
        rebuild()
    }

    private func keepGoogleEditing(_ google: GoogleCalendars) async {
        googleEditable = await google.editableAccounts()
        googleTargets = await google.targets()
    }

    /// One line for the Calendar to show about Google, or nil when there's nothing to say. Passing
    /// problems, like being offline, are left to the refresh line, which waits to see whether they last.
    public var googleStatus: String? {
        googleProblems.values.first { !$0.isPassing }?.message
    }

    /// Connects a Google account for Calendar, or, with an account already connected for Mail or
    /// Photos, allows Calendar on it with one tap.
    public func connectGoogle(_ account: String? = nil, signingIn web: GoogleWebSignIn) async {
        guard let google, let authorization = await google.authorization(for: account), !isConnectingGoogle else { return }
        isConnectingGoogle = true
        defer { isConnectingGoogle = false }
        do {
            let callback = try await web(authorization.url, authorization.callbackScheme)
            _ = try await google.finish(authorization, callback: callback)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch is CancellationError {
            return
        } catch let problem as GoogleCalendarProblem {
            notice = problem == .notAllowed
                ? "Google Calendar wasn't allowed on Google's page, so nothing was added. Try again and leave Calendar ticked."
                : problem.message
            return
        } catch {
            notice = GoogleCalendarProblem.from(error).message
            return
        }
        await refreshGoogle()
    }

    public func setVisible(_ visible: Bool, googleCalendar: GoogleCalendarState, account: String) async {
        guard let google else { return }
        do {
            try await google.setOn(visible, calendar: googleCalendar.id, account: account)
        } catch {
            notice = "That calendar couldn't be changed. Close the Calendar and try again."
            return
        }
        if visible {
            await refreshGoogle()
        } else {
            googleAccounts = await google.kept()
            refreshGoogleEvents()
            rebuild()
        }
    }

    /// What else disconnecting this account ends, for the screen to say first.
    public func googleAlsoEnds(_ account: String) async -> Set<GoogleUse> {
        await google?.alsoEnds(account) ?? []
    }

    public func disconnectGoogle(_ account: String) async {
        guard let google else { return }
        await google.disconnect(account)
        queuedGoogle = await google.queued()
        googleAccounts.removeAll { $0.address == account }
        googleNeedsAllowing.removeAll { $0 == account }
        googleProblems[account] = nil
        refreshDevice()
        rebuild()
    }

    // MARK: Changing Google events (issue 88)

    /// A draft for editing a Google event. How it repeats stays Google Calendar's.
    public func draft(for key: GoogleEventKey) -> EventDraft {
        let event = key.event
        var gmt = Calendar(identifier: .gregorian)
        gmt.timeZone = .gmt
        var draft = event.isAllDay
            ? EventDraft(start: CalendarDay(event.start, in: gmt).start(in: display), end: CalendarDay(event.end, in: gmt).start(in: display))
            : EventDraft(start: event.start, end: event.end)
        draft.title = event.title
        draft.location = event.location
        draft.notes = event.notes
        draft.isAllDay = event.isAllDay
        draft.alerts = deviceAlerts(for: key)
        return draft
    }

    /// The newest kept version of a Google event, with Google's newest ETag.
    public func latest(_ key: GoogleEventKey) -> GoogleEventKey {
        googleEvents.lazy.compactMap(\.google).first {
            $0.account == key.account && $0.calendar == key.calendar && $0.event.id == key.event.id
        } ?? key
    }

    /// What a press on Save to Google would send, for the confirm sheet to show. Nothing goes to Google
    /// here: only `send` does, and only from that press (issue 88, decision 2). Nil when the draft
    /// can't be saved, with the reason in `notice`.
    public func googleChange(_ draft: EventDraft, to target: GoogleTarget) -> GoogleChange? {
        guard let body = googleBody(from: draft, repeating: true) else { return nil }
        return GoogleChange(action: .create(target), body: body, account: target.account, calendarTitle: target.title, hasGuests: false)
    }

    public func googleChange(_ draft: EventDraft, editing key: GoogleEventKey, scope: EditScope) -> GoogleChange? {
        guard key.canEdit, let body = googleBody(from: draft, repeating: false) else { return nil }
        return GoogleChange(action: .update(key, scope), body: body, account: key.account, calendarTitle: key.calendarTitle, hasGuests: key.event.hasGuests)
    }

    private func googleBody(from draft: EventDraft, repeating: Bool) -> GoogleEventBody? {
        var draft = draft
        if !repeating { draft.frequency = nil }
        // Google gets plain words, never Totality's mention links, however they got into the notes.
        draft.notes = MentionText.unlinked(draft.notes)
        guard let times = times(from: draft, keeping: nil) else { return nil }
        return GoogleEventBody(
            title: Self.cleaned(draft.title), location: Self.cleaned(draft.location), notes: draft.notes,
            start: times.start, end: times.end, isAllDay: draft.isAllDay,
            repeatRule: repeating ? rule(from: draft) : nil, timeZone: display.timeZone
        )
    }

    /// The person pressed Save to Google. Returns nil once Google has it, or what went wrong, with the
    /// draft left as it was so nothing typed is lost.
    public func send(_ change: GoogleChange) async -> GoogleCalendarProblem? {
        guard let google, !isSendingToGoogle else { return .unexpected }
        isSendingToGoogle = true
        defer { isSendingToGoogle = false }
        do {
            switch change.action {
            case .create(let target): try await google.create(change.body, in: target, id: change.id)
            case .update(let key, let scope):
                try await google.update(key, with: change.body, scope: scope, reverting: change.reverting)
            }
        } catch {
            let problem = GoogleCalendarProblem.from(error)
            let waiting = switch change.action {
            case .create(let target):
                QueuedGoogleChange(id: change.id, kind: .create, account: target.account, calendar: target.calendar,
                                   calendarTitle: target.title, event: nil, body: change.body, scope: .thisOccurrence)
            case .update(let key, let scope):
                QueuedGoogleChange(kind: .update, account: key.account, calendar: key.calendar,
                                   calendarTitle: key.calendarTitle, event: key.event, body: change.body, scope: scope,
                                   reverting: change.reverting)
            }
            if await queue(waiting, after: problem, in: google) { return nil }
            // Show the newer version, so the person can check it before saving again.
            if problem == .changedOnGoogle { await refreshGoogle() }
            return problem
        }
        await afterGoogleChange(google)
        return nil
    }

    /// Later occurrences "This and later" would set back. Zero when Google can't be asked: sending then
    /// stops and says so before anything changes.
    public func changedLater(_ key: GoogleEventKey) async -> Int {
        (try? await google?.changedLater(key)) ?? 0
    }

    /// The person pressed Delete in the question that names the event. Returns what went wrong, or nil.
    public func deleteGoogle(_ key: GoogleEventKey, scope: EditScope) async -> GoogleCalendarProblem? {
        guard let google, key.canEdit, !isSendingToGoogle else { return .unexpected }
        isSendingToGoogle = true
        defer { isSendingToGoogle = false }
        do {
            try await google.delete(key, scope: scope)
        } catch {
            let problem = GoogleCalendarProblem.from(error)
            let waiting = QueuedGoogleChange(kind: .delete, account: key.account, calendar: key.calendar,
                                             calendarTitle: key.calendarTitle, event: key.event, body: nil, scope: scope)
            if await queue(waiting, after: problem, in: google) { return nil }
            if problem == .changedOnGoogle { await refreshGoogle() }
            return problem
        }
        await afterGoogleChange(google)
        return nil
    }

    /// Keeps a confirmed change to send later, when Google couldn't be reached.
    private func queue(_ change: QueuedGoogleChange, after problem: GoogleCalendarProblem, in google: GoogleCalendars) async -> Bool {
        guard problem == .offline || problem == .unreachable else { return false }
        do {
            try await google.enqueue(change)
        } catch {
            return false
        }
        queuedGoogle = await google.queued()
        notice = "Not sent yet. It goes to Google Calendar when it can be reached."
        return true
    }

    public func cancelQueuedGoogle(_ id: UUID) async {
        await google?.discard(id)
        queuedGoogle = await google?.queued() ?? []
    }

    public func retryQueuedGoogle(_ id: UUID) async {
        guard let google else { return }
        await google.sendQueued(retrying: id)
        queuedGoogle = await google.queued()
        await afterGoogleChange(google)
    }

    private func afterGoogleChange(_ google: GoogleCalendars) async {
        googleAccounts = await google.kept()
        await keepGoogleEditing(google)
        refreshGoogleEvents()
        rebuild()
    }

    /// One consent tap on Google's page, on the account already connected, to allow editing.
    public func allowGoogleEditing(_ account: String, signingIn web: GoogleWebSignIn) async {
        guard let google, let authorization = await google.editingAuthorization(for: account), !isConnectingGoogle else { return }
        isConnectingGoogle = true
        defer { isConnectingGoogle = false }
        do {
            let callback = try await web(authorization.url, authorization.callbackScheme)
            try await google.finishEditing(authorization, callback: callback)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch is CancellationError {
            return
        } catch let problem as GoogleCalendarProblem {
            notice = problem == .notAllowed
                ? "Editing wasn't allowed on Google's page, so Google events stay read-only. Try again and leave editing ticked."
                : problem.message
            return
        } catch {
            notice = GoogleCalendarProblem.from(error).message
            return
        }
        await afterGoogleChange(google)
    }

    // MARK: Attachments

    public func attachableContent() async -> [ContentRef] {
        var refs: [ContentRef] = []
        var seen = Set<UUID>()
        for provider in registry?.providers(for: .calendar) ?? [] {
            guard !Task.isCancelled else { return [] }
            let offered = (try? await provider.attachable()) ?? []
            refs += offered.filter {
                $0.module == provider.module && provider.kinds.contains($0.kind)
                    && $0.keyRef == .crk(objectID: $0.id) && seen.insert($0.id).inserted
            }
        }
        return Task.isCancelled ? [] : refs
    }

    public enum AttachmentState: Equatable {
        case available(ContentRef), missing, unavailable, unsupported
    }

    public func attachmentState(_ ref: ContentRef) async -> AttachmentState {
        #if DEBUG
        if ref.id == sampleFile { return .available(ref) }
        #endif
        guard ref.module != .calendar, let provider = registry?.handler(for: ref) as? any ContentProvider,
              ref.keyRef == .crk(objectID: ref.id) else { return .unsupported }
        do {
            let found = try await provider.current(ref)
            guard !Task.isCancelled else { return .unavailable }
            guard let current = found else { return .missing }
            guard current.module == ref.module, current.kind == ref.kind, current.id == ref.id,
                  current.keyRef == ref.keyRef else { return .unsupported }
            return .available(current)
        } catch {
            return .unavailable
        }
    }

    public func current(_ ref: ContentRef) async -> ContentRef? {
        if case .available(let current) = await attachmentState(ref) { return current }
        return nil
    }

    // MARK: Building the days

    /// Wide enough for the month, the schedule, any week around the selected day, and the home tile,
    /// which shows this month and this week wherever the Calendar was left.
    /// What has to be in hand for the page showing and the ones a swipe either side of it. A month's
    /// neighbours are whole months; a day's or three days' are the week around them.
    private var neededWindow: (first: CalendarDay, last: CalendarDay) {
        let monthly = mode == .month
        let before = monthly ? month.adding(months: -1, in: display) : month
        let after = month.adding(months: monthly ? 2 : 1, in: display).adding(days: -1, in: display)
        return (min(before, selectedDay.adding(days: -7, in: display)), max(after, selectedDay.adding(days: 7, in: display)))
    }

    /// What's read. The month reads wider than it needs, so swiping on doesn't wait for the next read.
    private var visibleWindow: (first: CalendarDay, last: CalendarDay) {
        let start = today
        var (first, last) = neededWindow
        if mode == .month {
            first = first.adding(months: -2, in: display)
            last = last.adding(months: 2, in: display)
        }
        return (
            min(start.adding(days: -6, in: display), start.firstOfMonth, first),
            max(start.adding(days: Self.scheduleDays, in: display), last)
        )
    }

    private func fillIn() {
        let needed = neededWindow
        if let built, built.first <= needed.first, built.last >= needed.last { return }
        refreshDevice()
        rebuild()
    }

    func rebuild() {
        let window = visibleWindow
        built = window
        var own: [CalendarEntry] = []
        // A split writes the exception first. Prefer it if the series update hasn't arrived yet.
        let replacements = Dictionary(events.compactMap { event -> (OccurrenceOrigin, CalendarEvent)? in
            guard let origin = event.occurrenceOrigin, !event.skipped.contains(event.start) else { return nil }
            return (origin, event)
        }, uniquingKeysWith: { first, second in
            (first.updatedAt, first.id.uuidString) > (second.updatedAt, second.id.uuidString) ? first : second
        })
        for event in events where showsOwnEvents {
            own += event.occurrences(from: window.first, through: window.last, in: display)
                .filter { replacements[$0.origin].map { $0.id == event.id } ?? true }
                .map { CalendarEntry(source: .own($0)) }
        }
        var days: [CalendarDay: [CalendarEntry]] = [:]
        for entry in own + (deviceEvents + googleEvents).map({ CalendarEntry(source: .device($0)) }) {
            for day in entry.days(in: display) { days[day, default: []].append(entry) }
        }
        entriesByDay = days.mapValues { entries in
            entries.sorted(by: Self.entryOrder)
        }
    }

    /// The Notifications page changed: alerts already planned follow the new switch and quiet hours.
    public func alertSwitchesChanged() async {
        guard phase == .ready else { return }
        await syncReminders()
    }

    private func syncReminders() async {
        let from = now()
        // Google's events for the same stretch, read from what's kept on this device.
        let google = GoogleCalendars.events(
            in: googleAccounts, from: from, to: from.addingTimeInterval(Double(ReminderPlanner.horizonDays + 1) * 86_400),
            editable: googleEditable
        )
        let plan = ReminderPlanner.planning(
            for: events, now: from, display: display, allDayMinute: alertDefaults().allDayMinute,
            device: google, deviceAlerts: deviceAlerts,
            googleDefaults: alertDefaults().google ? alertDefaults() : nil, silenced: silencedGoogle
        )
        skippedAlerts = plan.skipped
        await reminders.replace(with: plan.planned)
    }
}

// MARK: - Other modules' items on the timeline (issue 123, step 4)

extension CalendarModel {
    /// The day's events, then other modules' timed items, for the Day and Week timelines. The home tile,
    /// the schedule and search keep to events.
    public func timeline(on day: CalendarDay) -> [CalendarEntry] {
        entries(on: day) + (linkedByDay[day] ?? [])
    }

    /// A day as the month and the list show it: events, tasks and birthdays, all day first, then by time.
    public func listing(on day: CalendarDay) -> [CalendarEntry] {
        timeline(on: day).sorted(by: Self.entryOrder)
    }

    /// The list's days: the schedule, and every day in its reach that has only a task or a birthday.
    public var listDays: [(day: CalendarDay, entries: [CalendarEntry])] {
        var found = Dictionary(uniqueKeysWithValues: schedule.map { ($0.day, $0.entries) })
        let end = today.adding(days: Self.scheduleDays, in: display)
        for (day, linked) in linkedByDay where day >= today && day <= end {
            found[day] = ((found[day] ?? []) + linked).sorted(by: Self.entryOrder)
        }
        return found.keys.sorted().map { ($0, found[$0] ?? []) }
    }

    /// The days the month or the list needs other modules' items for. The day pages ask for their own.
    var linkedDays: [CalendarDay] {
        switch mode {
        case .month: month.monthGrid(in: display).compactMap { $0 }
        case .schedule: (0...Self.scheduleDays).map { today.adding(days: $0, in: display) }
        case .day, .week: []
        }
    }

    /// A task or a birthday opens where it lives. False for an event, which the Calendar shows itself.
    func openLinked(_ entry: CalendarEntry) -> Bool {
        guard case .linked(let item) = entry.source, item.module != nil else { return false }
        onOpenLinked?(item)
        return true
    }

    /// Where an event on today's list stands: "Done", "Now", "in 40 min", or "Next".
    func standing(of entry: CalendarEntry, isNext: Bool) -> String? {
        if case .linked(let item) = entry.source, item.module != nil { return nil }
        guard !entry.isAllDay else { return nil }
        let now = currentDate
        if entry.end <= now { return "Done" }
        if entry.start <= now { return "Now" }
        return EventTiming.countdown(to: entry.start, from: now) ?? (isNext ? "Next" : nil)
    }

    /// Reads other modules' timed items for the days shown, and what the selected day has with no time.
    /// Through the registry only, so the Calendar never reaches into Tasks.
    public func loadLinked(days: [CalendarDay]) async {
        guard let registry, let first = days.min(), let last = days.max() else { return }
        // The pages either side come too, so tasks and birthdays don't pop in after a swipe.
        let start = first.adding(days: -days.count, in: display).start(in: display)
        let end = last.adding(days: days.count + 1, in: display).start(in: display)
        let items = await registry.agenda(from: start, to: end, except: .calendar)
        // A page that has since been left mustn't replace what the one on screen read.
        guard !Task.isCancelled, !connectionsClosed else { return }
        var byDay: [CalendarDay: [CalendarEntry]] = [:]
        // All-day items, like a birthday from Contacts, go in the all-day row; the timeline draws only timed ones.
        for item in items {
            let entry = CalendarEntry(source: .linked(item))
            for day in entry.days(in: display) { byDay[day, default: []].append(entry) }
        }
        linkedByDay = byDay
        var waiting: [AgendaItem] = []
        for planner in registry.planners { waiting += await planner.unplanned(on: selectedDay.start(in: display)) }
        #if DEBUG
        unplanned = debugUnplanned ?? waiting
        #else
        unplanned = waiting
        #endif
    }

    /// A Calendar day is a wall date, so pass its display calendar rather than the phone's time zone.
    /// Reads only what Weather already has; it never fetches.
    public func loadForecasts() async {
        guard let registry, !connectionsClosed else { return }
        var found: [CalendarDay: DayForecast] = [:]
        for offset in 0..<10 {
            let day = today.adding(days: offset, in: display)
            found[day] = await registry.forecast(on: day.start(in: display), in: display)
        }
        if !Task.isCancelled { forecasts = found }
    }

    /// Device and Google events for search: the switched-on device calendars far back, and all kept Google.
    func searchableDeviceEvents() async -> [DeviceEvent] {
        var found: [DeviceEvent] = []
        if devices.access() == .allowed {
            let chosen = Set(devices.calendars().map(\.id)).subtracting(hiddenCalendars)
            found = CalendarSearch.deviceEvents(devices, today: today, display: display, calendarIDs: chosen)
        }
        return found + GoogleCalendars.events(
            in: googleAccounts, from: .distantPast, to: today.adding(days: CalendarSearch.reach, in: display).start(in: display),
            editable: googleEditable, display: display
        )
    }

    public func reloadDayForecast() async {
        guard let registry, !connectionsClosed, !isCheckingPlaceForecast else { return }
        let read = UUID()
        forecastRead = read
        let day = selectedDay
        #if DEBUG
        // The sample has no Weather to read, so its own day signs stand in.
        if debugRoute != nil, let sample = forecasts[day] {
            dayForecast = sample
            return
        }
        #endif
        let locations = forecastLocations
        let date = day.start(in: display)
        if !locations.isEmpty, let provider = registry.placeForecaster {
            dayForecast = nil
            placeForecast = nil
            let result = await provider.cachedPlaceForecast(for: .events(locations), on: date, in: display)
            guard forecastRead == read, selectedDay == day, forecastLocations == locations, !Task.isCancelled else { return }
            placeForecast = result
        } else {
            placeForecast = nil
            let forecast = await registry.forecast(on: date, in: display)
            guard forecastRead == read, selectedDay == day, forecastLocations == locations, !Task.isCancelled else { return }
            dayForecast = forecast
        }
    }

    var hasPlaceForecasts: Bool { registry?.placeForecaster != nil && !connectionsClosed }

    /// The weather where and when an event is, from what Weather already has.
    func hourForecast(place: String, at date: Date) async -> HourForecast? {
        guard !connectionsClosed else { return nil }
        return await registry?.placeForecaster?.cachedHour(for: .events([place]), at: date)
    }

    func checkEventWeather() async {
        let locations = forecastLocations
        guard !locations.isEmpty, let provider = registry?.placeForecaster, !connectionsClosed, !isCheckingPlaceForecast else { return }
        isCheckingPlaceForecast = true
        let day = selectedDay
        let read = UUID()
        forecastRead = read
        let result = await provider.checkPlaceForecast(for: .events(locations), on: day.start(in: display), in: display)
        guard forecastRead == read else { return }
        isCheckingPlaceForecast = false
        guard !Task.isCancelled, selectedDay == day, forecastLocations == locations else {
            await reloadDayForecast()
            return
        }
        placeForecast = result
    }

    /// Gives an untimed item a time on the selected day, dropped at `minute` past midnight. It's blocked
    /// on Totality's calendar only; Google and the device's calendars aren't touched (decision 3).
    public func plan(_ id: String, on day: CalendarDay, atMinute minute: Int, days: [CalendarDay]) async {
        guard let planner = registry?.planners.first(where: { planner in unplanned.contains { $0.id == id && $0.module == planner.module } })
            ?? registry?.planners.first
        else { return }
        let start = day.start(in: display).addingTimeInterval(TimeInterval(Self.snapped(minute) * 60))
        do {
            try await planner.plan(id, at: start, minutes: 30)
            await loadLinked(days: days)
        } catch {
            notice = "That couldn't be given a time. Try again."
        }
    }

    /// Drops land on the quarter hour.
    nonisolated static func snapped(_ minute: Int) -> Int {
        min(max(0, Int((Double(minute) / 15).rounded()) * 15), 24 * 60 - 15)
    }
}
