import Testing
@testable import TotalityHealth

@MainActor @Suite struct HealthLooksTests {
    @Test("Weekly bars start where weeks look different, and at zero when there's nothing to compare")
    func base() {
        #expect(HealthModel.chartBase([0, 0, 900]) == 0)
        let base = HealthModel.chartBase([0, 10_000, 11_000, 12_000])
        #expect(base > 0 && base < 10_000)
        #expect(HealthModel.chartBase([100, 12_000]) == 0)
    }
}
