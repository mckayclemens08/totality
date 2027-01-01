import Foundation
import Testing
import TotalityCore
import TotalityUI
@testable import TotalityClock

@MainActor
@Suite("Clock front page")
struct ClockFrontTests {
    private func make(_ time: TestClock, blobs: MemoryBlobs = MemoryBlobs(), alarms: FakeAlarms = FakeAlarms()) async -> ClockModel {
        let key = try! ContentRootKey.generate()
        let model = ClockModel(
            book: ClockBook(store: blobs, rootKey: key), scheduler: alarms,
            sounds: ClockSounds(folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)), calendar: denver,
            defaults: UserDefaults(suiteName: UUID().uuidString)!, now: { time.date }
        )
        await model.load()
        return model
    }

    @Test("A deleted alarm comes back as it was, on or off, and is set again")
    func undo() async {
        let time = TestClock(moment(2026, 12, 25, 9))
        let ios = FakeAlarms()
        let model = await make(time, alarms: ios)
        let on = ClockAlarm(hour: 6, minute: 30, label: "Hike")
        await model.save(on)
        await model.deleteAlarm(on.id)
        #expect(model.alarms.isEmpty)
        #expect(ios.alarms[on.id] == nil)
        time.date += 2
        await model.undoDelete()
        #expect(model.alarms.map(\.label) == ["Hike"])
        #expect(model.alarms.first?.isOn == true)
        #expect(ios.alarms[on.id] != nil)
        #expect(model.deletedAlarm == nil)

        await model.setOn(on.id, false)
        await model.deleteAlarm(on.id)
        await model.undoDelete()
        #expect(model.alarms.first?.isOn == false)
        #expect(ios.alarms[on.id] == nil)
    }

    @Test("Changing the date or time moves neither a timer nor the stopwatch, and a restart trusts the clock")
    func clockChanges() async throws {
        let time = TestClock(moment(2026, 12, 25, 9))
        let steady = TestClock(Date(timeIntervalSince1970: 1_000))
        let model = await make(time)
        model.bootID = "first"
        model.uptime = { steady.date.timeIntervalSince1970 }
        await model.startTimer(seconds: 600, label: "Tea")
        await model.startStopwatch()
        // A minute passes, and someone moves the clock an hour ahead.
        steady.date += 60
        time.date += 3_660
        await model.holdToClockChanges()
        let timer = try #require(model.device.timers.first)
        #expect(timer.remaining(at: time.date) == 540)
        #expect(model.stopwatch.elapsed(at: time.date) == 60)
        // After a restart the steady clock starts over, so the wall clock stands.
        model.bootID = "second"
        steady.date = Date(timeIntervalSince1970: 5)
        time.date += 30
        await model.holdToClockChanges()
        #expect(model.device.timers.first?.remaining(at: time.date) == 510)
        #expect(model.stopwatch.elapsed(at: time.date) == 90)
    }

    @Test("A preset is changed or removed without starting a timer, and its timers ring with its sound")
    func presets() async throws {
        let time = TestClock(moment(2026, 12, 25, 9))
        let model = await make(time)
        let tea = try #require(model.items.shownPresets.first)
        await model.updatePreset(tea.id, name: "Green tea", seconds: 120, sound: .tone(.rise))
        #expect(model.timers.isEmpty)
        let saved = try #require(model.items.shownPresets.first)
        #expect(saved.name == "Green tea")
        #expect(saved.seconds == 120)
        await model.start(saved)
        #expect(model.timers.first?.sound == .tone(.rise))
    }

    @Test("A city's offset reads in whole words")
    func offsetWords() {
        let now = moment(2026, 12, 25, 9)
        #expect(ClockMath.offsetWords(of: TimeZone(identifier: "Europe/London")!, from: denver.timeZone, at: now) == "7 hours ahead")
    }

    @Test("Leaving asks only when the draft differs, days and time included")
    func edited() {
        let saved = ClockAlarm(hour: 7, minute: 0, weekdays: [2])
        #expect(!saved.isEdited(from: saved, in: denver))
        var days = saved
        days.weekdays = [2, 3]
        #expect(days.isEdited(from: saved, in: denver))
        let later = saved.retimed(to: moment(2026, 12, 25, 8), in: denver)
        #expect(later.isEdited(from: saved, in: denver))
        // Saved where the same instant read as another hour.
        let dated = ClockAlarm(hour: 6, minute: 0, date: moment(2026, 12, 26, 9))
        #expect(!dated.retimed(to: moment(2026, 12, 26, 9), in: denver).isEdited(from: dated, in: denver))
    }

    #if DEBUG
    @Test func refreshProblemsKeepTheSavedClockVisible() async {
        let model = await make(TestClock(moment(2026, 12, 25, 9)))
        model.applyDebugState("offline")
        #expect(model.phase == .ready)
        #expect(model.sampleBanner == .offline)
        #expect(model.alarms.first?.label == "Dawn hike")
        model.applyDebugState("failed")
        #expect(model.phase == .ready)
        #expect(model.sampleBanner == .failed)
        #expect(model.items.cities.count == 3)
        model.applyDebugState("empty")
        #expect(model.sampleBanner == nil)
        #expect(model.alarms.isEmpty)
    }

    @Test("The sample screens write nothing and set nothing with iOS")
    func sampleStaysInMemory() async {
        let time = TestClock(moment(2026, 12, 25, 9))
        let blobs = MemoryBlobs()
        let ios = FakeAlarms()
        let model = await make(time, blobs: blobs, alarms: ios)
        let before = blobs.everything
        model.applyDebugSample(at: "stopwatch")
        await model.save(ClockAlarm(hour: 5, minute: 0))
        await model.startTimer(seconds: 60, label: "x")
        await model.lap()
        await model.resumeStoredAlarms()
        #expect(blobs.everything == before)
        #expect(ios.alarms.isEmpty)
        #expect(ios.timers.isEmpty)
    }
    #endif
}
