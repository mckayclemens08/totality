import Foundation
import Testing
import TotalityCore
import TotalityUI
@testable import TotalityClock

final class MemoryBlobs: BlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var blobs: [String: Data] = [:]

    func read(_ name: String) throws -> Data? { lock.withLock { blobs[name] } }
    func write(_ data: Data, as name: String) throws { lock.withLock { blobs[name] = data } }
    func delete(_ name: String) throws { _ = lock.withLock { blobs.removeValue(forKey: name) } }
    func names() throws -> [String] { lock.withLock { Array(blobs.keys) } }
    func exists(_ name: String) throws -> Bool { lock.withLock { blobs[name] != nil } }
    var everything: Data { lock.withLock { blobs.values.reduce(Data(), +) } }
}

/// What a test set with "iOS": nothing rings.
final class FakeAlarms: AlarmScheduling, @unchecked Sendable {
    let ringsAsAlarm: Bool
    var state: AlarmAccess
    var refuse: Set<UUID> = []
    private(set) var alarms: [UUID: ClockAlarm] = [:]
    private(set) var timers: [UUID: RunningTimer] = [:]
    private(set) var bedtime: SleepSchedule?

    init(ringsAsAlarm: Bool = true, state: AlarmAccess = .allowed) {
        self.ringsAsAlarm = ringsAsAlarm
        self.state = state
    }

    func access() async -> AlarmAccess { state }
    func requestAccess() async -> AlarmAccess {
        if state == .notAsked { state = .allowed }
        return state
    }
    func schedule(_ alarm: ClockAlarm, sound: String?) async throws {
        alarms[alarm.id] = nil
        guard alarm.isOn else { return }
        guard state == .allowed, !refuse.contains(alarm.id) else { throw AlarmSchedulingError.failed }
        alarms[alarm.id] = alarm
    }
    func cancelAlarm(_ id: UUID) async { alarms[id] = nil }
    func start(_ timer: RunningTimer, sound: String?, at now: Date) async throws {
        guard state == .allowed else { throw AlarmSchedulingError.notAllowed }
        timers[timer.id] = timer
    }
    func pause(_ timer: RunningTimer) async { timers[timer.id] = nil }
    func cancelTimer(_ id: UUID) async { timers[id] = nil }
    func bedtimeReminder(_ sleep: SleepSchedule?) async { bedtime = sleep }
    func keepOnly(_ ids: Set<UUID>) async -> Set<UUID> {
        alarms = alarms.filter { ids.contains($0.key) }
        timers = timers.filter { ids.contains($0.key) }
        return Set(alarms.keys).union(timers.keys)
    }
    func cancelEverything() async {
        alarms = [:]
        timers = [:]
        bedtime = nil
    }
}

/// A moving clock for tests.
final class TestClock: @unchecked Sendable {
    var date: Date
    init(_ date: Date) { self.date = date }
}

func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    calendar.locale = Locale(identifier: "en_US")
    calendar.firstWeekday = 1
    return calendar
}

let denver = calendar("America/Denver")

func moment(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, in calendar: Calendar = denver) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

/// Friday 20 November 2026, 2:35 pm in Denver.
let friday = moment(2026, 11, 20, 14, 35)

@Suite struct ClockMathTests {
    @Test("A repeating alarm rings on its next weekday, a once alarm at its next time")
    func nextFire() {
        let saturdays = ClockAlarm(hour: 7, minute: 30, weekdays: [7])
        #expect(ClockMath.nextFire(of: saturdays, after: friday, in: denver) == moment(2026, 11, 21, 7, 30))
        let once = ClockAlarm(hour: 6, minute: 0)
        #expect(ClockMath.nextFire(of: once, after: friday, in: denver) == moment(2026, 11, 21, 6, 0))
        let later = ClockAlarm(hour: 15, minute: 0)
        #expect(ClockMath.nextFire(of: later, after: friday, in: denver) == moment(2026, 11, 20, 15, 0))
        var off = later
        off.isOn = false
        #expect(ClockMath.nextFire(of: off, after: friday, in: denver) == nil)
        let past = ClockAlarm(hour: 5, minute: 45, date: moment(2026, 11, 19, 5, 45))
        #expect(ClockMath.nextFire(of: past, after: friday, in: denver) == nil)
    }

    @Test("The mockup's next-alarm line")
    func until() {
        #expect(ClockMath.until(moment(2026, 11, 21, 7, 30), from: friday) == "in 16 h 55 min")
        #expect(ClockMath.until(friday.addingTimeInterval(20), from: friday) == "in 1 min")
        #expect(ClockMath.until(friday.addingTimeInterval(3 * 3600), from: friday) == "in 3 h")
        #expect(ClockMath.until(friday.addingTimeInterval(50 * 3600), from: friday) == "in 2 d 2 h")
    }

    @Test("World clock offsets and days, daylight saving included")
    func offsets() {
        let local = TimeZone(identifier: "America/Denver")!
        #expect(ClockMath.offset(of: TimeZone(identifier: "America/New_York")!, from: local, at: friday) == "2 h ahead")
        #expect(ClockMath.offset(of: TimeZone(identifier: "Asia/Kolkata")!, from: local, at: friday) == "12 h 30 min ahead")
        #expect(ClockMath.offset(of: TimeZone(identifier: "Pacific/Honolulu")!, from: local, at: friday) == "3 h behind")
        #expect(ClockMath.offset(of: local, from: local, at: friday) == "Same time")
        // Phoenix keeps no daylight saving, so in July it matches Los Angeles, and in November Denver.
        #expect(ClockMath.offset(of: TimeZone(identifier: "America/Phoenix")!, from: local, at: friday) == "Same time")
        #expect(ClockMath.offset(of: TimeZone(identifier: "America/Phoenix")!, from: local, at: moment(2026, 7, 1, 12)) == "1 h behind")
        let evening = moment(2026, 11, 20, 20, 0)
        #expect(ClockMath.dayWord(in: TimeZone(identifier: "Asia/Tokyo")!, local: local, at: evening) == "Tomorrow")
        #expect(ClockMath.dayWord(in: TimeZone(identifier: "America/New_York")!, local: local, at: friday) == nil)
        #expect(ClockMath.dayWord(in: TimeZone(identifier: "Pacific/Honolulu")!, local: local, at: moment(2026, 11, 20, 1, 0)) == "Yesterday")
    }

    @Test func durations() {
        #expect(ClockMath.duration(768) == "12:48")
        #expect(ClockMath.duration(3723) == "1:02:03")
        #expect(ClockMath.duration(7.42, hundredths: true) == "00:07.42")
        #expect(ClockMath.length(180) == "3 min")
        #expect(ClockMath.length(5400) == "1 h 30 min")
        #expect(ClockMath.length(45) == "45 s")
        #expect(ClockMath.repeatText([2, 3, 4, 5, 6], calendar: denver) == "Weekdays")
        #expect(ClockMath.repeatText([3, 5], calendar: denver) == "Tue, Thu")
        #expect(ClockMath.repeatText([], calendar: denver) == "Once")
    }

    @Test("Bedtime's reminder lands on the night before each wake-up day")
    func bedtime() {
        let sleep = SleepSchedule(bedHour: 22, bedMinute: 30, wakeHour: 6, wakeMinute: 30, weekdays: [2], remindMinutes: 15, isOn: true)
        let parts = NotificationAlarms.bedtimeParts(sleep)
        #expect(parts.count == 1)
        #expect(parts[0].0 == 1)
        #expect(parts[0].1.hour == 22 && parts[0].1.minute == 15)
        // Bed after midnight is the wake-up's own day.
        let late = SleepSchedule(bedHour: 0, bedMinute: 30, wakeHour: 8, wakeMinute: 0, weekdays: [7], remindMinutes: 0, isOn: true)
        #expect(NotificationAlarms.bedtimeParts(late)[0].0 == 7)
        // A reminder before a just-after-midnight bedtime moves to the night before.
        let early = SleepSchedule(bedHour: 0, bedMinute: 10, wakeHour: 8, wakeMinute: 0, weekdays: [1], remindMinutes: 15, isOn: true)
        #expect(NotificationAlarms.bedtimeParts(early)[0].0 == 7)
        #expect(NotificationAlarms.bedtimeParts(early)[0].1.hour == 23)
        #expect(sleep.sleepMinutes == 8 * 60)
    }

    @Test("Cities come from the device's time zones, searched by word")
    func cities() {
        #expect(CityList.all.contains { $0.name == "New York" && $0.timeZoneID == "America/New_York" })
        #expect(!CityList.all.contains { $0.timeZoneID.hasPrefix("Etc/") || $0.timeZoneID == "GMT" })
        #expect(CityList.search("york").contains { $0.name == "New York" })
        #expect(CityList.search("phoe").map(\.name) == ["Phoenix"])
    }
}

@Suite struct StopwatchAndTimerTests {
    @Test("The stopwatch counts from its start, laps, and marks the fastest and slowest")
    func stopwatch() {
        var watch = Stopwatch()
        #expect(watch.isReset)
        watch.start(at: friday)
        watch.lap(at: friday.addingTimeInterval(10))
        watch.lap(at: friday.addingTimeInterval(14))
        watch.lap(at: friday.addingTimeInterval(30))
        #expect(watch.laps == [10, 4, 16])
        #expect(watch.fastestLap == 1)
        #expect(watch.slowestLap == 2)
        watch.stop(at: friday.addingTimeInterval(31))
        #expect(watch.elapsed(at: friday.addingTimeInterval(500)) == 31)
        #expect(watch.currentLap(at: friday.addingTimeInterval(500)) == 1)
        watch.reset(at: friday)
        #expect(watch.isReset)
    }

    @Test("A timer is a start and a length, so pausing keeps what's left")
    func timer() {
        var timer = RunningTimer(label: "Pasta", seconds: 1200, startedAt: friday)
        #expect(timer.remaining(at: friday.addingTimeInterval(432)) == 768)
        #expect(timer.endsAt == friday.addingTimeInterval(1200))
        timer.pause(at: friday.addingTimeInterval(432))
        #expect(timer.endsAt == nil)
        #expect(timer.remaining(at: friday.addingTimeInterval(9000)) == 768)
        timer.resume(at: friday.addingTimeInterval(1000))
        #expect(timer.endsAt == friday.addingTimeInterval(1768))
        #expect(timer.isFinished(at: friday.addingTimeInterval(1768)))
    }
}

@Suite struct ClockMergeTests {
    @Test("The home city comes first, the others by their time until an order is made, and a merge keeps it")
    func cityOrder() throws {
        let home = try #require(TimeZone(identifier: "America/Denver"))
        let cities = [("Tokyo", "Asia/Tokyo"), ("London", "Europe/London"), ("Denver", "America/Denver")]
            .enumerated().map { WorldCity(name: $1.0, timeZoneID: $1.1, order: Double($0), updatedAt: friday) }
        var items = ClockItems(cities: cities)
        #expect(items.listedCities(home: home, at: friday).map(\.name) == ["Denver", "London", "Tokyo"])
        items.citiesOrderedAt = friday
        #expect(items.listedCities(home: home, at: friday).map(\.name) == ["Denver", "Tokyo", "London"])
        #expect(ClockItems.merged(ClockItems(), items).citiesOrderedAt == friday)
    }

    @Test("Two devices' cities and presets come together, later of each, removals kept")
    func merge() {
        let early = friday
        let late = friday.addingTimeInterval(60)
        let tokyo = WorldCity(name: "Tokyo", timeZoneID: "Asia/Tokyo", order: 1, updatedAt: early)
        var renamed = tokyo
        renamed.name = "Tōkyō"
        renamed.updatedAt = late
        let london = WorldCity(name: "London", timeZoneID: "Europe/London", order: 2, updatedAt: early)
        var one = ClockItems(cities: [tokyo, london])
        one.remove(london.id, at: late)
        let other = ClockItems(cities: [renamed, london])
        let merged = ClockItems.merged(one, other)
        #expect(merged == ClockItems.merged(other, one))
        #expect(merged.shownCities.map(\.name) == ["Tōkyō"])
        #expect(ClockItems.merged(merged, merged) == merged)
        // Adding London back later brings it back.
        var back = london
        back.updatedAt = late.addingTimeInterval(1)
        #expect(ClockItems.merged(merged, ClockItems(cities: [back])).shownCities.count == 2)
    }
}

@Suite struct ClockBookTests {
    @Test("Both records are sealed: no city, label or preset is readable in storage")
    func sealed() async throws {
        let blobs = MemoryBlobs()
        let book = ClockBook(store: blobs, rootKey: try ContentRootKey.generate())
        try await book.save(ClockItems(cities: [WorldCity(name: "Reykjavik", timeZoneID: "Atlantic/Reykjavik", order: 1, updatedAt: friday)]))
        try await book.save(ClockDevice(alarms: [ClockAlarm(hour: 5, minute: 45, label: "Flight to Phoenix")]))
        let text = String(decoding: blobs.everything, as: UTF8.self)
        #expect(!text.contains("Reykjavik"))
        #expect(!text.contains("Phoenix"))
        #expect(try await book.loadItems()?.shownCities.first?.name == "Reykjavik")
        #expect(try await book.loadDevice()?.alarms.first?.label == "Flight to Phoenix")
    }

    @Test("ClockBook exposes synced cities and auto-migrated alarms while keeping raw device timers local")
    func deviceStaysHome() async throws {
        let book = ClockBook(store: MemoryBlobs(), rootKey: try ContentRootKey.generate())
        try await book.save(ClockItems())
        try await book.save(ClockDevice(alarms: [ClockAlarm(hour: 6, minute: 15)], timers: [RunningTimer(label: "Tea", seconds: 120, startedAt: nil)]))
        let ids = try await book.sealedObjectIDs()
        #expect(ids.count == 2)
        var kinds = Set<ContentKind>()
        for id in ids {
            if let object = try await book.sealedObject(id) { kinds.insert(object.kind) }
        }
        #expect(kinds == [.clockItems, .clockAlarms])
        #expect(book.kinds == [.clockItems, .clockAlarms])
    }
}

/// The two-user test (issue 204, step 7): user B can't read A's clock record, and sync won't take it.
@Suite struct ClockTwoUserTests {
    @Test("User 2 can't read user 1's clock record, and their records never share an ID")
    func staysPrivate() async throws {
        let user1 = ClockBook(store: MemoryBlobs(), rootKey: try ContentRootKey.generate())
        try await user1.save(ClockItems(cities: [WorldCity(name: "Lagos", timeZoneID: "Africa/Lagos", order: 1, updatedAt: friday)]))
        let id = try #require(try await user1.sealedObjectIDs().first)
        let object = try #require(try await user1.sealedObject(id))

        let user2 = ClockBook(store: MemoryBlobs(), rootKey: try ContentRootKey.generate())
        try await user2.save(ClockItems())
        #expect(try await user2.sealedObjectIDs() != [id])
        await #expect(throws: (any Error).self) { try await user2.store(object, ifLocalHash: nil) }
        #expect(try await user2.loadItems()?.shownCities.isEmpty == true)
    }
}

@MainActor
@Suite struct ClockModelTests {
    @Test func homeAlarmUsesCalendarDays() async throws {
        let (clock, _) = try await model()
        let tile = ClockHomeTile(model: clock, size: .medium)
        let start = clock.calendar.startOfDay(for: clock.now)
        let late = try #require(clock.calendar.date(byAdding: .minute, value: -5, to: start))
        #expect(tile.alarmLabel(start, from: late) == "Alarm tomorrow")
        let later = try #require(clock.calendar.date(byAdding: .day, value: 2, to: start))
        #expect(tile.alarmLabel(later, from: late) == "Alarm in 3 days")
        #expect(tile.alarmLabel(start.addingTimeInterval(600), from: start) == "Alarm in 10 min")
    }

    @Test func homePresetRemainsAvailableWithCityAndCannotStartTwice() async throws {
        let (clock, _) = try await model()
        let preset = try #require(clock.homePreset)
        #expect(clock.homeMenuPreset == nil)
        clock.items.cities = [WorldCity(name: "London", timeZoneID: "Europe/London", order: 0, updatedAt: clock.now)]
        let action = try #require(clock.homeMenuPreset)
        #expect(action == preset)
        await clock.startHomePreset(action)
        #expect(clock.homeTimer?.label == preset.name)
        #expect(clock.homeMenuPreset == nil)
        await clock.startHomePreset(action)
        #expect(clock.timers.count == 1)
    }

    #if DEBUG
    @Test func homeAlarmAndCityUseTheSameSampleInstant() async throws {
        let (clock, _) = try await model()
        clock.applyDebugSample()
        let next = try #require(clock.nextAlarm)
        let tile = ClockHomeTile(model: clock, size: .medium)
        #expect(tile.alarmLabel(next.date, from: clock.now) == "Alarm tomorrow")
        #expect(next.alarm.hour == 6 && next.alarm.minute == 30)
        let city = try #require(clock.items.shownCities.first)
        var london = clock.calendar
        london.timeZone = try #require(city.timeZone)
        #expect(london.component(.hour, from: clock.now) == 16)
        #expect(london.component(.minute, from: clock.now) == 41)
    }
    #endif

    func model(_ alarms: FakeAlarms = FakeAlarms(), at clock: TestClock = TestClock(friday)) async throws -> (ClockModel, ClockBook) {
        let book = ClockBook(store: MemoryBlobs(), rootKey: try ContentRootKey.generate())
        let model = ClockModel(
            book: book, scheduler: alarms, sounds: ClockSounds(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            calendar: denver, now: { clock.date }
        )
        await model.load()
        return (model, book)
    }

    @Test("A new person starts with the mockup's presets and no alarms")
    func starting() async throws {
        let (model, _) = try await model()
        #expect(model.phase == .ready)
        #expect(model.items.shownPresets.map(\.name) == ["Tea", "Eggs", "Focus"])
        #expect(model.alarms.isEmpty)
        #expect(model.glance == ModuleGlance(lines: ["No alarms yet"], isQuiet: true))
    }

    @Test("Saving an alarm sets it with iOS and shows it as next")
    func alarms() async throws {
        let fake = FakeAlarms()
        let (model, book) = try await model(fake)
        let run = ClockAlarm(hour: 7, minute: 30, label: "Long run", weekdays: [7])
        await model.save(run)
        #expect(fake.alarms[run.id] != nil)
        #expect(model.nextAlarm?.date == moment(2026, 11, 21, 7, 30))
        #expect(model.glance?.lines.first?.hasSuffix("in 16 h 55 min") == true)
        await model.setOn(run.id, false)
        #expect(fake.alarms[run.id] == nil)
        #expect(model.nextAlarm == nil)
        #expect(try await book.loadDevice()?.alarms.first?.isOn == false)
        await model.deleteAlarm(run.id)
        #expect(model.alarms.isEmpty)
    }

    @Test("With the Alarms or Timers switch off nothing rings; turning it back on sets everything again")
    func switchesOff() async throws {
        let fake = FakeAlarms()
        let (model, _) = try await model(fake)
        var alarmsOn = false
        var timersOn = false
        model.alarmsAllowed = { alarmsOn }
        model.timersAllowed = { timersOn }
        let run = ClockAlarm(hour: 7, minute: 30, label: "Long run")
        await model.save(run)
        await model.startTimer(seconds: 300, label: "Tea")
        #expect(fake.alarms.isEmpty && fake.timers.isEmpty)
        #expect(model.failed.isEmpty, "a switched-off alarm isn't shown as failed")
        alarmsOn = true
        timersOn = true
        await model.alertSwitchesChanged()
        #expect(fake.alarms[run.id] != nil)
        #expect(fake.timers.count == 1)
        alarmsOn = false
        await model.alertSwitchesChanged()
        #expect(fake.alarms.isEmpty && fake.timers.count == 1)
    }

    @Test("An alarm iOS refuses shows a warning and isn't counted as set")
    func refused() async throws {
        let fake = FakeAlarms()
        let (model, _) = try await model(fake)
        let alarm = ClockAlarm(hour: 6, minute: 15)
        fake.refuse = [alarm.id]
        await model.save(alarm)
        #expect(model.failed.contains(alarm.id))
        #expect(model.nextAlarm == nil)
    }

    @Test("Totality asks once, the first time an alarm is set")
    func asksOnce() async throws {
        let fake = FakeAlarms(state: .notAsked)
        let (model, _) = try await model(fake)
        #expect(model.access == .notAsked)
        await model.save(ClockAlarm(hour: 6, minute: 0))
        #expect(model.access == .allowed)
        #expect(fake.alarms.count == 1)
    }

    @Test("Another module's alarm is set once, on its day, with its source")
    func fromAnotherModule() async throws {
        let fake = FakeAlarms(ringsAsAlarm: false)
        let (model, _) = try await model(fake)
        let fire = moment(2026, 11, 24, 5, 45)
        let made = try await model.make(AlarmDraft(label: "Flight to Phoenix", fireDate: fire, source: TaskSource(module: .calendar, itemID: "own-1", title: "Flight to Phoenix")))
        #expect(made.isRealAlarm == false)
        #expect(made.line.contains("silent switch"))
        let alarm = try #require(model.alarms.first)
        #expect(alarm.date == fire)
        #expect(alarm.weekdays.isEmpty)
        #expect(alarm.source?.module == .calendar)
        #expect(fake.alarms[alarm.id] != nil)
    }

    @Test("Home keeps a paused timer reachable and prioritizes the soonest running countdown")
    func homeCountdown() async throws {
        let (clock, _) = try await model()
        let preset = try #require(clock.homePreset)
        await clock.start(preset)
        #expect(clock.homePreset == nil)
        let first = try #require(clock.homeTimer)
        #expect(first.label == preset.name)
        await clock.cancel(first.id)
        await clock.startTimer(seconds: 600, label: "Bread")
        await clock.startTimer(seconds: 90, label: "Tea")
        let tea = try #require(clock.homeTimer)
        #expect(tea.label == "Tea")
        await clock.pause(tea.id)
        let bread = try #require(clock.homeTimer)
        #expect(bread.label == "Bread")
        await clock.pause(bread.id)
        #expect(clock.homeTimer?.isPaused == true)
        #expect(clock.glance?.isQuiet == false)
        await clock.resume(tea.id)
        #expect(clock.homeTimer?.id == tea.id)
    }

    @Test("Timers pause, resume and cancel with iOS, and a finished one is dropped")
    func timers() async throws {
        let fake = FakeAlarms()
        let clock = TestClock(friday)
        let (model, book) = try await model(fake, at: clock)
        await model.start(model.items.shownPresets[0])
        let id = try #require(model.timers.first?.id)
        #expect(fake.timers[id] != nil)
        clock.date = friday.addingTimeInterval(60)
        await model.pause(id)
        #expect(fake.timers[id] == nil)
        #expect(model.timers.first?.remaining(at: clock.date.addingTimeInterval(999)) == 120)
        await model.resume(id)
        #expect(fake.timers[id] != nil)
        clock.date = friday.addingTimeInterval(1000)
        await model.dropFinishedTimers()
        #expect(model.timers.isEmpty)
        await model.startTimer(seconds: 60, label: "Laundry")
        let laundry = try #require(model.timers.first?.id)
        await model.cancel(laundry)
        #expect(fake.timers[laundry] == nil)
        #expect(model.timers.isEmpty)
        _ = book
    }

    @Test func homeWakeTimeOpensBedtimeInsteadOfAnAbsentAlarmRow() async throws {
        let (clock, _) = try await model()
        await clock.save(SleepSchedule(isOn: true))
        let wake = try #require(clock.nextAlarm)
        clock.request(tab: .timers, row: UUID())
        var opened = false
        let tile = ClockHomeTile(model: clock, size: .medium) { opened = true }
        tile.open(.alarms, row: wake.alarm.id)
        #expect(opened)
        #expect(clock.requestedTab == .alarms)
        #expect(!clock.hasRequestedRow)
        #expect(clock.takeRequestedSection() == "bedtime")
        #expect(clock.takeRequestedSection() == nil)
    }

    @Test("Bedtime's wake-up is an alarm and its reminder goes to iOS")
    func bedtime() async throws {
        let fake = FakeAlarms()
        let (model, _) = try await model(fake)
        await model.save(SleepSchedule(isOn: true))
        #expect(fake.alarms[SleepSchedule.wakeID] != nil)
        #expect(fake.bedtime?.isOn == true)
        #expect(model.nextAlarm?.alarm.id == SleepSchedule.wakeID)
        await model.save(SleepSchedule(isOn: false))
        #expect(fake.alarms[SleepSchedule.wakeID] == nil)
        #expect(fake.bedtime == nil)
    }

    @Test("Cities and the stopwatch are kept in the synced record")
    func citiesAndStopwatch() async throws {
        let (model, book) = try await model()
        await model.addCity(CityList.Choice(name: "Tokyo", region: "Asia", timeZoneID: "Asia/Tokyo"))
        await model.addCity(CityList.Choice(name: "Tokyo", region: "Asia", timeZoneID: "Asia/Tokyo"))
        await model.addCity(CityList.Choice(name: "London", region: "Europe", timeZoneID: "Europe/London"))
        // By their time until the person makes an order, which then stays.
        #expect(model.listedCities.map(\.name) == ["London", "Tokyo"])
        await model.moveCities(from: [1], to: 0)
        #expect(model.listedCities.map(\.name) == ["Tokyo", "London"])
        await model.startStopwatch()
        #expect(try await book.loadItems()?.stopwatch.isRunning == true)
        #expect(try await book.loadItems()?.listedCities(home: .gmt, at: friday).map(\.name) == ["Tokyo", "London"])
        await model.removeCity(model.listedCities[0].id)
        #expect(try await book.loadItems()?.shownCities.map(\.name) == ["London"])
    }

    @Test func homeSearchFindsPausedAndRunningTimersOnly() {
        let paused = RunningTimer(label: "Green tea", seconds: 90, startedAt: nil)
        let running = RunningTimer(label: "Black tea", seconds: 180, startedAt: .now)
        let finished = RunningTimer(label: "Mint tea", seconds: 60, startedAt: .distantPast)
        let device = ClockDevice(timers: [paused, running, finished])
        let hits = ClockSearch.hits(terms: ["tea"], items: ClockItems(), device: device)
        #expect(hits.map(\.itemID) == ["timer:\(paused.id.uuidString)", "timer:\(running.id.uuidString)"])
    }

    @Test("The module finds cities and alarms, and offers cities as places")
    func module() async throws {
        let (model, book) = try await model()
        await model.addCity(CityList.Choice(name: "Phoenix", region: "America", timeZoneID: "America/Phoenix"))
        await model.save(ClockAlarm(hour: 5, minute: 45, label: "Flight to Phoenix"))
        let module = ClockModule(book: book) { draft in try await model.make(draft) }
        let hits = try await module.search("phoenix")
        #expect(hits.map(\.title) == ["Phoenix", "Flight to Phoenix"])
        let places = await module.places()
        #expect(places.map(\.timeZoneID) == ["America/Phoenix"])
        let registry = try ModuleRegistry(handlers: [module])
        #expect(registry.alarmMaker != nil)
        #expect(await registry.places(except: .calendar).count == 1)
    }

    @Test("Tones are drawn on the device as WAV files")
    func tones() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sounds = ClockSounds(folder: folder)
        let name = try #require(sounds.file(for: .tone(.chime), own: []))
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        #expect(data.prefix(4) == Data("RIFF".utf8))
        #expect(Double(data.count) / (ClockSounds.rate * 2) < ClockSounds.longest)
        #expect(sounds.file(for: .standard, own: []) == nil)
        #expect(sounds.file(for: .own(UUID()), own: []) == nil)
    }
}


extension ClockModelTests {
    @Test func coldClockRequestUsesTypedIDsEvenWhenRowsShareNames() async throws {
        let book = ClockBook(store: MemoryBlobs(), rootKey: try .generate())
        let first = ClockAlarm(hour: 7, minute: 0, label: "Portland")
        let second = ClockAlarm(hour: 9, minute: 0, label: "Portland")
        let city = WorldCity(name: "Portland", timeZoneID: "America/Los_Angeles", order: 0, updatedAt: friday)
        let otherCity = WorldCity(name: "Portland", timeZoneID: "America/New_York", order: 1, updatedAt: friday)
        _ = try await book.save(ClockItems(cities: [city, otherCity]))
        try await book.save(ClockDevice(alarms: [first, second]))
        let clock = ClockModel(book: book, scheduler: FakeAlarms())
        clock.requestRow("alarm:\(second.id)")
        #expect(clock.takeRequestedRow() == nil && clock.requestedRow != nil)
        await clock.load()
        let alarm = clock.takeRequestedRow()
        #expect(alarm?.tab == .alarms && alarm?.row == second.id)
        clock.requestRow("city:\(otherCity.id)")
        let chosenCity = clock.takeRequestedRow()
        #expect(chosenCity?.tab == .world && chosenCity?.row == otherCity.id)
        clock.requestRow("city:\(second.id)")
        #expect(clock.takeRequestedRow() == nil)
        await clock.deleteAlarm(second.id)
        clock.requestRow("alarm:\(second.id)")
        #expect(clock.takeRequestedRow() == nil && clock.notice != nil)
    }

    @Test func ringPayloadFindsTheJustFinishedTimerAfterRelaunch() async throws {
        let time = TestClock(friday)
        let (clock, book) = try await model(at: time)
        await clock.startTimer(seconds: 60, label: "Tea")
        let timer = try #require(clock.timers.first)
        let target = NotificationAlarms.target(kind: "timer", id: timer.id, owner: "account-a")
        let content = NotificationAlarms.request("tea", title: "Tea", body: "Your timer is done.", sound: nil, target: target, trigger: nil).content
        #expect(NotificationTarget(userInfo: content.userInfo) == target)
        #expect(content.categoryIdentifier == PlannedAlert.category(for: []))
        clock.requestRow(target.kind + ":" + target.item)
        #expect(clock.takeRequestedRow()?.row == timer.id)
        time.date = friday.addingTimeInterval(61)
        let relaunched = ClockModel(book: book, scheduler: FakeAlarms(), now: { time.date })
        relaunched.requestRow(target.kind + ":" + target.item)
        await relaunched.load()
        #expect(relaunched.takeRequestedRow()?.row == timer.id)
        #expect(relaunched.timers.isEmpty)
        #expect(relaunched.recentlyFinishedTimer(timer.id, at: time.date) == timer)

        time.date = friday.addingTimeInterval(361)
        relaunched.requestRow(target.kind + ":" + target.item)
        #expect(relaunched.takeRequestedRow() == nil && relaunched.notice?.contains("ended") == true)
        await relaunched.dropFinishedTimers()
        #expect(try await book.loadDevice()?.timers.isEmpty == true)

        let alarm = NotificationAlarms.target(kind: "alarm", id: UUID(), owner: "account-a")
        #expect(alarm.module == .clock && alarm.kind == "alarm")
    }

    @Test func alarmSourceReportsAvailabilityOpensAndDeletesIndependently() async throws {
        let time = TestClock(friday)
        let (clock, _) = try await model(at: time)
        let taskSource = TaskSource(module: .tasks, itemID: UUID().uuidString, title: "Pack chalk")
        let calendarSource = TaskSource(module: .calendar, itemID: "own-\(UUID().uuidString.lowercased())-1795185600", title: "Quarterly budget check")
        #expect(taskSource.sourceModuleName == "Tasks" && taskSource.sourceNoun == "task")
        #expect(calendarSource.sourceModuleName == "Calendar" && calendarSource.sourceNoun == "event")

        var missingIDs = Set<String>()
        var opened: [TaskSource] = []
        clock.sourceAvailability = { source in
            missingIDs.contains(source.itemID) ? .missing : .available
        }
        clock.onOpenSource = { source in
            if missingIDs.contains(source.itemID) { return .missing }
            opened.append(source)
            return .available
        }

        _ = try await clock.make(AlarmDraft(label: "Pack chalk", fireDate: friday.addingTimeInterval(3600), source: taskSource))
        let alarm = try #require(clock.alarms.first)
        #expect(clock.availability(of: taskSource) == .available)
        #expect(await clock.openSource(taskSource) == .available)
        #expect(opened == [taskSource])

        missingIDs.insert(taskSource.itemID)
        #expect(clock.availability(of: taskSource) == .missing)
        #expect(await clock.openSource(taskSource) == .missing)

        await clock.deleteAlarm(alarm.id)
        #expect(clock.alarms.isEmpty)
        #expect(opened == [taskSource])
    }

    @Test("Home tile links request both tab and exact row destination")
    func homeTileRequestsTabAndRow() async throws {
        let (clock, _) = try await model(at: TestClock(friday))
        let timerID = UUID()
        let alarmID = UUID()
        let cityID = UUID()

        clock.request(tab: .timers, row: timerID)
        #expect(clock.requestedTab == .timers)
        #expect(clock.requestedRow?.tab == .timers)
        #expect(clock.requestedRow?.row == timerID)

        clock.request(tab: .alarms, row: alarmID)
        #expect(clock.requestedTab == .alarms)
        #expect(clock.requestedRow?.tab == .alarms)
        #expect(clock.requestedRow?.row == alarmID)

        clock.request(tab: .world, row: cityID)
        #expect(clock.requestedTab == .world)
        #expect(clock.requestedRow?.tab == .world)
        #expect(clock.requestedRow?.row == cityID)
    }

    #if DEBUG
    @Test("Debug sample clock shows 6:30 alarm tomorrow and London 4:41 PM")
    func debugSampleClockTime() async throws {
        let (clock, _) = try await model()
        clock.applyDebugSample()
        let next = try #require(clock.nextAlarm)
        #expect(HomeTime.compact(next.date, in: clock.calendar) == "6:30")
        let tile = ClockHomeTile(model: clock, size: .medium)
        #expect(tile.alarmLabel(next.date, from: clock.now) == "Alarm tomorrow")
        let city = try #require(clock.items.shownCities.first)
        let parts = cityTime(city, at: clock.now, calendar: clock.calendar)
        #expect(city.name == "London")
        #expect(parts.time == "4:41")
        #expect(parts.suffix.uppercased() == "PM")
    }
    #endif
}


#if canImport(AlarmKit) && os(iOS) && !targetEnvironment(macCatalyst)
extension ClockModelTests {
    @Test func alarmKitUsesOpenOnlyWhenSnoozeIsOff() {
        guard #available(iOS 26, *) else { return }
        let scheduler = AlarmKitAlarms(owner: "account-a")
        var alarm = ClockAlarm(hour: 7, minute: 0, label: "Morning")
        #expect(scheduler.alarmOpenIntent(for: alarm) == nil)
        alarm.snoozes = false
        let intent = scheduler.alarmOpenIntent(for: alarm)
        #expect(intent?.destination == NotificationAlarms.target(kind: "alarm", id: alarm.id, owner: "account-a"))
        #expect(OpenClockRing(kind: "stopwatch", id: alarm.id, owner: "account-a").destination == nil)
    }
}
#endif
