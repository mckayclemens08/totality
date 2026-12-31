#if canImport(ActivityKit) && os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import AppIntents
import Foundation
#if canImport(AlarmKit)
import AlarmKit
#endif

/// The Lock Screen and Dynamic Island card while a hike records (mockup screen 19).
public struct HikeActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        /// Already in the person's units, like "3.4 mi".
        public var distance: String
        /// When the moving time would have started, had there been no pauses, so the clock runs on its own.
        public var runningSince: Date?
        /// The moving time while paused.
        public var pausedSeconds: TimeInterval
        public var isPaused: Bool
        public var gpsLost: Bool
        /// Why the hike isn't being saved, when it isn't.
        public var saveProblem: String?

        public init(distance: String, runningSince: Date?, pausedSeconds: TimeInterval, isPaused: Bool, gpsLost: Bool,
                    saveProblem: String? = nil) {
            self.saveProblem = saveProblem
            self.distance = distance
            self.runningSince = runningSince
            self.pausedSeconds = pausedSeconds
            self.isPaused = isPaused
            self.gpsLost = gpsLost
        }
    }

    public var title: String

    public init(title: String) { self.title = title }
}

/// Pause and Resume on the hike card. It runs in the app, which owns the recording.
public struct ToggleHikePauseIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Pause or resume hike"
    public static let isDiscoverable = false

    /// Set by the app at launch.
    @MainActor public static var toggle: (() -> Void)?

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        Self.toggle?()
        return .result()
    }
}

/// The Lock Screen and Dynamic Island card for a Focus round. It holds only times and the round's
/// number, so nothing private shows.
public struct FocusActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var isBreak: Bool
        public var number: Int
        public var rounds: Int
        /// When what's running now ends. Nil while paused.
        public var endsAt: Date?
        /// When the break after a focus session ends, so the card can go on to it with the app closed.
        public var breakEndsAt: Date?
        public var pausedSeconds: TimeInterval

        public init(isBreak: Bool, number: Int, rounds: Int, endsAt: Date?, breakEndsAt: Date?, pausedSeconds: TimeInterval) {
            self.isBreak = isBreak
            self.number = number
            self.rounds = rounds
            self.endsAt = endsAt
            self.breakEndsAt = breakEndsAt
            self.pausedSeconds = pausedSeconds
        }
    }

    /// The account the round's alerts open for.
    public var owner: String?

    public init(owner: String?) { self.owner = owner }
}

/// Pause, Resume and Stop on the Focus card. It runs in the app.
public struct FocusControlIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Pause or stop Focus"
    public static let isDiscoverable = false

    /// Set by the app at launch.
    @MainActor public static var handler: ((_ stops: Bool, _ owner: String?) async -> Void)?

    @Parameter(title: "Stop") public var stops: Bool
    @Parameter(title: "Account ID") public var owner: String?

    public init() {}

    public init(stops: Bool, owner: String?) {
        self.stops = stops
        self.owner = owner
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        await Self.handler?(stops, owner)
        return .result()
    }
}

#if canImport(AlarmKit)
/// Nothing extra rides along with a Clock alarm or timer: its label is in the presentation, and everything
/// else stays in the Clock's sealed record. Shared so the widget extension can draw the timer's countdown.
@available(iOS 26, *)
public struct ClockAlarmMetadata: AlarmMetadata {
    public init() {}
}
#endif
#endif
