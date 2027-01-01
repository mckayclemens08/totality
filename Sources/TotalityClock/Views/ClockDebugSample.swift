#if DEBUG
import Foundation
import TotalityUI
import TotalityCore

extension ClockModel {
    /// Seeds the approved mockup's sample Clock in memory only. `page` is the screen to open: `alarm`,
    /// `unsaved`, `preset`, `bed` or `stopwatch`.
    public func applyDebugSample(at page: String? = nil) {
        isSample = true
        sampleBanner = nil
        var home = Calendar(identifier: .gregorian)
        home.timeZone = calendar.timeZone
        homeSampleDate = TimeZone(identifier: "Europe/London").flatMap { london in
            var there = Calendar(identifier: .gregorian)
            there.timeZone = london
            return there.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 16, minute: 41))
        }
        let stamp = now
        func id(_ number: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", number)) ?? UUID() }
        let hike = ClockAlarm(
            id: id(901), hour: 6, minute: 30, label: "Dawn hike", weekdays: [7],
            source: TaskSource(module: .calendar, itemID: "sample-hike", title: "Dawn hike")
        )
        let weekdays = ClockAlarm(id: id(903), hour: 7, minute: 15, weekdays: [2, 3, 4, 5, 6], isOn: false)
        let tea = RunningTimer(id: id(904), label: "", seconds: 600, startedAt: stamp, banked: 322)
        device = ClockDevice(
            alarms: [hike, weekdays],
            sleep: SleepSchedule(remindMinutes: 30, isOn: true),
            timers: [tea]
        )
        func city(_ number: Int, _ name: String, _ zone: String, _ order: Double) -> WorldCity {
            WorldCity(id: id(number), name: name, timeZoneID: zone, order: order, updatedAt: stamp)
        }
        items = ClockItems(
            cities: [
                city(902, "London", "Europe/London", 1),
                city(905, "Salt Lake City", "America/Denver", 2),
                city(906, "Tokyo", "Asia/Tokyo", 3),
            ],
            presets: [
                TimerPreset(id: id(907), name: "Tea", seconds: 240, order: 1, updatedAt: stamp, sound: .tone(.chime)),
                TimerPreset(id: id(908), name: "Pasta", seconds: 660, order: 2, updatedAt: stamp),
            ]
        )
        if page == "stopwatch" {
            items.stopwatch = Stopwatch(startedAt: stamp, banked: 161.08, laps: [54.11, 54.87, 52.10], updatedAt: stamp)
        }
        var log = FocusLog()
        log.session = FocusSession.sample(number: 2)
        focus = log
        timersAllowed = { false }
        debugRoute = page
        phase = .ready
    }

    /// A refresh problem leaves the saved Clock visible.
    public func applyDebugState(_ state: String) {
        if let banner = DebugSavedState(module: "clock", state: state) {
            if !isSample || phase != .ready || device.alarms.isEmpty { applyDebugSample() }
            sampleBanner = banner
            return
        }
        isSample = true
        sampleBanner = nil
        device = ClockDevice()
        items = ClockItems()
        focus = FocusLog()
        phase = state == "loading" ? .loading : .ready
    }
}
#endif
