import Foundation
import Observation
#if canImport(MediaPlayer)
import MediaPlayer
#endif

/// Honest origin badge for audio currently controlled by the shared transport.
public enum AudioSourceBadge: String, Codable, Sendable, Equatable {
    case uploaded = "End-to-end encrypted"
    case openSubsonic = "Direct to your server"
    case appleMusic = "Streamed via Apple Music"
    case spotify = "Controlled via Spotify"
    case youTubeMusic = "Streamed via YouTube"
    case readerListen = "On-device voice"
}

/// Snapshot of whichever module currently holds audio focus (`Reader` Listen or `Music`).
public struct NowPlayingSummary: Sendable, Equatable {
    public let module: ModuleID
    public let title: String
    public let subtitle: String
    public let badge: AudioSourceBadge
    public let isPlaying: Bool
    public let progress: Double
    public let itemID: UUID?
    /// A source outside the module that owns playback.
    public let source: ContentRef?
    public let canSkipForward: Bool
    public let canSkipBackward: Bool
    /// False when the audio's own engine drives the Lock Screen (Spotify's web player does), so the
    /// app's remote commands stay out of the way and a lock-screen tap never acts twice.
    public let handlesSystemControls: Bool

    public init(
        module: ModuleID,
        title: String,
        subtitle: String = "",
        badge: AudioSourceBadge,
        isPlaying: Bool,
        progress: Double = 0,
        itemID: UUID? = nil,
        source: ContentRef? = nil,
        canSkipForward: Bool = false,
        canSkipBackward: Bool = false,
        handlesSystemControls: Bool = true
    ) {
        self.module = module
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.isPlaying = isPlaying
        self.progress = progress
        self.itemID = itemID
        self.source = source
        self.canSkipForward = canSkipForward
        self.canSkipBackward = canSkipBackward
        self.handlesSystemControls = handlesSystemControls
    }
}

/// Routes app and system playback controls to the module that currently owns audio focus.
@MainActor
@Observable
public final class AudioTransportCoordinator {
    public enum Action: Hashable, Sendable {
        case togglePlayPause, skipForward, skipBackward, stop
    }

    public private(set) var activeModule: ModuleID?
    public private(set) var summary: NowPlayingSummary?
    @ObservationIgnored private var pauseHandlers: [ModuleID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var actions: [ModuleID: [Action: @MainActor () -> Void]] = [:]

    public init() {}

    public func registerPauseHandler(for module: ModuleID, pause: @escaping @MainActor () -> Void) {
        pauseHandlers[module] = pause
    }

    public func register(_ action: Action, for module: ModuleID, handler: @escaping @MainActor () -> Void) {
        actions[module, default: [:]][action] = handler
    }

    public func claimFocus(for module: ModuleID, summary: NowPlayingSummary? = nil) {
        if activeModule != module {
            let previous = activeModule
            activeModule = module
            self.summary = nil
            if let previous { pauseHandlers[previous]?() }
            #if canImport(MediaPlayer)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            #endif
        }
        if let summary, summary.module == module {
            self.summary = summary
        }
        #if canImport(MediaPlayer)
        Self.installRemoteCommands()
        Self.remoteOwner = self
        syncRemoteCommands()
        #endif
    }

    public func updateSummary(_ summary: NowPlayingSummary) {
        guard activeModule == summary.module else { return }
        #if canImport(MediaPlayer)
        let commandsChanged = self.summary?.isPlaying != summary.isPlaying
            || self.summary?.canSkipForward != summary.canSkipForward
            || self.summary?.canSkipBackward != summary.canSkipBackward
            || self.summary?.handlesSystemControls != summary.handlesSystemControls
        #endif
        self.summary = summary
        #if canImport(MediaPlayer)
        if commandsChanged { syncRemoteCommands() }
        #endif
    }

    public func releaseFocus(for module: ModuleID) {
        guard activeModule == module else { return }
        activeModule = nil
        summary = nil
        #if canImport(MediaPlayer)
        if Self.remoteOwner === self {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            syncRemoteCommands()
            Self.remoteOwner = nil
        }
        #endif
    }

    public func canPerform(_ action: Action) -> Bool {
        guard let summary, actions[summary.module]?[action] != nil else { return false }
        switch action {
        case .skipForward: return summary.canSkipForward
        case .skipBackward: return summary.canSkipBackward
        case .togglePlayPause, .stop: return true
        }
    }

    public func perform(_ action: Action) {
        guard canPerform(action), let activeModule else { return }
        actions[activeModule]?[action]?()
    }

    /// The app chooses how to navigate to the active module or its item.
    public func openActiveItem(using open: (NowPlayingSummary) -> Void) {
        if let summary { open(summary) }
    }

    #if canImport(MediaPlayer)
    private static weak var remoteOwner: AudioTransportCoordinator?
    private static var remoteCommandsInstalled = false

    private static func installRemoteCommands() {
        guard !remoteCommandsInstalled else { return }
        remoteCommandsInstalled = true
        let commands = MPRemoteCommandCenter.shared()
        bind(commands.playCommand, to: .togglePlayPause, whilePlaying: false)
        bind(commands.pauseCommand, to: .togglePlayPause, whilePlaying: true)
        bind(commands.togglePlayPauseCommand, to: .togglePlayPause)
        bind(commands.nextTrackCommand, to: .skipForward)
        bind(commands.previousTrackCommand, to: .skipBackward)
        bind(commands.stopCommand, to: .stop)
    }

    private static func bind(_ command: MPRemoteCommand, to action: Action, whilePlaying: Bool? = nil) {
        _ = command.addTarget { @Sendable _ in
            Task { @MainActor in
                guard let owner = Self.remoteOwner, let summary = owner.summary,
                      summary.handlesSystemControls else { return }
                if let whilePlaying, summary.isPlaying != whilePlaying { return }
                owner.perform(action)
            }
            return .success
        }
    }

    private func syncRemoteCommands() {
        guard Self.remoteOwner === self else { return }
        let commands = MPRemoteCommandCenter.shared()
        // Leave the Lock Screen to the audio's own engine when it drives it.
        if summary?.handlesSystemControls == false { return }
        let canToggle = canPerform(.togglePlayPause)
        commands.playCommand.isEnabled = canToggle && summary?.isPlaying == false
        commands.pauseCommand.isEnabled = canToggle && summary?.isPlaying == true
        commands.togglePlayPauseCommand.isEnabled = canToggle
        commands.nextTrackCommand.isEnabled = canPerform(.skipForward)
        commands.previousTrackCommand.isEnabled = canPerform(.skipBackward)
        commands.stopCommand.isEnabled = canPerform(.stop)
    }
    #endif
}
