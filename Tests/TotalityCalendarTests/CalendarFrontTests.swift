import Foundation
import Testing
@testable import TotalityCalendar

@Suite("Calendar front")
struct CalendarFrontTests {
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)

    private func span(_ from: Double, _ to: Double) -> DateInterval {
        DateInterval(start: noon.addingTimeInterval(from * 60), end: noon.addingTimeInterval(to * 60))
    }

    @Test("Free time counts the gaps from now to the end of the last event")
    func gaps() {
        // Now, a 40 minute gap, a meeting, a 2 hour gap, dinner.
        let free = CalendarModel.freeTime(between: [span(40, 85), span(205, 295)], from: noon)
        #expect(free == TimeInterval((40 + 120) * 60))
    }

    @Test("Free time in waking hours runs past the last event, to the end of the day")
    func wakingDay() {
        // Ten hours left, with a 45 minute event and an hour one.
        let free = CalendarModel.freeTime(between: [span(40, 85), span(205, 265)], from: noon, until: noon.addingTimeInterval(600 * 60))
        #expect(free == TimeInterval((600 - 105) * 60))
        let late = CalendarModel.freeTime(between: [span(30, 90)], from: noon, until: noon.addingTimeInterval(60 * 60))
        #expect(late == TimeInterval(30 * 60))
    }

    @Test("A travel or weather row stays only while asked or with something to say")
    func rowsWithNoAnswerGo() {
        #expect(LeaveBy.showsTravel(leaving: true, asked: false, seconds: nil, access: .allowed))
        #expect(!LeaveBy.showsTravel(leaving: true, asked: true, seconds: nil, access: .allowed))
        #expect(LeaveBy.showsTravel(leaving: true, asked: true, seconds: nil, access: .ask))
        #expect(LeaveBy.showsWeather(forecastable: true, asked: false, found: false))
        #expect(!LeaveBy.showsWeather(forecastable: true, asked: true, found: false))
    }

    @Test("An event on now and overlapping events leave no double count")
    func overlaps() {
        let free = CalendarModel.freeTime(between: [span(-10, 30), span(20, 60), span(90, 120)], from: noon)
        #expect(free == TimeInterval(30 * 60))
    }

    @Test("Nothing left today has no free-time figure")
    func nothingLeft() {
        #expect(CalendarModel.freeTime(between: [span(-90, -30)], from: noon) == nil)
        #expect(CalendarModel.freeTime(between: [], from: noon) == nil)
    }

    @Test("Durations read like 3h 20m")
    func durations() {
        #expect(MonthView.duration(200 * 60) == "3h 20m")
        #expect(MonthView.duration(45 * 60) == "45m")
        #expect(MonthView.duration(120 * 60) == "2h")
    }
}
