import Testing
@testable import TotalityCore

@MainActor
@Suite struct FirstContentTests {
    @Test func returningHomeNeverWaitsForNetwork() async {
        #expect(FirstContent.shouldImport(afterSignIn: true, hasCopies: false))
        #expect(!FirstContent.shouldImport(afterSignIn: true, hasCopies: true))
        #expect(!FirstContent.shouldImport(afterSignIn: false, hasCopies: false))
        var pending: [CheckedContinuation<Void, Never>] = []
        var finished = 0
        let job: @MainActor () async -> Void = {
            await withCheckedContinuation { pending.append($0) }
            finished += 1
        }
        let start = ContinuousClock.now
        await FirstContent.start([job, job, job], importing: false, cap: .seconds(5))
        #expect(ContinuousClock.now - start < .seconds(1))
        let deadline = ContinuousClock.now + .seconds(2)
        while pending.count < 3 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(pending.count == 3)
        #expect(finished == 0)
        for continuation in pending { continuation.resume() }
        while finished < 3 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(finished == 3)
    }

    @Test func waitsForEveryJob() async {
        var done: [String] = []
        await FirstContent.wait(for: [
            { try? await Task.sleep(for: .milliseconds(20)); done.append("a") },
            { done.append("b") },
        ], cap: .seconds(5))
        #expect(Set(done) == ["a", "b"])
    }

    @Test func aHangingJobIsCutOffAtTheCap() async {
        var quick = false
        let start = ContinuousClock.now
        await FirstContent.wait(for: [
            { try? await Task.sleep(for: .seconds(30)) },
            { quick = true },
        ], cap: .milliseconds(100))
        #expect(quick)
        #expect(ContinuousClock.now - start < .seconds(5), "Launch never waits past the cap")
    }

    @Test func noJobsReturnsAtOnce() async {
        await FirstContent.wait(for: [], cap: .seconds(5))
    }
}
