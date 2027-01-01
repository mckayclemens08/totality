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

    @Test("Returning open reveals Home after snapshot read while every module load stays suspended")
    func homeShowsWhileAllModuleLoadsStuck() async {
        var snapshotGate: CheckedContinuation<Bool, Never>?
        var moduleGates: [CheckedContinuation<Void, Never>] = []
        var revealed = false
        var importingShown = false
        var setupFlags: [Bool] = []
        var finishedLoads = 0

        let stuckLoad: @MainActor () async -> Void = {
            await withCheckedContinuation { moduleGates.append($0) }
            finishedLoads += 1
        }
        let openTask = Task { @MainActor in
            await FirstContent.open(
                afterSignIn: false,
                readSnapshot: { await withCheckedContinuation { snapshotGate = $0 } },
                isCurrent: { true },
                onImporting: { importingShown = true },
                revealHome: { revealed = true },
                makeTileJobs: { Array(repeating: stuckLoad, count: 8) },
                runAccountSetup: { startJobs in
                    setupFlags.append(startJobs)
                    if startJobs {
                        for _ in 0..<8 { Task { @MainActor in await stuckLoad() } }
                    }
                },
                cap: .seconds(10)
            )
        }

        let deadline = ContinuousClock.now + .seconds(2)
        while snapshotGate == nil && ContinuousClock.now < deadline { await Task.yield() }
        #expect(!revealed)
        snapshotGate?.resume(returning: true)
        await openTask.value
        #expect(revealed)
        #expect(!importingShown)

        while (setupFlags.isEmpty || moduleGates.count < 8) && ContinuousClock.now < deadline { await Task.yield() }
        #expect(setupFlags == [true])
        #expect(moduleGates.count == 8)
        #expect(finishedLoads == 0)

        for gate in moduleGates { gate.resume() }
        while finishedLoads < 8 && ContinuousClock.now < deadline { await Task.yield() }
        #expect(finishedLoads == 8)
    }

    @Test("First sign-in with no snapshot runs account setup and sync without starting tile jobs twice")
    func firstSignInRunsAccountSetupOnce() async {
        var events: [String] = []
        var jobRuns = 0
        await FirstContent.open(
            afterSignIn: true,
            readSnapshot: { events.append("snapshot"); return false },
            isCurrent: { true },
            onImporting: { events.append("importing") },
            revealHome: { events.append("reveal") },
            makeTileJobs: { [{ jobRuns += 1; events.append("job") }] },
            runAccountSetup: { startJobs in
                events.append("setup:\(startJobs)")
            },
            cap: .seconds(2)
        )
        #expect(jobRuns == 1)
        #expect(events == ["snapshot", "importing", "job", "reveal", "setup:false"])
    }

    @Test("Returning open waits on the returned setup task before automatic sync without delaying Home")
    func returningOpenConnectsSyncBeforeSyncNow() async {
        var revealed = false
        var syncConnected = false
        var setupTask: Task<Void, Never>?
        var connectGate: CheckedContinuation<Void, Never>?
        await FirstContent.open(
            afterSignIn: false,
            readSnapshot: { true },
            isCurrent: { true },
            onImporting: {},
            revealHome: { revealed = true },
            makeTileJobs: { [] },
            runAccountSetup: { _ in
                await withCheckedContinuation { connectGate = $0 }
                syncConnected = true
            },
            onBackgroundSetup: { setupTask = $0 },
            cap: .seconds(5)
        )
        #expect(revealed)
        #expect(setupTask != nil)
        #expect(!syncConnected)
        let deadline = ContinuousClock.now + .seconds(2)
        while connectGate == nil && ContinuousClock.now < deadline { await Task.yield() }
        connectGate?.resume()
        await setupTask?.value
        #expect(syncConnected)
    }

    @Test("Session change or sign-out on the same launch turn still ends the launch overlay")
    func sameTurnSessionChangeStillEndsLaunch() async {
        var revealed = 0
        var setupRan = false
        await FirstContent.open(
            afterSignIn: false,
            readSnapshot: { true },
            isCurrent: { false },
            isTurnCurrent: { true },
            onImporting: {},
            revealHome: { revealed += 1 },
            makeTileJobs: { [] },
            runAccountSetup: { _ in setupRan = true },
            cap: .seconds(5)
        )
        #expect(revealed == 1)
        #expect(!setupRan)
    }

    @Test("A superseded launch turn never closes the newer launch overlay")
    func supersededTurnDoesNotEndNewLaunch() async {
        var revealed = 0
        await FirstContent.open(
            afterSignIn: false,
            readSnapshot: { true },
            isCurrent: { false },
            isTurnCurrent: { false },
            onImporting: {},
            revealHome: { revealed += 1 },
            makeTileJobs: { [] },
            runAccountSetup: { _ in },
            cap: .seconds(5)
        )
        #expect(revealed == 0)
    }
}
