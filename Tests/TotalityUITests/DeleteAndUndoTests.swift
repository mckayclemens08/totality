import Foundation
import Testing
@testable import TotalityUI

struct DeleteAndUndoTests {
    @Test func theCountdownNeverReachesZeroWhileUndoStillWorks() {
        let now = Date(timeIntervalSince1970: 0)
        #expect(UndoBar.secondsLeft(until: now.addingTimeInterval(5), now: now) == 5)
        #expect(UndoBar.secondsLeft(until: now.addingTimeInterval(4.2), now: now) == 5)
        #expect(UndoBar.secondsLeft(until: now, now: now) == 1)
    }
}
