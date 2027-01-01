import Testing
@testable import TotalityHiking

@Suite struct HikingLooksTests {
    @Test("A trail at the doorstep is Nearby, never 0.0 mi away")
    func nearby() {
        let units = HikeUnits(metric: false)
        #expect(units.away(0) == "Nearby" && units.away(160) == "Nearby")
        #expect(units.away(1609.344) == "1.0 mi away")
    }

    @Test("Big times are hours and minutes, with the unit in the label")
    func times() {
        #expect(HikeUnits.hoursMinutes(10_800) == "3:00")
        #expect(HikeUnits.hoursMinutes(23_580) == "6:33")
        #expect(HikeUnits.hoursMinutes(2_520) == "0:42")
    }
}
