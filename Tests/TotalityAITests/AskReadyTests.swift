import Foundation
import Testing
@testable import TotalityAI

private final class Loads: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    var count: Int { lock.withLock { total } }
    func add() -> Int { lock.withLock { total += 1; return total } }
}

@Suite("Ask gets ready")
struct AskReadyTests {
    @Test func openingTwiceLoadsOnceAndADropForgets() async throws {
        let loads = Loads(), once = LoadOnce<String, Int>()
        let load: @Sendable () async throws -> Int = {
            let number = loads.add()
            try await Task.sleep(for: .milliseconds(50))
            return number
        }
        async let first = once.value(for: "a", load: load)
        async let second = once.value(for: "a", load: load)
        #expect(try await [first, second] == [1, 1])
        await once.drop()
        #expect(try await once.value(for: "a", load: load) == 2)

        let dropped = Task { try await once.value(for: "b", load: load) }
        while loads.count < 3 { await Task.yield() }
        await once.drop()
        await #expect(throws: CancellationError.self) { _ = try await dropped.value }
        #expect(try await once.value(for: "b", load: load) == 4)
    }

    @Test func aFailedLoadIsTriedAgain() async throws {
        let once = LoadOnce<String, Int>()
        await #expect(throws: LlamaError.self) { _ = try await once.value(for: "a") { throw LlamaError.loadFailed } }
        #expect(try await once.value(for: "a") { 7 } == 7)
    }

    @Test func aPhoneShortOnAnythingWaitsForTheQuestion() {
        #expect(AskPhone().mayLoadEarly(modelBytes: 1_000_000_000))
        #expect(!AskPhone(lowPower: true).mayLoadEarly(modelBytes: 0))
        #expect(!AskPhone(hot: true).mayLoadEarly(modelBytes: 0))
        #expect(!AskPhone(freeBytes: 1_200_000_000).mayLoadEarly(modelBytes: 1_000_000_000))
        #expect(AskPhone(freeBytes: 2_000_000_000).mayLoadEarly(modelBytes: 1_000_000_000))
    }
}

/// Stands in for a context's memory.
private struct FakeMemory {
    var tokens: [Int] = []
    var standing: [Int] = []

    /// One question, then the cut back.
    mutating func ask(_ instructions: [Int], _ words: [Int]) -> (seen: [Int], reused: Int?) {
        let prompt = instructions + words
        let now = AskPromptFeed.standing(prompt: prompt, envelope: instructions + [99])
        var memory = tokens
        let reused = AskPromptFeed.feed(prompt: prompt, standing: now, kept: standing,
                                        cut: { memory.removeLast(memory.count - $0); return true },
                                        decode: { memory += $0 })
        let seen = memory
        tokens = Array(memory.prefix(now.count))
        standing = now
        return (seen, reused)
    }
}

extension AskReadyTests {
    @Test func theNextQuestionKnowsNothingOfTheLast() {
        var memory = FakeMemory()
        #expect(memory.ask([1, 2, 3], [41, 42]).seen == [1, 2, 3, 41, 42])
        #expect(memory.tokens == [1, 2, 3])
        let second = memory.ask([1, 2, 3], [51])
        #expect(second.seen == [1, 2, 3, 51])
        #expect(second.reused == 3)
        // Other instructions, such as a new minute in them: only the shared start stays.
        let third = memory.ask([1, 7, 3], [61])
        #expect(third.seen == [1, 7, 3, 61])
        #expect(third.reused == 1)
        #expect(memory.tokens == [1, 7, 3])
        // One token is always left to decode.
        #expect(AskPromptFeed.standing(prompt: [1, 2], envelope: [1, 2, 3]) == [1])
    }

    @Test func forgettingCoversTheContextInUse() {
        let kept = KeptContexts<String>()
        let epoch = kept.epoch
        kept.put("plan", plan: true, since: epoch, limit: 2)
        kept.put("answer", plan: false, since: epoch, limit: 2)
        #expect(kept.take(plan: true) == "plan")
        #expect(kept.take(plan: true) == nil)
        kept.invalidate()
        kept.removeAll()
        kept.put("plan", plan: true, since: epoch, limit: 2)
        #expect(kept.take(plan: true) == nil)
        #expect(kept.take(plan: false) == nil)
        kept.put("plan", plan: true, since: kept.epoch, limit: 1)
        kept.put("answer", plan: false, since: kept.epoch, limit: 1)
        #expect(kept.take(plan: true) == nil)
        #expect(kept.take(plan: false) == "answer")
        kept.put("answer", plan: false, since: kept.epoch, limit: 0)
        #expect(kept.take(plan: false) == nil)
        #expect(AskPhone(lowPower: true).contextsToKeep == 0)
        #expect(AskPhone(freeBytes: 700_000_000).contextsToKeep == 1)
    }

    @MainActor @Test func onlyAChangeOfReachForgets() {
        var changed = AIAccessGrant.emptyGrants
        let old = changed
        changed[.tasks]?.lastUsed = Date()
        #expect(!AIModel.reaches(old, changed))
        changed[.tasks]?.setMode(.read)
        #expect(AIModel.reaches(old, changed))
    }
}
