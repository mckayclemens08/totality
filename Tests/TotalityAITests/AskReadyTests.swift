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
