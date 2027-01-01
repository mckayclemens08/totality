import Foundation
import Testing
@testable import TotalityClock

@Suite("ClockHomeCopy")
struct ClockHomeCopyTests {
    @Test("Saved Clock timer copy preserves end date and label without redirecting to an alarm row")
    func timerRoundTrip() throws {
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        let copy = ClockHomeCopy(
            value: "04:59",
            primaryLabel: "Tea",
            secondaryLabel: nil,
            timerEndDate: end,
            timerLabel: "Tea"
        )
        let decoded = try JSONDecoder().decode(ClockHomeCopy.self, from: JSONEncoder().encode(copy))
        #expect(decoded.timerEndDate == end)
        #expect(decoded.timerLabel == "Tea")
        #expect(decoded.targetRow == nil)
        #expect(decoded.targetTab == nil)
    }
}
