import Foundation
import Observation
import TotalityCore
#if DEBUG
import TotalityUI
#endif
#if canImport(UIKit)
import UIKit
#endif

/// The Clock's state and actions. Everything runs on the device: the sealed records are read from here,
/// and alarms are set with iOS.
@MainActor
@Observable
public final class ClockModel {
    public enum Phase: Equatable { case loading, ready, failed }
    public enum Tab: String, CaseIterable, Hashable {
        case world, alarms, timers, stopwatch

        public var title: String {
            switch self {
            case .world: "World"
            case .alarms: "Alarms"
            case .timers: "Timers"
            case .stopwatch: "Stopwatch"
            }
        }
    }

    public private(set) var alertRevision = 0
    public internal(set) var phase: Phase = .loading {
        didSet { if (phase == .ready) != (oldValue == .ready) { alertRevision += 1 } }
    }
    public internal(set) var items = ClockItems()
    public internal(set) var device = ClockDevice() {
        didSet { if device.alarms != oldValue.alarms || device.timers != oldValue.timers { alertRevision += 1 } }
    }
    public private(set) var access: AlarmAccess = .notAsked
    /// The Notifications page's switches. Off means nothing is scheduled, so an alarm set while it's off
    /// won't ring; turning it back on schedules everything again (`alertSwitchesChanged`).
    @ObservationIgnored public var alarmsAllowed: @MainActor () -> Bool = { NotificationHub.shared.allows(NotificationHub.clockAlarms) }
    @ObservationIgnored public var timersAllowed: @MainActor () -> Bool = { NotificationHub.shared.allows(NotificationHub.clockTimers) }
    /// Which iPhone this is. Unlike anything saved, a backup doesn't carry it to another one.
    @ObservationIgnored public var hardwareID: @MainActor () -> String? = {
        #if os(iOS)
        UIDevice.current.identifierForVendor?.uuidString
        #else
        nil
        #endif
    }
    /// Alarms iOS wouldn't take. They show a warning and aren't counted as set.
    public private(set) var failed: Set<UUID> = []
    public var notice: String?
    /// A tab another screen asked for, like the Home tile's timers.
    public var requestedTab: Tab?
    /// Checks whether an alarm's originating task or event is still present, and opens it through the app.
    @ObservationIgnored public var sourceAvailability: ((TaskSource) -> TaskSourceAvailability)?
    @ObservationIgnored public var onOpenSource: ((TaskSource) async -> TaskSourceAvailability?)?

    public func availability(of source: TaskSource) -> TaskSourceAvailability {
        sourceAvailability?(source) ?? .unavailable
    }

    @discardableResult
    public func openSource(_ source: TaskSource) async -> TaskSourceAvailability? {
        await onOpenSource?(source)
    }

    struct RowRequest: Equatable {
        let tab: Tab
        let row: UUID
        let revision = UUID()
    }

    /// Non-row destinations requested by an alert (e.g. "bedtime", "focus") (alerts-check.md cause 10).
    public private(set) var requestedSection: String?

    public var hasRequestedRow: Bool { requestedRow != nil }
    private(set) var requestedRow: RowRequest?

    public func requestRow(_ item: String) {
        requestedRow = nil
        requestedSection = nil
        let parts = item.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return }
        if parts[0] == "bedtime" || parts[0] == "focus" {
            requestedSection = String(parts[0])
            return
        }
        guard let id = UUID(uuidString: String(parts[1])) else { return }
        let tab: Tab
        switch parts[0] {
        case "city": tab = .world
        case "alarm": tab = .alarms
        case "timer": tab = .timers
        default: return
        }
        requestedRow = RowRequest(tab: tab, row: id)
    }

    public func request(tab: Tab, row: UUID) {
        requestedTab = tab
        requestedRow = RowRequest(tab: tab, row: row)
    }

    public func takeRequestedSection() -> String? {
        defer { requestedSection = nil }
        return requestedSection
    }

    /// Explicitly drops any pending alarm, timer, bedtime, or focus open request.
    public func clearRequestedDestination() {
        requestedRow = nil
        requestedSection = nil
    }

    /// Inspects currently alerting alarms (e.g. when foregrounding during a snoozable AlarmKit ring)
    /// and selects the matching alarm row so opening Totality lands on it (alerts-check.md cause 12).
    public func openAlertingAlarmIfNeeded() async -> Bool {
        guard phase == .ready else { return false }
        let ringing = await scheduler.alertingAlarmIDs()
        guard let match = ringing.first(where: { id in alarms.contains { $0.id == id } }) else { return false }
        requestRow("alarm:\(match.uuidString)")
        return true
    }

    func takeRequestedRow() -> RowRequest? {
        guard phase == .ready, let request = requestedRow else { return nil }
        requestedRow = nil
        let exists: Bool
        switch request.tab {
        case .world:
            exists = items.shownCities.contains { $0.id == request.row }
            if !exists { notice = "This city is no longer saved." }
        case .alarms:
            exists = alarms.contains { $0.id == request.row }
            if !exists { notice = "This alarm is no longer here." }
        case .timers:
            let stamp = now
            exists = activeTimers(at: stamp).contains { $0.id == request.row }
                || recentlyFinishedTimer(request.row, at: stamp) != nil
            if !exists { notice = "This timer has ended or is no longer here." }
        case .stopwatch:
            exists = false
        }
        return exists ? request : nil
    }

    var focus: FocusLog
    private(set) var focusNotificationIssue: String?
    /// When the focus session running now ends. Breaks and paused sessions don't count.
    public var focusingUntil: Date? {
        guard focus.session.phase == .focus, focus.session.status == .running, let end = focus.session.endsAt, end > now else { return nil }
        return end
    }
    @ObservationIgnored private var focusNotificationTask: Task<Void, Never>?
    private static let focusKey = "clock.focus"
    /// Sets a focus session's two notifications.
    @ObservationIgnored var placeFocusAlerts: @Sendable (FocusSession, @Sendable () -> Date) async throws -> Void
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let owner: String?
    /// The account left, so nothing more is set or saved from here.
    @ObservationIgnored private var hasLeft = false
    /// The sample screens: nothing is read, written or set with iOS.
    @ObservationIgnored var isSample = false
    #if DEBUG
    var sampleBanner: DebugSavedState?
    #endif
    /// The screen a debug launch asks for.
    var debugRoute: String?
    /// The steady clock and this start-up's name, which keep timers right through a change of clocks.
    @ObservationIgnored var uptime: @Sendable () -> TimeInterval = { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }
    @ObservationIgnored var bootID: String?
    /// The alarm just deleted, while it can still be brought back.
    private(set) var deletedAlarm: ClockAlarm?

    private nonisolated static func currentBoot() -> String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }

    @ObservationIgnored private let book: ClockBook?
    @ObservationIgnored let scheduler: any AlarmScheduling
    @ObservationIgnored private let sounds: ClockSounds
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored let calendar: Calendar

    public init(
        book: ClockBook?, scheduler: any AlarmScheduling = SystemAlarms.make(), sounds: ClockSounds = ClockSounds(),
        calendar: Calendar = .autoupdatingCurrent, owner: String? = nil, defaults: UserDefaults = .standard,
        now: (@Sendable () -> Date)? = nil
    ) {
        self.book = book
        self.scheduler = scheduler
        self.sounds = sounds
        self.calendar = calendar
        clock = now ?? { Date() }
        bootID = now == nil ? ClockModel.currentBoot() : nil
        self.defaults = defaults
        placeFocusAlerts = { session, now in
            try await NotificationAlarms(owner: owner).replaceFocusNotifications(for: session, now: now)
        }
        focus = Self.savedFocus(in: defaults) ?? FocusLog()
        self.owner = owner
    }

    #if DEBUG
    var homeSampleDate: Date?
    #endif
    public var now: Date {
        #if DEBUG
        if let homeSampleDate { return homeSampleDate }
        #endif
        return clock()
    }
    /// True when alarms ring as real alarms here (AlarmKit, iOS 26 and later).
    public var ringsAsAlarm: Bool { scheduler.ringsAsAlarm }

    // MARK: Loading

    /// Reads both sealed records and sets every alarm with iOS again, so what rings matches what's shown.
    public func load() async {
        await loadStoredForHome()
        await resumeStoredAlarms()
    }

    public func loadStoredForHome() async {
        guard !isSample else { return }
        guard let book else {
            phase = .failed
            return
        }
        do {
            var stored = try await book.loadItems()
            if stored == nil, !hasLeft { stored = try await book.save(ClockItems.starting(at: now)) }
            let saved = try await book.loadDevice()
            // The account can leave while its records are being read.
            guard !hasLeft else { return }
            items = stored ?? ClockItems()
            device = saved ?? ClockDevice()
            if let hardware = hardwareID(), device.hardwareID != hardware {
                device = device.moved(to: hardware)
                if saved != nil { await keepDevice() }
            }
            phase = .ready
        } catch {
            if !hasLeft { phase = .failed }
            return
        }
    }

    public func resumeStoredAlarms() async {
        guard phase == .ready, !hasLeft, !isSample else { return }
        await holdToClockChanges()
        access = await scheduler.access()
        await dropFinishedTimers()
        guard !hasLeft else { return }
        // Only this account's alarms may ring. A timer that was cancelled when it signed out starts again.
        let set = await scheduler.keepOnly(Set(device.alarms.map(\.id) + device.timers.map(\.id) + [device.sleep.wakeAlarm.id]))
        await scheduleAll()
        guard access == .allowed else { return }
        for timer in activeTimers(at: now) where !timer.isPaused && !set.contains(timer.id) { await run(timer) }
        if focus.session.status == .running, let end = focus.session.endsAt, end > now { setFocusAlerts(for: focus.session) }
    }

    /// The account signed out, or another took its place. Its alarms, timers, bedtime and focus stop ringing
    /// here, and nothing of it stays in memory. `load()` sets them again when it signs back in.
    public func stopForAccountChange() async {
        hasLeft = true
        let alerts = focusNotificationTask
        focusNotificationTask = nil
        alerts?.cancel()
        await alerts?.value
        await scheduler.cancelEverything()
        #if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
        await FocusActivity.end()
        #endif
        phase = .loading
        items = ClockItems()
        device = ClockDevice()
        focus = FocusLog()
        failed = []
        deletedAlarm = nil
        notice = nil
        requestedRow = nil
        requestedTab = nil
        focusNotificationIssue = nil
    }

    /// Another device's cities, presets, stopwatch, alarms or bedtime may have come in through sync.
    /// Reconciles the OS scheduler so deleted or rescheduled alarms never ring at old times, while
    /// preserving each phone's own on/off switches.
    public func reload() async {
        guard let book, phase == .ready, !hasLeft, !isSample else { return }
        if let stored = try? await book.loadItems() {
            let merged = ClockItems.merged(stored, items)
            if merged != items { items = merged }
        }
        if let synced = try? await book.loadAlarmsRecord() {
            let oldAlarms = device.alarms
            let oldSleep = device.sleep
            let updated = synced.applied(to: device)
            if updated != device {
                let removedIDs = Set(oldAlarms.map(\.id)).subtracting(updated.alarms.map(\.id))
                device = updated
                await keepDevice()
                for id in removedIDs {
                    failed.remove(id)
                    await scheduler.cancelAlarm(id)
                }
                if access == .allowed {
                    let oldByID = Dictionary(uniqueKeysWithValues: oldAlarms.map { ($0.id, $0) })
                    for alarm in updated.alarms where oldByID[alarm.id] != alarm {
                        await place(alarm)
                    }
                    if updated.sleep != oldSleep {
                        await placeSleep()
                    }
                }
            }
        }
    }

    public func requestAccess() async {
        access = await scheduler.requestAccess()
        if access == .allowed { await scheduleAll() }
    }

    /// Asks iOS how things stand, for coming back from Settings.
    /// A running timer or stopwatch keeps counting what really passed when the date or time is changed.
    public func holdToClockChanges() async {
        guard phase == .ready, !hasLeft, !isSample, let bootID else { return }
        let wall = now
        let ticks = uptime()
        var deviceChanged = false
        for index in device.timers.indices {
            guard let start = device.timers[index].startedAt else { continue }
            if let fixed = device.timers[index].anchor?.corrected(boot: bootID, ticks: ticks, wall: wall, start: start) {
                device.timers[index].startedAt = fixed
                device.timers[index].anchor?.start = fixed
                deviceChanged = true
            } else if device.timers[index].anchor?.boot != bootID || device.timers[index].anchor?.start != start {
                device.timers[index].anchor = ClockAnchor(boot: bootID, ticks: ticks - wall.timeIntervalSince(start), start: start)
                deviceChanged = true
            }
        }
        var itemsChanged = false
        if let start = items.stopwatch.startedAt {
            if let fixed = device.stopwatchAnchor?.corrected(boot: bootID, ticks: ticks, wall: wall, start: start) {
                items.stopwatch.startedAt = fixed
                items.stopwatch.updatedAt = wall
                device.stopwatchAnchor?.start = fixed
                deviceChanged = true
                itemsChanged = true
            } else if device.stopwatchAnchor?.boot != bootID || device.stopwatchAnchor?.start != start {
                device.stopwatchAnchor = ClockAnchor(boot: bootID, ticks: ticks - wall.timeIntervalSince(start), start: start)
                deviceChanged = true
            }
        }
        if deviceChanged { await keepDevice() }
        if itemsChanged { await keepItems() }
    }

    public func refreshAccess() async {
        let was = access
        access = await scheduler.access()
        if was != .allowed, access == .allowed { await scheduleAll() }
    }

    // MARK: Focus

    func refreshFocus() {
        readFocus()
        var updated = focus
        FocusLog.advance(&updated, at: now)
        keepFocus(updated)
        showFocusActivity()
    }

    /// The lock screen's buttons change the saved round while the model holds an older one.
    private func readFocus() {
        guard !isSample, !hasLeft, let stored = Self.savedFocus(in: defaults), stored != focus else { return }
        focus = stored
    }

    static func savedFocus(in defaults: UserDefaults) -> FocusLog? {
        defaults.data(forKey: focusKey).flatMap { try? PropertyListDecoder().decode(FocusLog.self, from: $0) }
    }

    static func saveFocus(_ log: FocusLog, in defaults: UserDefaults) -> Bool {
        guard let data = try? PropertyListEncoder().encode(log) else { return false }
        defaults.set(data, forKey: focusKey)
        return true
    }

    private func showFocusActivity() {
        #if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
        guard !isSample, !hasLeft else { return }
        let (session, stamp, account) = (focus.session, now, owner)
        Task { await FocusActivity.follow(session, at: stamp, owner: account) }
        #endif
    }

    func changeFocus(_ action: FocusSession.Action) {
        readFocus()
        var updated = focus
        let changed = FocusLog.apply(action, to: &updated, at: now)
        keepFocus(updated)
        guard changed, focus == updated else { return }
        setFocusAlerts(for: updated.session)
        showFocusActivity()
    }

    private func setFocusAlerts(for session: FocusSession) {
        guard !isSample else { return }
        guard !hasLeft else { return }
        focusNotificationIssue = nil
        let previous = focusNotificationTask
        previous?.cancel()
        let clock = self.clock
        let place = placeFocusAlerts
        focusNotificationTask = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                try await place(session, clock)
            } catch {
                if !Task.isCancelled, self?.focus.session == session {
                    self?.focusNotificationIssue = "Focus alerts couldn't be set. Check notification settings."
                }
            }
        }
    }

    private func keepFocus(_ updated: FocusLog) {
        if isSample {
            focus = updated
            return
        }
        guard !hasLeft, updated != focus else { return }
        guard Self.saveFocus(updated, in: defaults) else {
            notice = "Your focus progress couldn't be saved on this device."
            return
        }
        focus = updated
    }

    private func scheduleAll() async {
        guard access == .allowed, !hasLeft else { return }
        for alarm in device.alarms { await place(alarm) }
        await placeSleep()
    }

    /// The Alarms or Timers switch changed: schedule or cancel to match.
    public func alertSwitchesChanged() async {
        await scheduleAll()
        guard access == .allowed else { return }
        for timer in activeTimers(at: now) { await run(timer) }
    }

    // MARK: World clock

    public func addCity(_ choice: CityList.Choice) async {
        guard !items.shownCities.contains(where: { $0.timeZoneID == choice.timeZoneID }) else { return }
        let order = (items.shownCities.map(\.order).max() ?? 0) + 1
        items.cities.append(WorldCity(name: choice.name, timeZoneID: choice.timeZoneID, order: order, updatedAt: now))
        await keepItems()
    }

    public func removeCity(_ id: UUID) async {
        // A removal only counts if it's later than the city's last change, so it never ties with it.
        let changed = items.cities.first { $0.id == id }?.updatedAt ?? now
        items.remove(id, at: max(now, changed.addingTimeInterval(0.001)))
        await keepItems()
    }

    public func moveCities(from source: IndexSet, to destination: Int) async {
        var cities = listedCities
        cities.move(fromOffsets: source, toOffset: destination)
        // Saving merges with the stored copy, later wins. A move in the same instant as the last edit
        // would tie and could lose, so the move's stamp is always after every city it reorders.
        let latest = items.cities.map(\.updatedAt).max() ?? now
        let stamp = max(now, latest.addingTimeInterval(0.001))
        for (index, city) in cities.enumerated() {
            guard let at = items.cities.firstIndex(where: { $0.id == city.id }) else { continue }
            items.cities[at].order = Double(index + 1)
            items.cities[at].updatedAt = stamp
        }
        items.citiesOrderedAt = stamp
        await keepItems()
    }

    var listedCities: [WorldCity] { items.listedCities(home: calendar.timeZone, at: now) }

    // MARK: Alarms

    public var alarms: [ClockAlarm] {
        device.alarms.sorted { ($0.hour, $0.minute, $0.id.uuidString) < ($1.hour, $1.minute, $1.id.uuidString) }
    }

    /// Nothing will ring here: iOS has alarms off for Totality, or the Alarms switch in Notifications is.
    public var alarmsBlocked: Bool { access == .denied || !alarmsAllowed() }

    /// Said wherever an alarm that's on would otherwise look set.
    var blockedNote: String? {
        alarmsBlocked && (device.alarms.contains(where: \.isOn) || device.sleep.isOn) ? "Alarms can\u{2019}t ring" : nil
    }

    /// The soonest alarm that's set, bedtime's wake-up included.
    public var nextAlarm: (alarm: ClockAlarm, date: Date)? {
        guard !alarmsBlocked else { return nil }
        let set = device.alarms.filter { !failed.contains($0.id) } + (device.sleep.isOn ? [device.sleep.wakeAlarm] : [])
        return ClockMath.nextAlarm(in: set, after: now, in: calendar)
    }

    public func save(_ alarm: ClockAlarm) async {
        var alarm = alarm
        alarm.label = String(alarm.label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        alarm.updatedAt = now
        if alarm.isOn { alarm.fromOtherDevice = nil }
        if let index = device.alarms.firstIndex(where: { $0.id == alarm.id }) {
            device.alarms[index] = alarm
        } else {
            device.alarms.append(alarm)
        }
        await keepDevice()
        await pushSyncedAlarms(upserted: alarm)
        await askOnce()
        await place(alarm)
    }

    public func setOn(_ id: UUID, _ isOn: Bool) async {
        guard var alarm = device.alarms.first(where: { $0.id == id }) else { return }
        alarm.isOn = isOn
        await save(alarm)
    }

    public func deleteAlarm(_ id: UUID) async {
        deletedAlarm = device.alarms.first { $0.id == id }
        device.alarms.removeAll { $0.id == id }
        failed.remove(id)
        await scheduler.cancelAlarm(id)
        await keepDevice()
        await pushSyncedAlarms(removedID: id)
    }

    /// Puts the deleted alarm back as it was, on or off, and sets it with iOS again.
    public func undoDelete() async {
        guard let alarm = deletedAlarm else { return }
        deletedAlarm = nil
        await save(alarm)
    }

    /// Its five seconds are over.
    func forgetDeleted() { deletedAlarm = nil }

    /// An alarm another module asked for. Nothing calls this without the person pressing Set.
    public func make(_ draft: AlarmDraft) async throws -> AlarmMade {
        let parts = calendar.dateComponents([.hour, .minute], from: draft.fireDate)
        let alarm = ClockAlarm(
            hour: parts.hour ?? 0, minute: parts.minute ?? 0, label: draft.label, date: draft.fireDate, source: draft.source
        )
        await save(alarm)
        if failed.contains(alarm.id) { throw AlarmSchedulingError.failed }
        return AlarmMade(id: alarm.id, label: alarm.label, fireDate: draft.fireDate, isRealAlarm: ringsAsAlarm)
    }

    private func place(_ alarm: ClockAlarm) async {
        guard !hasLeft, !isSample else { return }
        guard alarmsAllowed() else {
            await scheduler.cancelAlarm(alarm.id)
            failed.remove(alarm.id)
            return
        }
        do {
            try await scheduler.schedule(alarm, sound: sounds.file(for: alarm.sound, own: device.sounds))
            // The account left while iOS was setting it.
            guard !hasLeft else { return await scheduler.cancelAlarm(alarm.id) }
            failed.remove(alarm.id)
        } catch {
            if alarm.isOn { failed.insert(alarm.id) } else { failed.remove(alarm.id) }
        }
    }

    /// Totality asks once, the first time something is set (section 7).
    private func askOnce() async {
        if access == .notAsked, !isSample { access = await scheduler.requestAccess() }
    }

    // MARK: Bedtime

    public func save(_ sleep: SleepSchedule) async {
        var sleep = sleep
        if sleep.isOn { sleep.fromOtherDevice = nil }
        sleep.updatedAt = now
        device.sleep = sleep
        await keepDevice()
        await pushSyncedSleep(sleep)
        if sleep.isOn { await askOnce() }
        await placeSleep()
    }

    private func pushSyncedAlarms(upserted: ClockAlarm? = nil, removedID: UUID? = nil) async {
        guard let book, !hasLeft, !isSample else { return }
        var record = (try? await book.loadAlarmsRecord()) ?? ClockAlarmsRecord(alarms: device.alarms, sleep: device.sleep, sleepUpdatedAt: device.sleep.updatedAt ?? .distantPast)
        if let upserted {
            record.removedAlarms[upserted.id] = nil
            if let idx = record.alarms.firstIndex(where: { $0.id == upserted.id }) {
                var shared = upserted
                // This phone shows the usual sound in place of another's own one. Keeping it that way
                // mustn't take theirs away.
                if shared.sound == .standard, case .own(let id) = record.alarms[idx].sound, !device.sounds.contains(where: { $0.id == id }) {
                    shared.sound = record.alarms[idx].sound
                }
                record.alarms[idx] = shared
            } else {
                record.alarms.append(upserted)
            }
        }
        if let removedID {
            record.alarms.removeAll { $0.id == removedID }
            record.removedAlarms[removedID] = now
        }
        _ = try? await book.saveSyncedAlarms(record)
    }

    private func pushSyncedSleep(_ sleep: SleepSchedule) async {
        guard let book, !hasLeft, !isSample else { return }
        var record = (try? await book.loadAlarmsRecord()) ?? ClockAlarmsRecord(alarms: device.alarms)
        record.sleep = sleep
        record.sleepUpdatedAt = sleep.updatedAt ?? now
        _ = try? await book.saveSyncedAlarms(record)
    }

    private func placeSleep() async {
        guard !hasLeft, !isSample else { return }
        let wake = device.sleep.wakeAlarm
        if device.sleep.isOn {
            await place(wake)
        } else {
            await scheduler.cancelAlarm(wake.id)
            failed.remove(wake.id)
        }
        await scheduler.bedtimeReminder(device.sleep.isOn ? device.sleep : nil)
        if hasLeft { await scheduler.bedtimeReminder(nil) }
    }

    // MARK: Timers

    private static let finishedTimerRetention: TimeInterval = 5 * 60

    public var timers: [RunningTimer] { activeTimers(at: now) }

    func activeTimers(at stamp: Date) -> [RunningTimer] {
        device.timers.filter { !$0.isFinished(at: stamp) }
    }

    func recentlyFinishedTimer(_ id: UUID, at stamp: Date) -> RunningTimer? {
        device.timers.first {
            $0.id == id && $0.isFinished(at: stamp) && Self.keepsFinishedTimer($0, at: stamp)
        }
    }

    private static func keepsFinishedTimer(_ timer: RunningTimer, at stamp: Date) -> Bool {
        guard let end = timer.endsAt else { return false }
        return stamp.timeIntervalSince(end) < finishedTimerRetention
    }

    public func startTimer(seconds: Int, label: String, sound: ClockSound = .standard) async {
        guard seconds > 0 else { return }
        pruneFinishedTimers(at: now)
        let timer = RunningTimer(label: String(label.prefix(40)), seconds: seconds, startedAt: now, sound: sound)
        device.timers.append(timer)
        await keepDevice()
        await holdToClockChanges()
        await askOnce()
        await run(timer)
    }

    public func start(_ preset: TimerPreset) async {
        await startTimer(seconds: preset.seconds, label: preset.name, sound: preset.sound ?? .standard)
    }

    public func pause(_ id: UUID) async {
        let stamp = now
        guard let index = device.timers.firstIndex(where: { $0.id == id }),
              !device.timers[index].isFinished(at: stamp) else { return }
        device.timers[index].pause(at: stamp)
        await scheduler.pause(device.timers[index])
        await keepDevice()
    }

    public func resume(_ id: UUID) async {
        guard let index = device.timers.firstIndex(where: { $0.id == id }) else { return }
        device.timers[index].resume(at: now)
        await keepDevice()
        await holdToClockChanges()
        await run(device.timers[index])
    }

    public func cancel(_ id: UUID) async {
        device.timers.removeAll { $0.id == id }
        failed.remove(id)
        await scheduler.cancelTimer(id)
        await keepDevice()
    }

    private func run(_ timer: RunningTimer) async {
        guard !hasLeft, !isSample else { return }
        guard timersAllowed() else {
            await scheduler.cancelTimer(timer.id)
            failed.remove(timer.id)
            return
        }
        do {
            try await scheduler.start(timer, sound: sounds.file(for: timer.sound, own: device.sounds), at: now)
            guard !hasLeft else { return await scheduler.cancelTimer(timer.id) }
            failed.remove(timer.id)
        } catch {
            failed.insert(timer.id)
        }
    }

    /// Keep recent rings in the sealed device record so a tap can find them even after a cold launch.
    func dropFinishedTimers() async {
        let count = device.timers.count
        pruneFinishedTimers(at: now)
        if device.timers.count != count { await keepDevice() }
    }

    private func pruneFinishedTimers(at stamp: Date) {
        device.timers.removeAll { $0.isFinished(at: stamp) && !Self.keepsFinishedTimer($0, at: stamp) }
    }

    /// Changes a preset without starting anything. Timers already running from it are left as they are.
    public func updatePreset(_ id: UUID, name: String, seconds: Int, sound: ClockSound) async {
        guard seconds > 0, let index = items.presets.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        items.presets[index].name = cleaned.isEmpty ? ClockMath.length(seconds) : String(cleaned.prefix(24))
        items.presets[index].seconds = seconds
        items.presets[index].sound = sound == .standard ? nil : sound
        items.presets[index].updatedAt = max(now, items.presets[index].updatedAt.addingTimeInterval(0.001))
        await keepItems()
    }

    public func addPreset(name: String, seconds: Int, sound: ClockSound = .standard) async {
        guard seconds > 0 else { return }
        let order = (items.shownPresets.map(\.order).max() ?? 0) + 1
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        items.presets.append(TimerPreset(name: cleaned.isEmpty ? ClockMath.length(seconds) : String(cleaned.prefix(24)), seconds: seconds, order: order, updatedAt: now, sound: sound == .standard ? nil : sound))
        await keepItems()
    }

    public func removePreset(_ id: UUID) async {
        items.remove(id, at: now)
        await keepItems()
    }

    // MARK: Stopwatch

    public var stopwatch: Stopwatch { items.stopwatch }

    public func startStopwatch() async {
        items.stopwatch.start(at: now)
        await keepItems()
        await holdToClockChanges()
    }

    public func stopStopwatch() async {
        items.stopwatch.stop(at: now)
        await keepItems()
    }

    public func lap() async {
        items.stopwatch.lap(at: now)
        await keepItems()
    }

    public func resetStopwatch() async {
        items.stopwatch.reset(at: now)
        await keepItems()
    }

    // MARK: Sounds

    public var ownSounds: [OwnSound] { device.sounds }

    public func addSound(from url: URL, named name: String) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let sound = try sounds.add(from: url, named: name)
            device.sounds.append(sound)
            await keepDevice()
        } catch {
            notice = "That sound couldn't be added. Try a different file."
        }
    }

    public func removeSound(_ id: UUID) async {
        guard let sound = device.sounds.first(where: { $0.id == id }) else { return }
        device.sounds.removeAll { $0.id == id }
        // Anything ringing with it goes back to the standard sound.
        for index in device.alarms.indices where device.alarms[index].sound == .own(id) { device.alarms[index].sound = .standard }
        if device.sleep.sound == .own(id) { device.sleep.sound = .standard }
        sounds.remove(sound)
        await keepDevice()
        await scheduleAll()
    }

    public func soundName(_ sound: ClockSound) -> String {
        switch sound {
        case .standard: "Standard"
        case .tone(let tone): tone.name
        case .own(let id): device.sounds.first { $0.id == id }?.name ?? "Standard"
        }
    }

    // MARK: Keeping

    private func keepItems() async {
        guard let book, !hasLeft, !isSample else { return }
        do { items = try await book.save(items) } catch { notice = "This change couldn't be saved on this iPhone." }
    }

    private func keepDevice() async {
        guard let book, !hasLeft, !isSample else { return }
        device.updatedAt = now
        do { try await book.save(device) } catch { notice = "This change couldn't be saved on this iPhone." }
    }

    // MARK: Home

    /// The tile's lines: the next alarm, or a running timer.
    var homePreset: TimerPreset? { homeTimer == nil ? items.shownPresets.first : nil }

    /// A world clock occupies the inline preset's space. Keep Start reachable on hold.
    public var homeMenuPreset: TimerPreset? {
        phase == .ready && !items.shownCities.isEmpty ? homePreset : nil
    }

    public func startHomePreset(_ preset: TimerPreset) async {
        guard phase == .ready, homePreset == preset else { return }
        await start(preset)
    }

    /// An active countdown takes priority over paused timers on the fixed Home tile.
    var homeTimer: RunningTimer? {
        let stamp = now
        let active = activeTimers(at: stamp)
        return active.filter { !$0.isPaused }.min { $0.remaining(at: stamp) < $1.remaining(at: stamp) }
            ?? active.first
    }

    public var glance: ModuleGlance? {
        guard phase == .ready else { return nil }
        let stamp = now
        if let timer = homeTimer {
            return ModuleGlance(lines: ["\(timer.label.isEmpty ? "Timer" : timer.label) · \(ClockMath.duration(timer.remaining(at: stamp)))"])
        }
        if let next = nextAlarm {
            return ModuleGlance(lines: ["\(next.date.formatted(.dateTime.weekday(.abbreviated).hour().minute())) \(ClockMath.until(next.date, from: stamp))"])
        }
        return ModuleGlance(lines: ["No alarms yet"], isQuiet: true)
    }
}
