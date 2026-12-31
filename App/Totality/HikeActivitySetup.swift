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
    private static weak var hiking: HikingModel?
    private static var watch: Task<Void, Never>?
    /// No good fix for this long reads as GPS lost.
    static let lostAfter: TimeInterval = 30

    static func wire(_ hiking: HikingModel) {
        self.hiking = hiking
        ToggleHikePauseIntent.toggle = { [weak hiking] in
            guard let hiking, let recording = hiking.recording else { return }
            if recording.track.isPaused { hiking.resume() } else { hiking.pause() }
        }
        // A card left by an earlier run, after a crash, has no recording behind it.
        if hiking.recording == nil { endLeftovers() }
    }

    static func gpsLost(_ track: TrackBuilder, locationOff: Bool, now: Date) -> Bool {
        guard !track.isPaused else { return false }
        if locationOff { return true }
        guard let at = track.lastFixAt else { return false }
        return now.timeIntervalSince(at) > lostAfter
    }

    static func follow(_ hiking: HikingModel?) {
        guard let hiking, let recording = hiking.recording else {
            end()
            return
        }
        let track = recording.track
        let now = Date()
        let state = HikeActivityAttributes.ContentState(
            distance: hiking.units.distance(track.metres),
            runningSince: track.isPaused ? nil : now.addingTimeInterval(-track.movingSeconds),
            pausedSeconds: track.movingSeconds,
            isPaused: track.isPaused,
            gpsLost: gpsLost(track, locationOff: hiking.locationAccess == .denied, now: now),
            saveProblem: hiking.saveWarning
        )
        // GPS fixes come every second or so; the card changes only when what it shows does.
        if let last, last.distance == state.distance, last.isPaused == state.isPaused, last.gpsLost == state.gpsLost, last.saveProblem == state.saveProblem { return }
        last = state
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity {
            // Activity isn't marked Sendable; ActivityKit's own calls are safe from any thread.
            nonisolated(unsafe) let running = activity
            Task { await running.update(content) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            endLeftovers()
            activity = try? Activity.request(attributes: HikeActivityAttributes(title: recording.title), content: content)
            startWatching()
        }
    }

    /// With no new fixes nothing else changes, so a slow check notices when GPS goes quiet.
    private static func startWatching() {
        watch?.cancel()
        watch = Task { @MainActor in
            while !Task.isCancelled, activity != nil {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                follow(hiking)
            }
        }
    }

    private static func endLeftovers() {
        for leftover in Activity<HikeActivityAttributes>.activities where leftover.id != activity?.id {
            nonisolated(unsafe) let old = leftover
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    static func end() {
        last = nil
        watch?.cancel()
        watch = nil
        guard let activity else { return }
        nonisolated(unsafe) let current = activity
        Self.activity = nil
        Task { await current.end(nil, dismissalPolicy: .immediate) }
    }
}
#endif
