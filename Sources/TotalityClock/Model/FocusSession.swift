import Foundation

/// A round advances through four focus sessions, each followed by a short break.
struct FocusSession: Codable, Equatable {
    enum Phase: String, Codable { case focus, rest }
    enum Status: String, Codable { case ready, running, paused }
    enum Action { case start, pause, resume, restart, stop }

    static let focusMinutes = 25
    static let breakSeconds: TimeInterval = 5 * 60
    static let roundSize = 4

    private(set) var phase: Phase = .focus
    private(set) var number = 1
    private(set) var status: Status = .ready
    private(set) var endsAt: Date?
    private var pausedSeconds: TimeInterval = 0

    private init(number: Int) { self.number = number }

    init() {}

    #if DEBUG
    /// A ready session partway through a round, for the sample screens.
    static func sample(number: Int) -> Self { Self(number: number) }
    #endif

    var duration: TimeInterval { phase == .focus ? TimeInterval(Self.focusMinutes * 60) : Self.breakSeconds }

    nonisolated static func remaining(_ session: Self, at now: Date) -> TimeInterval {
        if let end = session.endsAt { return min(session.duration, max(0, end.timeIntervalSince(now))) }
        return session.status == .paused ? session.pausedSeconds : session.duration
    }

    nonisolated static func progress(_ session: Self, at now: Date) -> Double {
        1 - remaining(session, at: now) / session.duration
    }

    nonisolated static func apply(_ action: Action, to session: inout Self, at now: Date) {
        switch action {
        case .start where session.status == .ready, .restart:
            session.endsAt = now.addingTimeInterval(session.duration)
            session.status = .running
        case .pause where session.status == .running:
            session.pausedSeconds = remaining(session, at: now)
            session.endsAt = nil
            session.status = .paused
        case .resume where session.status == .paused:
            session.endsAt = now.addingTimeInterval(session.pausedSeconds)
            session.status = .running
        case .stop:
            session = Self(number: session.number)
        default:
            break
        }
    }

    /// Use the scheduled finish for both the history and the start of the break, even after relaunch.
    nonisolated static func advance(_ session: inout Self, at now: Date) -> Date? {
        guard let end = session.endsAt, end <= now else { return nil }
        var completedFocus: Date?
        if session.phase == .focus {
            completedFocus = end
            session.phase = .rest
            session.endsAt = end.addingTimeInterval(breakSeconds)
        }
        if let end = session.endsAt, end <= now {
            session = Self(number: session.number % roundSize + 1)
        }
        return completedFocus
    }
}

struct FocusLog: Codable, Equatable {
    var session = FocusSession()
    private(set) var completedAt: [Date] = []

    init() {}

    nonisolated static func advance(_ log: inout Self, at now: Date) {
        if let completion = FocusSession.advance(&log.session, at: now) {
            log.completedAt.append(completion)
        }
        // Only the stats read this, and none looks back more than a few weeks.
        let oldest = now.addingTimeInterval(-60 * 24 * 60 * 60)
        log.completedAt.removeAll { $0 < oldest }
    }

    /// If the deadline just passed, finish that phase before accepting controls for the new one.
    nonisolated static func apply(_ action: FocusSession.Action, to log: inout Self, at now: Date) -> Bool {
        let previous = log.session
        advance(&log, at: now)
        guard log.session == previous else { return false }
        FocusSession.apply(action, to: &log.session, at: now)
        return log.session != previous
    }
}
