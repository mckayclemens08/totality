import Foundation

enum EventTiming {
    /// A timed event gets a countdown during the hour before it starts.
    nonisolated static func countdown(to start: Date, from now: Date) -> String? {
        let seconds = start.timeIntervalSince(now)
        guard seconds > 0, seconds < 60 * 60 else { return nil }
        let minutes = max(Int(seconds / 60), 1)
        return "in \(minutes) min"
    }
}
