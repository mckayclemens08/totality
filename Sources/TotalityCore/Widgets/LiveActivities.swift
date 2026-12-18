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

        public init(distance: String, runningSince: Date?, pausedSeconds: TimeInterval, isPaused: Bool, gpsLost: Bool) {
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

#if canImport(AlarmKit)
/// Nothing extra rides along with a Clock alarm or timer: its label is in the presentation, and everything
/// else stays in the Clock's sealed record. Shared so the widget extension can draw the timer's countdown.
@available(iOS 26, *)
public struct ClockAlarmMetadata: AlarmMetadata {
    public init() {}
}
#endif
#endif
