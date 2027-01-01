import AVFoundation
import Foundation
import MediaPlayer
import Observation
import TotalityCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Plays uploaded audio (`AVAudioEngine` + `AVAudioPlayerNode` + `AVAudioUnitTimePitch`, including
/// FLAC/ALAC/M4A/MP3/WAV) and OpenSubsonic streams (`AVPlayer`), with Lock Screen controls and
/// shared `AudioTransportCoordinator` arbitration.
@MainActor
@Observable
public final class MusicAudioPlayer {
    public private(set) var currentTrack: MusicTrack?
    public private(set) var isPlaying = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var speed: Double = 1.0
    public private(set) var errorMessage: String?

    public static let speeds: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    @ObservationIgnored public var onTrackFinished: (@MainActor () -> Void)?
    @ObservationIgnored public weak var audioFocus: AudioTransportCoordinator? {
        didSet {
            guard oldValue !== audioFocus else { return }
            (oldValue ?? standaloneTransport).releaseFocus(for: .player)
            registerTransport()
        }
    }

    /// Lets Music handle a transport control first (for Spotify); returns true when it did.
    @ObservationIgnored public var routeAction: ((AudioTransportCoordinator.Action) -> Bool)?
    /// Called when another module takes audio focus, so Music can pause Spotify too.
    @ObservationIgnored public var onFocusLost: (() -> Void)?

    @ObservationIgnored private let standaloneTransport = AudioTransportCoordinator()
    private var transport: AudioTransportCoordinator { audioFocus ?? standaloneTransport }

    @ObservationIgnored private var engine = AVAudioEngine()
    @ObservationIgnored private var playerNode = AVAudioPlayerNode()
    @ObservationIgnored private var pitchNode = AVAudioUnitTimePitch()
    @ObservationIgnored private var audioFile: AVAudioFile?
    @ObservationIgnored private var fileSampleRate: Double = 44_100
    @ObservationIgnored private var fileTotalFrames: AVAudioFramePosition = 0
    @ObservationIgnored private var seekFrameOffset: AVAudioFramePosition = 0
    @ObservationIgnored private var generationToken = UUID()

    @ObservationIgnored private var streamPlayer: AVPlayer?
    @ObservationIgnored private var streamEndObserver: NSObjectProtocol?
    @ObservationIgnored private var cachedArtworkData: Data?
    @ObservationIgnored private var cachedNowPlayingArtwork: MPMediaItemArtwork?
    @ObservationIgnored private(set) var artworkDecode: Task<Void, Never>?
    var hasCachedNowPlayingArtwork: Bool { cachedNowPlayingArtwork != nil }
    @ObservationIgnored private var progressTask: Task<Void, Never>?
    @ObservationIgnored private var pendingStreamSeek: UUID?
    @ObservationIgnored private var listeningSample: ListeningSample?
    let listeningHistory: DeviceListeningHistory
    public private(set) var artworkData: Data?
    @ObservationIgnored private var engineConfigured = false

    @ObservationIgnored private var sessionObservers: [any NSObjectProtocol] = []

    /// A call or another app's sound, or headphones pulled out, pauses; nothing resumes by itself.
    private func watchAudioSession() {
        #if os(iOS)
        let center = NotificationCenter.default
        sessionObservers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard type == AVAudioSession.InterruptionType.began.rawValue else { return }
                MainActor.assumeIsolated { self?.pause() }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                MainActor.assumeIsolated { self?.pause() }
            },
        ]
        #endif
    }

    public init(defaults: UserDefaults = .standard) {
        listeningHistory = DeviceListeningHistory(defaults: defaults)
        registerTransport()
        watchAudioSession()
        installSeekCommand()
    }

    /// The player whose song is on the Lock Screen, for the one system-wide seek command.
    private static weak var seekOwner: MusicAudioPlayer?
    private static var seekCommandInstalled = false

    /// Dragging the Lock Screen's or Control Center's line. Only our own files and servers: the services
    /// that play themselves answer it themselves.
    private func installSeekCommand() {
        #if os(iOS)
        guard !Self.seekCommandInstalled else { return }
        Self.seekCommandInstalled = true
        _ = MPRemoteCommandCenter.shared().changePlaybackPositionCommand.addTarget { @Sendable event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            Task { @MainActor in Self.seekOwner?.seekFromSystem(to: position) }
            return .success
        }
        #endif
    }

    private func allowSystemSeek(_ allowed: Bool) {
        #if os(iOS)
        if allowed { Self.seekOwner = self }
        MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = allowed
        #endif
    }

    func seekFromSystem(to seconds: TimeInterval) {
        guard transport.activeModule == .player, currentTrack != nil,
              let ratio = Self.seekRatio(seconds, of: duration) else { return }
        seek(to: ratio)
        publishNowPlaying()
    }

    nonisolated static func seekRatio(_ seconds: TimeInterval, of duration: TimeInterval) -> Double? {
        guard duration > 0, seconds.isFinite else { return nil }
        return min(1, max(0, seconds / duration))
    }

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    #if DEBUG
    /// Shows a song as playing for sample screens. No sound, and nothing is counted.
    func showSample(_ track: MusicTrack, at time: TimeInterval) {
        currentTrack = track
        duration = track.duration
        currentTime = time
        isPlaying = true
    }
    #endif

    public func playLocalFile(url: URL, track: MusicTrack, artwork: Data?) {
        stopPlayback(clearTrack: false)
        errorMessage = nil
        currentTrack = track
        artworkData = artwork
        generationToken = UUID()
        let token = generationToken

        do {
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            let file = try AVAudioFile(forReading: url)
            audioFile = file
            fileSampleRate = file.processingFormat.sampleRate
            fileTotalFrames = file.length
            duration = fileTotalFrames > 0 && fileSampleRate > 0 ? Double(fileTotalFrames) / fileSampleRate : track.duration
            currentTime = 0
            seekFrameOffset = 0

            ensureEngineSetup()
            engine.disconnectNodeInput(playerNode)
            engine.disconnectNodeOutput(playerNode)
            engine.disconnectNodeOutput(pitchNode)
            // The speed control needs as many channels out as in. Left at the last file's, a mono file after it wouldn't start.
            engine.connect(playerNode, to: pitchNode, format: file.processingFormat)
            engine.connect(pitchNode, to: engine.mainMixerNode, format: file.processingFormat)
            pitchNode.rate = Float(speed)
            pitchNode.bypass = (speed == 1.0)

            transport.claimFocus(for: .player, summary: summary(for: track, playing: true))
            scheduleLocalSegment(fromFrame: 0, token: token)
            guard startLocalPlayback() else {
                generationToken = UUID()
                playerNode.stop()
                throw CocoaError(.fileReadUnknown)
            }
            isPlaying = true
            listeningSample = ListeningSample(position: 0)
            startProgressTicker()
            publishNowPlaying()
        } catch {
            // What the system says is a code nobody can act on.
            errorMessage = Self.couldNotPlay(track)
            audioFile = nil
            isPlaying = false
            transport.releaseFocus(for: .player)
        }
    }

    public func playStream(url: URL, track: MusicTrack, artwork: Data?) {
        stopPlayback(clearTrack: false)
        errorMessage = nil
        currentTrack = track
        artworkData = artwork
        duration = track.duration
        currentTime = 0

        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        streamPlayer = player
        let token = generationToken
        transport.claimFocus(for: .player, summary: summary(for: track, playing: true))

        streamEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generationToken == token else { return }
                self.finishCurrentTrack()
            }
        }
        player.play()
        if speed != 1.0 { player.rate = Float(speed) }
        isPlaying = true
        listeningSample = ListeningSample(position: 0)
        startProgressTicker()
        publishNowPlaying()
    }

    func setArtwork(_ artwork: Data, for trackID: UUID) {
        guard currentTrack?.id == trackID else { return }
        artworkData = artwork
        publishNowPlaying()
    }

    /// False when the song it shows couldn't be opened.
    var canResume: Bool { streamPlayer != nil || audioFile != nil }

    public func togglePause() {
        guard let track = currentTrack, streamPlayer != nil || audioFile != nil else { return }
        if isPlaying {
            pause()
        } else {
            transport.claimFocus(for: .player, summary: summary(for: track, playing: true))
            if let streamPlayer {
                streamPlayer.play()
                if speed != 1.0 { streamPlayer.rate = Float(speed) }
                isPlaying = true
            } else if audioFile != nil {
                // Playing into an engine that isn't running stops the app.
                guard startLocalPlayback() else {
                    errorMessage = currentTrack.map(Self.couldNotPlay)
                    transport.releaseFocus(for: .player)
                    return
                }
                errorMessage = nil
                isPlaying = true
            }
            checkpointListening()
            startProgressTicker()
            publishNowPlaying()
        }
    }

    public func pause() {
        guard isPlaying else { return }
        checkpointListening()
        listeningSample = nil
        if engineConfigured { playerNode.pause() }
        streamPlayer?.pause()
        isPlaying = false
        progressTask?.cancel()
        progressTask = nil
        publishNowPlaying()
    }

    public func seek(to progressRatio: Double) {
        let clamped = min(1, max(0, progressRatio))
        guard duration > 0 else { return }
        let targetSeconds = clamped * duration
        checkpointListening()
        listeningSample = nil
        if let streamPlayer {
            let cmTime = CMTime(seconds: targetSeconds, preferredTimescale: 600)
            let seek = UUID()
            pendingStreamSeek = seek
            streamPlayer.seek(to: cmTime) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.pendingStreamSeek == seek else { return }
                    self.pendingStreamSeek = nil
                    self.checkpointListening()
                }
            }
            currentTime = targetSeconds
        } else if let file = audioFile {
            let targetFrame = min(file.length, max(0, AVAudioFramePosition(targetSeconds * fileSampleRate)))
            generationToken = UUID()
            let token = generationToken
            let wasPlaying = isPlaying
            playerNode.stop()
            seekFrameOffset = targetFrame
            scheduleLocalSegment(fromFrame: targetFrame, token: token)
            if wasPlaying {
                if !startLocalPlayback() {
                    isPlaying = false
                    errorMessage = currentTrack.map(Self.couldNotPlay)
                    transport.releaseFocus(for: .player)
                }
            }
            currentTime = targetSeconds
            if isPlaying {
                listeningSample = ListeningSample(position: Double(targetFrame) / fileSampleRate)
            }
        }
        publishNowPlaying()
    }

    public func setSpeed(_ newSpeed: Double) {
        checkpointListening()
        speed = newSpeed
        if engineConfigured {
            pitchNode.rate = Float(newSpeed)
            pitchNode.bypass = (newSpeed == 1.0)
        }
        if let streamPlayer, isPlaying {
            streamPlayer.rate = Float(newSpeed)
        }
        publishNowPlaying()
    }

    public func stop() {
        stopPlayback(clearTrack: true)
    }

    private func stopPlayback(clearTrack: Bool) {
        checkpointListening()
        listeningSample = nil
        pendingStreamSeek = nil
        generationToken = UUID()
        progressTask?.cancel()
        progressTask = nil
        if engineConfigured {
            playerNode.stop()
            if engine.isRunning {
                engine.stop()
            }
        }
        audioFile = nil
        streamPlayer?.pause()
        streamPlayer = nil
        if let obs = streamEndObserver {
            NotificationCenter.default.removeObserver(obs)
            streamEndObserver = nil
        }
        isPlaying = false
        if clearTrack {
            currentTrack = nil
            artworkData = nil
            clearArtworkCache()
            currentTime = 0
            duration = 0
            transport.releaseFocus(for: .player)
        }
    }

    private static func couldNotPlay(_ track: MusicTrack) -> String { "Couldn't play \(track.title)." }

    // Focus changes can interrupt the engine. Check it immediately before starting the node.
    private func startLocalPlayback() -> Bool {
        do {
            if !engine.isRunning { try engine.start() }
            guard engine.isRunning else { return false }
            #if compiler(>=6.4)
            if #available(iOS 27, macOS 27, *) {
                try playerNode.playAudio()
                return true
            }
            #endif
            playerNode.play()
            return true
        } catch {
            return false
        }
    }

    private func ensureEngineSetup() {
        guard !engineConfigured else { return }
        engineConfigured = true
        engine.attach(playerNode)
        engine.attach(pitchNode)
        engine.connect(playerNode, to: pitchNode, format: nil)
        engine.connect(pitchNode, to: engine.mainMixerNode, format: nil)
    }

    private func scheduleLocalSegment(fromFrame: AVAudioFramePosition, token: UUID) {
        guard let file = audioFile else { return }
        let remaining = fileTotalFrames - fromFrame
        guard remaining > 0 else {
            finishCurrentTrack()
            return
        }
        let count = AVAudioFrameCount(remaining)
        playerNode.scheduleSegment(
            file,
            startingFrame: fromFrame,
            frameCount: count,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generationToken == token else { return }
                self.finishCurrentTrack(confirmedPosition: self.duration)
            }
        }
    }

    private func finishCurrentTrack(confirmedPosition: TimeInterval? = nil) {
        if let confirmedPosition {
            recordListening(position: confirmedPosition)
        } else {
            checkpointListening()
        }
        listeningSample = nil
        isPlaying = false
        currentTime = duration
        progressTask?.cancel()
        progressTask = nil
        publishNowPlaying()
        onTrackFinished?()
    }

    private func startProgressTicker() {
        progressTask?.cancel()
        progressTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isPlaying {
                self.refreshElapsedTime()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func refreshElapsedTime() {
        checkpointListening()
        if let streamPlayer {
            if let itemDuration = streamPlayer.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0 {
                duration = itemDuration
            }
        }
        if let track = currentTrack {
            transport.updateSummary(summary(for: track, playing: isPlaying))
        }
    }

    private func checkpointListening() {
        guard isPlaying, pendingStreamSeek == nil else { return }
        if let streamPlayer {
            let position = streamPlayer.currentTime().seconds
            guard position.isFinite, position >= 0 else { return }
            currentTime = position
        } else {
            guard audioFile != nil, engine.isRunning, playerNode.isPlaying,
                  let nodeTime = playerNode.lastRenderTime,
                  let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
                  fileSampleRate > 0 else { return }
            let totalFrames = seekFrameOffset + playerTime.sampleTime
            currentTime = min(duration, max(0, Double(totalFrames) / fileSampleRate))
        }
        recordListening(position: currentTime)
    }

    private func recordListening(position: TimeInterval) {
        guard isPlaying else { return }
        let current = ListeningSample(position: position)
        if let listeningSample {
            listeningHistory.record(from: listeningSample, to: current, rate: speed)
        }
        listeningSample = current
    }

    private func summary(for track: MusicTrack, playing: Bool) -> NowPlayingSummary {
        NowPlayingSummary(
            module: .player,
            title: track.title,
            subtitle: track.subtitle,
            badge: track.source.audioBadge,
            isPlaying: playing,
            progress: progress,
            canSkipForward: true,
            canSkipBackward: true
        )
    }

    private func registerTransport() {
        transport.registerPauseHandler(for: .player) { [weak self] in
            self?.pause()
            self?.onFocusLost?()
        }
        transport.register(.togglePlayPause, for: .player) { [weak self] in
            if self?.routeAction?(.togglePlayPause) != true { self?.togglePause() }
        }
        transport.register(.stop, for: .player) { [weak self] in
            if self?.routeAction?(.stop) != true { self?.stop() }
        }
        transport.register(.skipForward, for: .player) { [weak self] in _ = self?.routeAction?(.skipForward) }
        transport.register(.skipBackward, for: .player) { [weak self] in _ = self?.routeAction?(.skipBackward) }
    }

    /// Shows playback this player doesn't run itself (Spotify) in the app-wide transport, or clears it.
    public func publishExternal(_ summary: NowPlayingSummary?) {
        if summary != nil { allowSystemSeek(false) }
        guard let summary else {
            if currentTrack == nil || !isPlaying { transport.releaseFocus(for: .player) }
            return
        }
        if transport.activeModule == .player {
            transport.updateSummary(summary)
        } else if summary.isPlaying {
            // Only playing takes the speaker back. A paused service's status check mustn't stop Reader.
            transport.claimFocus(for: .player, summary: summary)
        }
    }

    /// iOS asks for the picture on a queue of its own, so the closure can't belong to the main actor.
    private nonisolated static func nowPlayingArtwork(of cover: CGImage) -> MPMediaItemArtwork {
        let size = CGSize(width: cover.width, height: cover.height)
        #if canImport(UIKit)
        let image = UIImage(cgImage: cover)
        #else
        let image = NSImage(cgImage: cover, size: size)
        #endif
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
    }

    private func clearArtworkCache() {
        artworkDecode?.cancel()
        artworkDecode = nil
        cachedArtworkData = nil
        cachedNowPlayingArtwork = nil
    }

    func nowPlayingArtwork(for data: Data?) -> MPMediaItemArtwork? {
        guard let data else {
            clearArtworkCache()
            return nil
        }
        #if canImport(UIKit) || canImport(AppKit)
        if data != cachedArtworkData {
            cachedArtworkData = data
            cachedNowPlayingArtwork = nil
            artworkDecode?.cancel()
            // Decoded once, off the main thread and no bigger than the lock screen shows, then published.
            artworkDecode = Task { [weak self] in
                let cover = await MusicCoverDecoder.thumbnail(data, pixels: 1024)
                guard let self, !Task.isCancelled, cachedArtworkData == data, let cover else { return }
                cachedNowPlayingArtwork = Self.nowPlayingArtwork(of: cover)
                publishNowPlaying()
            }
        }
        return cachedNowPlayingArtwork
        #else
        clearArtworkCache()
        return nil
        #endif
    }

    private func publishNowPlaying() {
        guard let track = currentTrack, transport.activeModule == .player else { return }
        transport.updateSummary(summary(for: track, playing: isPlaying))
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist.isEmpty ? track.source.displayName : track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0.0,
        ]
        if let artwork = nowPlayingArtwork(for: artworkData) {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        allowSystemSeek(duration > 0)
    }
}
