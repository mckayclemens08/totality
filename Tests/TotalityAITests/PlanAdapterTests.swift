import Testing
@testable import TotalityAI

struct PlanAdapterTests {
    @Test func bundledAdapterMatchesItsPinnedHash() {
        #expect(PlanAdapter.verifiedURL != nil)
    }
}
