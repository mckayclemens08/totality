import Foundation
import Testing
import TotalityCore
@testable import TotalityClock

@Suite("Stage 1 clock alerts")
struct Stage1AlertsTests {
    @Test("ClockModel accepts bedtime and focus alert destinations (alerts-check cause 10)")
    @MainActor
    func clockAcceptsNonRowTargets() throws {
        let book = ClockBook(store: MemoryBlobs(), rootKey: try ContentRootKey.generate())
        let model = ClockModel(book: book, scheduler: FakeAlarms())
        model.requestRow("bedtime:now")
        #expect(model.takeRequestedSection() == "bedtime")
        model.requestRow("focus:session")
        #expect(model.takeRequestedSection() == "focus")
    }
}
