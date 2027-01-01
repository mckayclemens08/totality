import AVFoundation
import Foundation
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import TotalityCore
import TotalityUI

/// Playback speed options for voice messages (D2 / GAP-02).
public enum VoicePlaybackSpeed: Float, CaseIterable, Identifiable, Sendable {
    case one = 1.0
    case oneHalf = 1.5
    case two = 2.0

    public var id: Float { rawValue }

    public var label: String {
        switch self {
        case .one: "1×"
        case .oneHalf: "1.5×"
        case .two: "2×"
        }
    }

    public var next: VoicePlaybackSpeed {
        switch self {
        case .one: .oneHalf
        case .oneHalf: .two
        case .two: .one
        }
    }
}

/// Shared pure helpers for voice message waveforms, durations, and slide-to-cancel gesture geometry.
public enum VoiceMessageMath {
    public static let cancelDragThreshold: CGFloat = -80
    public static let lockDragThreshold: CGFloat = -56
    public static let barCount = 28
    public static let maxDurationSeconds: TimeInterval = 300

    /// Formats a duration in seconds as `M:SS` (e.g. `0:07`, `1:42`).
    public static func format(_ seconds: TimeInterval) -> String {
        let clamped = Int(max(0, min(seconds.isFinite ? seconds : 0, 86_400)))
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }

    /// True when a horizontal drag cancels recording.
    public static func shouldCancel(horizontalTranslation: CGFloat) -> Bool {
        horizontalTranslation <= cancelDragThreshold
    }

    /// True when a vertical drag locks hands-free recording.
    public static func shouldLock(verticalTranslation: CGFloat) -> Bool {
        verticalTranslation <= lockDragThreshold
    }

    /// Converts dB metering values (`-60...0`) into normalized bar heights (`0.12...1.0`).
    public static func normalizeDecibels(_ db: Float) -> Double {
        let clamped = max(-60, min(0, db))
        let linear = Double((clamped + 60) / 60)
        return max(0.12, min(1.0, pow(linear, 1.35)))
    }

    /// Downsamples or pads a sample list to `count` bars for bubble rendering.
    public static func resample(_ samples: [Double], count: Int = barCount) -> [Double] {
        guard count > 0 else { return [] }
        guard !samples.isEmpty else {
            return (0..<count).map { i in
                let phase = Double(i) / Double(max(1, count - 1))
                return 0.25 + 0.45 * abs(sin(phase * .pi * 2.8))
            }
        }
        if samples.count == count { return samples.map { max(0.12, min(1.0, $0)) } }
        return (0..<count).map { i in
            let start = i * samples.count / count
            let end = max(start + 1, (i + 1) * samples.count / count)
            let slice = samples[start..<min(end, samples.count)]
            let avg = slice.reduce(0, +) / Double(max(1, slice.count))
            return max(0.12, min(1.0, avg))
        }
    }
}

/// What plays a voice message. Tests have their own, so they make no sound.
@MainActor
protocol VoicePlayer: AnyObject {
    var currentTime: TimeInterval { get set }
    var duration: TimeInterval { get }
    var rate: Float { get set }
    func play() -> Bool
    func pause()
    func stop()
}

extension AVAudioPlayer: VoicePlayer {}

/// Shared voice-message playback controller so audio keeps playing after leaving a chat or channel (D2).
@MainActor
@Observable
public final class VoicePlaybackController: NSObject {
    public static let shared = VoicePlaybackController()

    public private(set) var activeID: String?
    public private(set) var activeTitle: String?
    /// The chat or channel the message that's playing is in.
    public private(set) var activeRoom: String?
    /// Chats on screen now. A message playing in one of them has its own controls there.
    private var shownRooms: [String] = []
    @ObservationIgnored private var pendingPlayback: UUID?
    /// The app's one transport: a voice message pauses music and Listen, they pause it, and the same small player shows.
    @ObservationIgnored public weak var audioFocus: AudioTransportCoordinator? {
        didSet {
            guard oldValue !== audioFocus else { return }
            oldValue?.releaseFocus(for: .messages)
            audioFocus?.registerPauseHandler(for: .messages) { [weak self] in self?.pause() }
            audioFocus?.register(.togglePlayPause, for: .messages) { [weak self] in self?.toggleCurrent() }
            audioFocus?.register(.stop, for: .messages) { [weak self] in self?.stop() }
        }
    }
    public private(set) var isPlaying = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var speed: VoicePlaybackSpeed = .one
    public private(set) var waveform: [Double] = VoiceMessageMath.resample([])

    @ObservationIgnored private var player: (any VoicePlayer)?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private let open: @MainActor (Data, VoicePlaybackController) throws -> any VoicePlayer

    override convenience init() { self.init(open: Self.openPlayer) }

    init(open: @escaping @MainActor (Data, VoicePlaybackController) throws -> any VoicePlayer) {
        self.open = open
        super.init()
    }

    private static func openPlayer(_ data: Data, for controller: VoicePlaybackController) throws -> any VoicePlayer {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        let audio = try AVAudioPlayer(data: data)
        audio.enableRate = true
        audio.delegate = controller
        audio.prepareToPlay()
        return audio
    }

    /// False when it's playing somewhere other than the chat on screen, so the small player is needed.
    public var hasControlsOnScreen: Bool { activeRoom.map(shownRooms.contains) ?? false }

    func show(_ room: String) { shownRooms.append(room) }
    func hide(_ room: String) { if let index = shownRooms.lastIndex(of: room) { shownRooms.remove(at: index) } }

    private func summary() -> NowPlayingSummary? {
        guard let activeTitle else { return nil }
        return NowPlayingSummary(
            module: .messages, title: activeTitle, subtitle: "Voice message", badge: .uploaded, isPlaying: isPlaying,
            progress: duration > 0 ? min(1, currentTime / duration) : 0
        )
    }

    private func pause() {
        guard isPlaying else { return }
        player?.pause()
        isPlaying = false
        stopTicker()
        if let summary = summary() { audioFocus?.updateSummary(summary) }
    }

    /// Whatever else is playing pauses first.
    private func start() -> Bool {
        guard let player else { return false }
        audioFocus?.claimFocus(for: .messages)
        player.rate = speed.rawValue
        isPlaying = player.play()
        guard isPlaying else { return false }
        if let summary = summary() { audioFocus?.updateSummary(summary) }
        startTicker()
        return true
    }

    func beginPlayback() -> UUID {
        let request = UUID()
        pendingPlayback = request
        return request
    }

    func accepts(_ request: UUID) -> Bool { pendingPlayback == request }

    func toggleCurrent() {
        pendingPlayback = nil
        if isPlaying { pause() } else if player != nil, !start() { stop() }
    }

    func play(_ data: Data, request: UUID, id: String, room: String, title: String, waveform: [Double]) {
        guard accepts(request), !Task.isCancelled else { return }
        stop()
        do {
            let audio = try open(data, self)
            player = audio
            activeID = id
            activeRoom = room
            activeTitle = title
            duration = audio.duration
            currentTime = 0
            self.waveform = VoiceMessageMath.resample(waveform)
            if !start() { stop() }
        } catch {
            stop()
        }
    }

    public func cycleSpeed() {
        speed = speed.next
        player?.rate = speed.rawValue
    }

    public func seek(fraction: Double) {
        guard let player, duration > 0 else { return }
        let clamped = max(0, min(1, fraction))
        player.currentTime = clamped * duration
        currentTime = player.currentTime
    }

    public func stop() {
        stopTicker()
        player?.stop()
        player = nil
        activeID = nil
        activeRoom = nil
        activeTitle = nil
        pendingPlayback = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        audioFocus?.releaseFocus(for: .messages)
    }

    /// It can be played again where it is. The small player goes, and whatever paused for it can start again.
    func finished() {
        player?.currentTime = 0
        currentTime = 0
        isPlaying = false
        stopTicker()
        audioFocus?.releaseFocus(for: .messages)
    }

    private func startTicker() {
        stopTicker()
        ticker = Task { @MainActor [weak self] in
            var ticks = 0
            while !Task.isCancelled, let self, let player = self.player, self.isPlaying {
                self.currentTime = player.currentTime
                ticks += 1
                // The small player's bar moves twice a second; the whole app redraws with it.
                if ticks % 5 == 0, let summary = self.summary() { self.audioFocus?.updateSummary(summary) }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func stopTicker() {
        ticker?.cancel()
        ticker = nil
    }
}

extension VoicePlaybackController: AVAudioPlayerDelegate {
    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            guard let current = self.player, ObjectIdentifier(current) == finished else { return }
            self.finished()
        }
    }
}

/// Encodes/decodes voice duration and compact waveform inside the encrypted caption/filename so
/// bubbles display exact duration and waveform bars across devices without relying on unencrypted headers (D2).
public enum VoiceAttachmentMeta {
    private static let prefix = "voice-"
    private static let suffix = ".m4a"
    private static let maxStoredBars = 24

    public static func makeFilename(duration: TimeInterval, waveform: [Double], id: UUID = UUID()) -> String {
        let secs = Int(min(max(duration.isFinite ? duration.rounded() : 1, 1), VoiceMessageMath.maxDurationSeconds))
        let bars = VoiceMessageMath.resample(waveform, count: maxStoredBars)
        let quantized = bars.map { value -> Character in
            let n = max(0, min(9, Int((value * 9).rounded())))
            return Character(String(n))
        }
        let shortID = id.uuidString.prefix(8).lowercased()
        return "\(prefix)\(secs)s-\(String(quantized))-\(shortID)\(suffix)"
    }

    public static func parse(_ filename: String) -> (duration: TimeInterval, waveform: [Double])? {
        let lower = filename.lowercased()
        guard lower.hasPrefix(prefix), lower.hasSuffix(suffix) else { return nil }
        let stem = lower.dropFirst(prefix.count).dropLast(suffix.count)
        let parts = stem.split(separator: "-")
        guard let first = parts.first, first.hasSuffix("s"),
              let secs = Int(first.dropLast()), (1...300).contains(secs) else {
            return (0, VoiceMessageMath.resample([]))
        }
        let bars: [Double]
        if parts.count >= 2, parts[1].count <= maxStoredBars, parts[1].allSatisfy({ $0.isNumber }), !parts[1].isEmpty {
            bars = parts[1].compactMap { ch in
                Double(String(ch)).map { max(0.12, $0 / 9.0) }
            }
        } else {
            bars = VoiceMessageMath.resample([])
        }
        return (TimeInterval(max(0, secs)), bars)
    }

    public static func isVoiceFilename(_ filename: String?) -> Bool {
        guard let lower = filename?.lowercased() else { return false }
        return lower.hasPrefix(prefix) && lower.hasSuffix(suffix)
    }
}

/// The microphone, as the recorder uses it. Tests have their own.
@MainActor
protocol VoiceMicrophone: AnyObject {
    var currentTime: TimeInterval { get }
    var isRecording: Bool { get }
    func record(forDuration duration: TimeInterval) -> Bool
    func stop()
    func updateMeters()
    func averagePower(forChannel channel: Int) -> Float
}

extension AVAudioRecorder: VoiceMicrophone {}

/// On-device AAC recorder for voice messages (`voice-light.jpg`, D2 / GAP-02).
@MainActor
@Observable
public final class VoiceRecorder {
    public private(set) var isRecording = false {
        didSet { if isRecording != oldValue { keepAwake(isRecording) } }
    }
    public private(set) var isLocked = false
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var samples: [Double] = []
    public private(set) var permissionDenied = false
    public private(set) var failed: String?

    @ObservationIgnored private var recorder: (any VoiceMicrophone)?
    @ObservationIgnored private var outputURL: URL?
    @ObservationIgnored private var meterTask: Task<Void, Never>?
    @ObservationIgnored private var startGeneration = 0

    @ObservationIgnored private let permission: @MainActor () async -> Bool

    /// The screen going dark would end a recording nobody is touching the phone for.
    @ObservationIgnored private let keepAwake: @MainActor (Bool) -> Void

    @ObservationIgnored private let microphone: @MainActor (URL) throws -> any VoiceMicrophone

    public init() {
        microphone = Self.openMicrophone
        keepAwake = { on in
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = on
            #endif
        }
        permission = {
            #if os(iOS)
            await AVAudioApplication.requestRecordPermission()
            #else
            true
            #endif
        }
    }

    init(permission: @escaping @MainActor () async -> Bool, keepAwake: @escaping @MainActor (Bool) -> Void = { _ in },
         microphone: @escaping @MainActor (URL) throws -> any VoiceMicrophone = VoiceRecorder.openMicrophone) {
        self.microphone = microphone
        self.permission = permission
        self.keepAwake = keepAwake
    }

    #if DEBUG
    /// Seven seconds in, for a sample picture. Nothing is recorded.
    func applySample() {
        elapsed = 7
        samples = (0..<64).map { 0.25 + 0.7 * abs(sin(Double($0) * 0.9) * cos(Double($0) * 0.37)) }
        isRecording = true
    }
    #endif

    public func start() async {
        guard !isRecording, !Task.isCancelled else { return }
        startGeneration += 1
        let mine = startGeneration
        permissionDenied = false
        failed = nil
        let allowed = await permission()
        guard mine == startGeneration, !Task.isCancelled else { return }
        guard allowed else {
            permissionDenied = true
            return
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-\(UUID().uuidString).m4a")
        do {
            let audio = try microphone(url)
            guard audio.record(forDuration: VoiceMessageMath.maxDurationSeconds) else {
                try? FileManager.default.removeItem(at: url)
                failed = "Couldn't start recording."
                return
            }
            recorder = audio
            outputURL = url
            isRecording = true
            elapsed = 0
            samples = []
            startMetering()
        } catch {
            try? FileManager.default.removeItem(at: url)
            failed = "Couldn't start recording."
        }
    }

    private static func openMicrophone(_ url: URL) throws -> any VoiceMicrophone {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
        let audio = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 24_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ])
        audio.isMeteringEnabled = true
        return audio
    }

    enum Release {
        case dismiss
        case keepOpen
        case send(URL, TimeInterval, [Double])
    }

    /// Only an explicit lock can outlive a lift. finish() checks the actual
    /// recording duration, which can be ahead of the last metering tick.
    func release(horizontalTranslation: CGFloat) -> Release {
        if VoiceMessageMath.shouldCancel(horizontalTranslation: horizontalTranslation) {
            cancel()
            return .dismiss
        }
        if isLocked || permissionDenied || failed != nil { return .keepOpen }
        if let result = finish() {
            return .send(result.url, result.duration, result.waveform)
        }
        cancel()
        return .dismiss
    }

    /// Totality left the screen. A locked recording ends there and is handed back to keep, unsent. One that was
    /// only held goes, as it does when the finger slides away.
    func leaveScreen() -> (url: URL, duration: TimeInterval, waveform: [Double])? {
        let recording = isLocked ? finish() : nil
        if recording == nil { cancel() }
        return recording
    }

    public func lock() {
        isLocked = true
    }

    public func cancel() {
        startGeneration += 1
        stopMetering()
        recorder?.stop()
        recorder = nil
        if let url = outputURL { try? FileManager.default.removeItem(at: url) }
        outputURL = nil
        isRecording = false
        isLocked = false
        elapsed = 0
        samples = []
    }

    public func finish() -> (url: URL, duration: TimeInterval, waveform: [Double])? {
        startGeneration += 1
        stopMetering()
        guard let recorder, let url = outputURL else { return nil }
        let duration = max(elapsed, recorder.currentTime)
        recorder.stop()
        self.recorder = nil
        outputURL = nil
        isRecording = false
        isLocked = false
        guard duration >= 0.4 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        let wave = VoiceMessageMath.resample(samples)
        let namedURL = url.deletingLastPathComponent()
            .appendingPathComponent(VoiceAttachmentMeta.makeFilename(duration: duration, waveform: wave))
        let finalURL: URL
        if (try? FileManager.default.moveItem(at: url, to: namedURL)) != nil {
            finalURL = namedURL
        } else {
            finalURL = url
        }
        return (finalURL, duration, wave)
    }

    private func startMetering() {
        stopMetering()
        meterTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, let recorder = self.recorder, self.isRecording {
                recorder.updateMeters()
                guard recorder.isRecording else {
                    self.elapsed = max(self.elapsed, recorder.currentTime)
                    self.keepAwake(false)
                    break
                }
                self.elapsed = recorder.currentTime
                let level = VoiceMessageMath.normalizeDecibels(recorder.averagePower(forChannel: 0))
                self.samples.append(level)
                if self.elapsed >= VoiceMessageMath.maxDurationSeconds {
                    break
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func stopMetering() {
        meterTask?.cancel()
        meterTask = nil
    }
}

/// Recording sheet matching `voice-light.jpg` (timer, waveform, slide-to-cancel hint, Cancel & Send).
/// Closing it deletes the recording. Leaving the app keeps a locked one in the chat, unsent.
public struct VoiceRecordSheet: View {
    static var panelShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: Radius.lg, topTrailingRadius: Radius.lg)
    }

    /// Above the home indicator, which the panel's background also covers.
    static var panelHeight: CGFloat { Space.s8 * 5 + Space.s4 }

    @Bindable var recorder: VoiceRecorder
    let onSend: (URL, TimeInterval, [Double]) -> Void
    let onCancel: () -> Void
    let onKeep: (URL, TimeInterval, [Double]) -> Void
    var dragX: CGFloat = 0
    var startsAutomatically = true
    @State private var didSend = false
    @Environment(\.scenePhase) private var scenePhase

    public init(
        recorder: VoiceRecorder,
        startsAutomatically: Bool = true, dragX: CGFloat = 0,
        onSend: @escaping (URL, TimeInterval, [Double]) -> Void,
        onKeep: @escaping (URL, TimeInterval, [Double]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.recorder = recorder
        self.startsAutomatically = startsAutomatically
        self.dragX = dragX
        self.onSend = onSend
        self.onKeep = onKeep
        self.onCancel = onCancel
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            HStack {
                HeaderButton("Cancel recording", systemImage: "xmark") {
                    recorder.cancel()
                    onCancel()
                }
                Spacer()
                if recorder.isLocked {
                    Label("Locked", systemImage: "lock.fill")
                        .font(Typeface.caption.weight(.medium))
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s4)

            Spacer(minLength: Space.s2)

            if recorder.permissionDenied {
                EmptyCard(
                    "Allow the microphone",
                    systemImage: "mic.slash",
                    detail: "Turn on Microphone for Totality in Settings to send voice messages. You can still type."
                )
                .padding(.horizontal, Space.s4)
                SystemSettingsPill()
            } else if let failed = recorder.failed {
                EmptyCard("Couldn't record", systemImage: "exclamationmark.triangle", detail: failed)
                    .padding(.horizontal, Space.s4)
            } else {
                Text(VoiceMessageMath.format(recorder.elapsed))
                    .font(Typeface.number.monospacedDigit()).scaleEffect(1.6)
                    .frame(minHeight: Space.s8)
                    .foregroundStyle(theme.textPrimary.color)
                    .contentTransition(.numericText())

                VoiceWaveformView(
                    samples: recorder.recordingBars,
                    progress: 1.0,
                    activeColor: theme.textPrimary.color,
                    inactiveColor: theme.textTertiary.color
                )
                .frame(height: Space.s5)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s5)
                .offset(x: min(0, dragX))

                Text(recorder.isLocked ? "Recording locked" : "Slide left to cancel, lift to send")
                    .font(Typeface.caption)
                    .foregroundStyle(VoiceMessageMath.shouldCancel(horizontalTranslation: dragX) ? theme.danger.color : theme.textSecondary.color)
                    .padding(.top, Space.s6)
            }

            Spacer(minLength: Space.s2)

            HStack(spacing: Space.s3) {
                HeaderPill("Cancel", expands: true) {
                    recorder.cancel()
                    onCancel()
                }
                HeaderPill("Send", isProminent: true, expands: true) {
                    if let result = recorder.finish() {
                        didSend = true
                        Haptics.play(.send)
                        onSend(result.url, result.duration, result.waveform)
                    } else {
                        onCancel()
                    }
                }
                .disabled(!recorder.isRecording || recorder.elapsed < 0.4)
            }
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s1)
        }
        .overlay(alignment: .top) {
            Capsule()
                .fill(theme.textTertiary.color)
                .frame(width: Space.s6 + Space.s1, height: Space.s1)
                .padding(.top, Space.s2)
                .accessibilityHidden(true)
        }
        .background {
            Backdrop()
                .clipShape(Self.panelShape)
                .ignoresSafeArea(edges: .bottom)
        }
        .task {
            if startsAutomatically { await recorder.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, !didSend {
                if let kept = recorder.leaveScreen() { onKeep(kept.url, kept.duration, kept.waveform) }
                onCancel()
            }
        }
        .onDisappear {
            if !didSend { recorder.cancel() }
        }
    }
}

/// Interactive waveform bar strip used inside both the recording sheet and chat voice bubbles.
public struct VoiceWaveformView: View {
    public let samples: [Double]
    public let progress: Double
    public let activeColor: Color
    public let inactiveColor: Color
    public var onSeek: ((Double) -> Void)?

    public init(
        samples: [Double],
        progress: Double,
        activeColor: Color,
        inactiveColor: Color,
        onSeek: ((Double) -> Void)? = nil
    ) {
        self.samples = samples
        self.progress = progress
        self.activeColor = activeColor
        self.inactiveColor = inactiveColor
        self.onSeek = onSeek
    }

    public var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: Space.hairline * 2) {
                ForEach(Array(samples.enumerated()), id: \.offset) { index, value in
                    let fraction = Double(index + 1) / Double(max(1, samples.count))
                    Rectangle()
                        .fill(fraction <= progress ? activeColor : inactiveColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: max(4, geo.size.height * CGFloat(value)))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                onSeek.map { seek in
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            seek(max(0, min(1, Double(value.location.x / max(1, geo.size.width)))))
                        }
                }
            )
        }
        .accessibilityHidden(onSeek == nil)
    }
}

/// Voice message bubble matching `chat-light.jpg` (Play/Pause, waveform, duration, `1×` / `1.5×` / `2×`).
public struct VoiceMessageBubble: View {
    let id: String
    let room: String
    let title: String
    let duration: TimeInterval
    let waveform: [Double]
    let isOwn: Bool
    let resolveAudio: @MainActor () async -> Data?

    @Bindable private var playback = VoicePlaybackController.shared
    @State private var loading = false

    private var isActive: Bool { playback.activeID == id }
    private var isPlaying: Bool { isActive && playback.isPlaying }
    private var progress: Double {
        guard isActive, playback.duration > 0 else { return 0 }
        return playback.currentTime / playback.duration
    }

    public init(
        id: String,
        room: String,
        title: String,
        duration: TimeInterval,
        waveform: [Double] = [],
        isOwn: Bool,
        resolveAudio: @escaping @MainActor () async -> Data?
    ) {
        self.id = id
        self.room = room
        self.title = title
        self.duration = duration
        self.waveform = waveform
        self.isOwn = isOwn
        self.resolveAudio = resolveAudio
    }

    public var body: some View {
        let theme = Theme.current
        let fg = isOwn ? theme.accentOn.color : theme.textPrimary.color
        let dim = isOwn ? theme.accentOn.color.opacity(0.35) : theme.textTertiary.color
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        HStack(spacing: Space.s2) {
            Button {
                if isActive {
                    playback.toggleCurrent()
                } else {
                    let request = playback.beginPlayback()
                    loading = true
                    Task { @MainActor in
                        defer { loading = false }
                        guard playback.accepts(request), let bytes = await resolveAudio() else { return }
                        playback.play(bytes, request: request, id: id, room: room, title: title, waveform: waveform)
                    }
                }
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(Typeface.callout)
                    .foregroundStyle(fg)
                    .frame(width: Space.s7, height: Space.s7)
                    .contentShape(Circle())
            }
            .buttonStyle(TextPress())
            .disabled(loading)
            .accessibilityLabel(isPlaying ? "Pause voice message" : "Play voice message")

            VoiceWaveformView(
                samples: VoiceMessageMath.resample(waveform),
                progress: progress,
                activeColor: fg,
                inactiveColor: dim,
                onSeek: isActive ? { playback.seek(fraction: $0) } : nil
            )
            .frame(width: Metric.albumCell, height: Space.s5)

            Text(VoiceMessageMath.format(isActive ? max(0, duration - playback.currentTime) : duration))
                .font(Typeface.caption.monospacedDigit())
                .foregroundStyle(isOwn ? theme.accentOn.color : theme.textSecondary.color)

            Button {
                playback.cycleSpeed()
                Haptics.play(.toggle)
            } label: {
                Text(playback.speed.label)
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(fg)
                    .touchTarget()
            }
            .buttonStyle(TextPress())
            .accessibilityLabel("Playback speed \(playback.speed.label)")
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .background { if isOwn { shape.fill(theme.accent.color) } else { Color.clear.neumorphic(.raised, in: shape) } }
        .opacity(loading ? 0.7 : 1)
    }
}

extension VoiceRecorder {
    var recordingBars: [Double] { VoiceMessageMath.resample(samples, count: 72) }
}
