import Foundation
import Testing
@testable import TotalityUI

@MainActor
struct HeldDeletionsTests {
    private final class Box {
        var account = "a"
        var deleted: [String] = []
        var works = true
    }

    private func make(_ box: Box, _ suite: String, wait: Duration = .seconds(60)) -> HeldDeletions {
        let held = HeldDeletions("test", defaults: UserDefaults(suiteName: suite)!, wait: wait, account: { box.account })
        held.delete = { id in
            if box.works { box.deleted.append(id) }
            return box.works
        }
        return held
    }

    @Test func aSecondDeletionJoinsTheFirstAndOneUndoPutsBackBoth() async {
        let box = Box(), held = make(box, "held-\(UUID())")
        held.hold("1", said: "Deleted one")
        held.hold("2", said: "Deleted two")
        #expect(held.hides("1") && held.hides("2"))
        #expect(held.message == "Deleted 2 items")
        held.undo()
        await held.finish()
        #expect(!held.hides("1") && !held.hides("2"))
        #expect(box.deleted.isEmpty)
    }

    @Test func whatWasWaitingWhenTheAppClosedIsDeletedAtNextOpen() async {
        let box = Box(), suite = "held-\(UUID())"
        make(box, suite).hold("1", said: "Deleted one")
        #expect(box.deleted.isEmpty)
        let next = make(box, suite)
        #expect(next.hides("1"))
        #expect(next.message == nil)
        await next.finishLeftOver()
        #expect(box.deleted == ["1"])
        #expect(!next.hides("1"))
    }

    @Test func anotherAccountsDeletionsAreLeftForIt() async {
        let box = Box(), held = make(box, "held-\(UUID())")
        held.hold("1", said: "Deleted one")
        box.account = "b"
        await held.finish()
        #expect(box.deleted.isEmpty)
        #expect(held.message == nil)
        box.account = "a"
        await held.finishLeftOver()
        #expect(box.deleted == ["1"])
    }

    @Test func oneThatFailsStaysHiddenAndIsTriedAgain() async {
        let box = Box(), held = make(box, "held-\(UUID())")
        box.works = false
        held.hold("1", said: "Deleted one")
        await held.finish()
        #expect(held.hides("1"))
        box.works = true
        await held.finishLeftOver()
        #expect(box.deleted == ["1"])
    }

    @Test func theTimerDeletesIt() async throws {
        let box = Box(), held = make(box, "held-\(UUID())", wait: .milliseconds(20))
        held.hold("1", said: "Deleted one")
        for _ in 0..<100 where box.deleted.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(box.deleted == ["1"])
    }
}
