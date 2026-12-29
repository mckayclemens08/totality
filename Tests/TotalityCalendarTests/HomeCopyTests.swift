import Foundation
import Testing
import TotalityCore
@testable import TotalityCalendar

@Suite("Calendar HomeCopy")
struct CalendarHomeCopyTests {
    @Test("Saved Calendar copy keeps exact event detail, target, and owner without substituting event count")
    func roundTripPreservesDetailAndTarget() throws {
        let target = NotificationTarget(module: .calendar, kind: "event", item: "evt-42")
        let copy = CalendarHomeCopy(
            timeText: "10:41",
            title: "Dentist",
            detail: "In 25 minutes",
            isEmpty: false,
            target: target
        ).owned(by: "owner-1")
        let decoded = try JSONDecoder().decode(CalendarHomeCopy.self, from: JSONEncoder().encode(copy))
        #expect(decoded.timeText == "10:41")
        #expect(decoded.title == "Dentist")
        #expect(decoded.detail == "In 25 minutes")
        #expect(decoded.isEmpty == false)
        #expect(decoded.target?.module == .calendar)
        #expect(decoded.target?.item == "evt-42")
        #expect(decoded.target?.owner == "owner-1")
    }
}
