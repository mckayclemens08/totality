import Foundation
import Testing
@testable import TotalityCore

@MainActor
struct ProgressJobsTests {
    private final class Clock { var now: TimeInterval = 0 }

    private func job(key: String? = nil) -> ProgressJob {
        ProgressJob(module: .photos, name: "Trip", icon: "photo", destination: "To Photos", key: key,
                    amount: .items(done: 0, total: 100))
    }

    @Test func aShortJobIsNeverShown() {
        let jobs = ProgressJobs(showsAfter: .seconds(60))
        let id = jobs.start(job())
        #expect(jobs.shown.isEmpty)
        jobs.finish(id)
        #expect(jobs.jobs.isEmpty)
        #expect(jobs.spoken == nil)
    }

    @Test func noTimeUntilTheRateHolds() {
        var estimate = TimeLeft()
        #expect(estimate.read(done: 0, at: 0) == nil)
        #expect(estimate.read(done: 0.01, at: 2) == nil)
        #expect(estimate.read(done: 0.02, at: 4) == nil)
        #expect(estimate.read(done: 0.03, at: 6) == "about 4 min")
        #expect(estimate.read(done: 0.9, at: 180) == "almost done")
    }

    @Test func aPauseHidesTheTimeAndAQuarterIsSaidOnce() {
        let clock = Clock()
        let jobs = ProgressJobs(showsAfter: .seconds(60), clock: { clock.now })
        var paused = 0
        let id = jobs.start(job(), controls: .init(pause: { paused += 1 }, resume: {}))
        jobs.due(id)
        for step in 1...4 {
            clock.now = Double(step * 2)
            jobs.report(id, .items(done: step, total: 100))
        }
        #expect(jobs.job(id)?.timeLeft != nil)
        jobs.pause(id)
        #expect(paused == 1)
        #expect(jobs.job(id)?.line == "Paused · 4 of 100")
        #expect(!jobs.saysKeepOpen)
        jobs.resume(id)
        #expect(jobs.saysKeepOpen)
        let before = jobs.spoken?.number ?? 0
        jobs.report(id, .items(done: 26, total: 100))
        jobs.report(id, .items(done: 27, total: 100))
        #expect(jobs.spoken?.number == before + 1)
    }

    @Test func theSameWorkNeverShowsTwiceAndCancelSaysWhatWent() {
        let jobs = ProgressJobs(showsAfter: .seconds(60))
        let first = jobs.start(job(key: "a"))
        jobs.due(first)
        let second = jobs.start(job(key: "a"), controls: .init(cancel: { "3 were sent." }))
        #expect(jobs.jobs.count == 1)
        #expect(jobs.shown.count == 1)
        jobs.cancel(second)
        #expect(jobs.job(second)?.line == "3 were sent.")
    }

    @Test func signingOutLeavesNothingAndLateReportsFindNothing() {
        let jobs = ProgressJobs(showsAfter: .seconds(60))
        let id = jobs.start(job())
        jobs.due(id)
        #expect(jobs.hasShown)
        jobs.clear()
        #expect(!jobs.hasShown)
        jobs.report(id, .items(done: 5, total: 100))
        jobs.set(id, .waiting)
        jobs.finish(id)
        #expect(jobs.jobs.isEmpty)
    }
}
