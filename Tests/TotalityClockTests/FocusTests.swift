import Foundation
import Testing
@testable import TotalityClock

@Suite struct FocusSessionTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("Pause freezes the countdown and resume uses only the time left")
    func pauseAndResume() {
        var session = FocusSession()
        #expect(session.status == .ready)
        #expect(FocusSession.remaining(session, at: start) == 25 * 60)

        FocusSession.apply(.start, to: &session, at: start)
        let pausedAt = start.addingTimeInterval(42)
        FocusSession.apply(.pause, to: &session, at: pausedAt)
        let resumedAt = pausedAt.addingTimeInterval(3600)
        #expect(session.status == .paused)
        #expect(session.endsAt == nil)
        #expect(FocusSession.remaining(session, at: resumedAt) == 24 * 60 + 18)
        let completionWhilePaused = FocusSession.advance(&session, at: resumedAt)
        #expect(completionWhilePaused == nil)

        FocusSession.apply(.resume, to: &session, at: resumedAt)
        let end = resumedAt.addingTimeInterval(24 * 60 + 18)
        #expect(session.status == .running)
        #expect(session.endsAt == end)
        let earlyCompletion = FocusSession.advance(&session, at: end.addingTimeInterval(-1))
        let completion = FocusSession.advance(&session, at: end)
        #expect(earlyCompletion == nil)
        #expect(completion == end)
        #expect(session.phase == .rest)
        #expect(FocusSession.remaining(session, at: end) == 5 * 60)
    }

    @Test("Restart resets the current countdown in both phases")
    func restart() {
        var log = FocusLog()
        FocusSession.apply(.start, to: &log.session, at: start)
        let restarted = start.addingTimeInterval(20 * 60)
        FocusSession.apply(.pause, to: &log.session, at: restarted)
        FocusSession.apply(.restart, to: &log.session, at: restarted)
        #expect(log.session.status == .running)
        #expect(log.session.number == 1)
        #expect(FocusSession.remaining(log.session, at: restarted) == 25 * 60)
        FocusLog.advance(&log, at: start.addingTimeInterval(25 * 60))
        #expect(log.completedAt.isEmpty)

        let focusEnd = restarted.addingTimeInterval(25 * 60)
        FocusLog.advance(&log, at: focusEnd)
        let breakRestarted = focusEnd.addingTimeInterval(60)
        FocusSession.apply(.restart, to: &log.session, at: breakRestarted)
        #expect(log.session.phase == .rest)
        #expect(log.session.number == 1)
        #expect(FocusSession.remaining(log.session, at: breakRestarted) == 5 * 60)
        #expect(log.completedAt == [focusEnd])
    }

    @Test("Four completed sessions wrap the round after the final break")
    func round() throws {
        var log = FocusLog()
        for number in 1...4 {
            let began = start.addingTimeInterval(TimeInterval((number - 1) * 30 * 60))
            #expect(log.session.number == number)
            #expect(log.session.status == .ready)
            FocusSession.apply(.start, to: &log.session, at: began)
            let end = try #require(log.session.endsAt)
            FocusLog.advance(&log, at: end.addingTimeInterval(60))
            #expect(log.session.phase == .rest)
            #expect(FocusSession.remaining(log.session, at: end.addingTimeInterval(60)) == 4 * 60)
            FocusLog.advance(&log, at: end.addingTimeInterval(5 * 60))
        }
        #expect(log.session == FocusSession())
        #expect(log.completedAt.count == 4)
    }

    @Test("Reopening after both deadlines records one completion at its original time")
    func catchUpAfterRelaunch() throws {
        var log = FocusLog()
        FocusSession.apply(.start, to: &log.session, at: start)
        let end = try #require(log.session.endsAt)
        let saved = try PropertyListEncoder().encode(log)
        var reopened = try PropertyListDecoder().decode(FocusLog.self, from: saved)
        let nextDay = start.addingTimeInterval(24 * 60 * 60)
        FocusLog.advance(&reopened, at: nextDay)
        FocusLog.advance(&reopened, at: nextDay)
        #expect(reopened.completedAt == [end])
        #expect(reopened.session.number == 2)
        #expect(reopened.session.status == .ready)
        #expect(reopened.session.endsAt == nil)
    }

    @Test("A pause at the deadline completes focus without pausing the new break")
    func pauseAtDeadline() throws {
        var log = FocusLog()
        let started = FocusLog.apply(.start, to: &log, at: start)
        #expect(started)
        let end = try #require(log.session.endsAt)
        let paused = FocusLog.apply(.pause, to: &log, at: end)
        #expect(!paused)
        #expect(log.completedAt == [end])
        #expect(log.session.phase == .rest)
        #expect(log.session.status == .running)
    }
}

@Suite struct FocusStatsTests {
    @Test("Totals and streak use local calendar days and the configured start of week")
    func dayAndWeekBoundaries() {
        var local = denver
        local.firstWeekday = 2
        let now = moment(2026, 3, 9, 12, in: local)
        let completed = [
            moment(2026, 3, 6, 13, in: local),
            moment(2026, 3, 7, 23, 59, in: local),
            moment(2026, 3, 8, 23, 59, in: local),
            moment(2026, 3, 9, 0, in: local),
            moment(2026, 3, 9, 11, in: local),
            moment(2026, 3, 9, 13, in: local),
        ]

        #expect(FocusStats.calculate(completedAt: completed, now: now, calendar: local)
            == FocusStats(todayMinutes: 50, streakDays: 4, weeklyPercent: 8))
    }

    @Test("A gap ends the streak; today keeps yesterday's streak until its first session")
    func streakGap() {
        let now = moment(2026, 11, 20, 14)
        let yesterday = moment(2026, 11, 19, 23)
        let beforeGap = moment(2026, 11, 17, 10)
        #expect(FocusStats.calculate(completedAt: [beforeGap, yesterday, now], now: now, calendar: denver).streakDays == 2)
        #expect(FocusStats.calculate(completedAt: [beforeGap, yesterday], now: now, calendar: denver).streakDays == 1)
        #expect(FocusStats.calculate(completedAt: [beforeGap], now: now, calendar: denver).streakDays == 0)
        #expect(FocusStats.calculate(completedAt: [], now: now, calendar: denver)
            == FocusStats(todayMinutes: 0, streakDays: 0, weeklyPercent: 0))
    }

    @Test("Weekly goal stops at 100 percent while focus time keeps accumulating")
    func cappedGoal() {
        let now = moment(2026, 11, 20, 18)
        let completed = (1...25).map { now.addingTimeInterval(TimeInterval(-$0 * 25 * 60)) }
        #expect(FocusStats.calculate(completedAt: completed, now: now, calendar: denver)
            == FocusStats(todayMinutes: 625, streakDays: 1, weeklyPercent: 100))
    }
}

@Suite struct FocusLockScreenTests {
    @Test("The card's buttons pause, resume and stop the saved round, the break too once a session has ended")
    @MainActor func buttons() throws {
        let defaults = try #require(UserDefaults(suiteName: "focus-buttons-\(UUID().uuidString)"))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(FocusControls.press(stops: false, at: start, in: defaults) == nil)
        var log = FocusLog()
        FocusSession.apply(.start, to: &log.session, at: start)
        #expect(ClockModel.saveFocus(log, in: defaults))
        let paused = FocusControls.press(stops: false, at: start.addingTimeInterval(60), in: defaults)
        #expect(paused?.status == .paused)
        let resumed = FocusControls.press(stops: false, at: start.addingTimeInterval(120), in: defaults)
        #expect(resumed?.endsAt == start.addingTimeInterval(120 + 24 * 60))
        let onBreak = FocusControls.press(stops: false, at: start.addingTimeInterval(26 * 60 + 60), in: defaults)
        #expect(onBreak?.phase == .rest)
        #expect(onBreak?.status == .paused)
        #expect(ClockModel.savedFocus(in: defaults)?.completedAt.count == 1)
        let stopped = FocusControls.press(stops: true, at: start.addingTimeInterval(30 * 60), in: defaults)
        #expect(stopped?.status == .ready)
        #expect(stopped?.phase == .focus)
    }
}
