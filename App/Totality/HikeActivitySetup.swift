#if os(iOS)
import ActivityKit
import Foundation
import TotalityCore
import TotalityHiking

/// The hike card on the Lock Screen and in the Dynamic Island while a hike records. It shows distance and
/// moving time only, never the route or where you are.
@MainActor
enum HikeActivitySetup {
    private static var activity: Activity<HikeActivityAttributes>?
    private static var last: HikeActivityAttributes.ContentState?

    static func wire(_ hiking: HikingModel) {
        ToggleHikePauseIntent.toggle = { [weak hiking] in
            guard let hiking, let recording = hiking.recording else { return }
            if recording.track.isPaused { hiking.resume() } else { hiking.pause() }
        }
    }

    static func follow(_ hiking: HikingModel?) {
        guard let hiking, let recording = hiking.recording else {
            end()
            return
        }
        let track = recording.track
        let state = HikeActivityAttributes.ContentState(
            distance: hiking.units.distance(track.metres),
            runningSince: track.isPaused ? nil : Date().addingTimeInterval(-track.movingSeconds),
            pausedSeconds: track.movingSeconds,
            isPaused: track.isPaused,
            gpsLost: hiking.locationAccess == .denied || (track.lastFix == nil && !track.isPaused)
        )
        // GPS fixes come every second or so; the card changes only when what it shows does.
        if let last, last.distance == state.distance, last.isPaused == state.isPaused, last.gpsLost == state.gpsLost { return }
        last = state
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            // Activity isn't marked Sendable; ActivityKit's own calls are safe from any thread.
            nonisolated(unsafe) let running = activity
            Task { await running.update(content) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            activity = try? Activity.request(attributes: HikeActivityAttributes(title: recording.title), content: content)
        }
    }

    static func end() {
        last = nil
        guard let activity else { return }
        nonisolated(unsafe) let current = activity
        Self.activity = nil
        Task { await current.end(nil, dismissalPolicy: .immediate) }
    }
}
#endif
