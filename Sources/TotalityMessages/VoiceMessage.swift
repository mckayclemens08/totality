import AVFoundation
import Foundation
import Observation
import SwiftUI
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
        let clamped = max(0, Int(seconds.rounded(.down)))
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

/// Shared voice-message playback controller so audio keeps playing after leaving a chat or channel (D2).
@MainActor
@Observable
public final class VoicePlaybackController: NSObject {
    public static let shared = VoicePlaybackController()

    public private(set) var activeID: String?
    public private(set) var activeTitle: String?
    public private(set) var activeURL: URL?
    public private(set) var isPlaying = false
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var speed: VoicePlaybackSpeed = .one
    public private(set) var waveform: [Double] = VoiceMessageMath.resample([])

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    public func toggle(id: String, title: String, url: URL, waveform: [Double] = []) {
        if activeID == id, let player {
            if isPlaying {
                player.pause()
                isPlaying = false
                stopTicker()
            } else {
                player.rate = speed.rawValue
                player.play()
                isPlaying = true
                startTicker()
            }
            return
        }
        stop()
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let audio = try AVAudioPlayer(contentsOf: url)
            audio.enableRate = true
            audio.rate = speed.rawValue
            audio.delegate = self
            audio.prepareToPlay()
            player = audio
            activeID = id
            activeTitle = title
            activeURL = url
            duration = audio.duration
            currentTime = 0
            self.waveform = VoiceMessageMath.resample(waveform)
            audio.play()
            isPlaying = true
            startTicker()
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
        activeTitle = nil
        activeURL = nil
        isPlaying = false
        currentTime = 0
        duration = 0
    }

    private func startTicker() {
        stopTicker()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, let player = self.player, self.isPlaying {
                self.currentTime = player.currentTime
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
        Task { @MainActor in
            self.currentTime = 0
            self.isPlaying = false
            self.stopTicker()
        }
    }
}

/// On-device AAC recorder for voice messages (`voice-light.jpg`, D2 / GAP-02).
@MainActor
@Observable
public final class VoiceRecorder {
    public private(set) var isRecording = false
    public private(set) var isLocked = false
    public private(set) var elapsed: TimeInterval = 0
    public private(set) var samples: [Double] = []
    public private(set) var permissionDenied = false
    public private(set) var failed: String?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var outputURL: URL?
    @ObservationIgnored private var meterTask: Task<Void, Never>?

    public init() {}

    public func start() async {
        guard !isRecording else { return }
        permissionDenied = false
        failed = nil
        #if os(iOS)
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard allowed else {
            permissionDenied = true
            return
        }
        #endif
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 24_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let audio = try AVAudioRecorder(url: url, settings: settings)
            audio.isMeteringEnabled = true
            guard audio.record() else {
                failed = "Couldn't start recording."
                return
            }
            recorder = audio
            outputURL = url
            isRecording = true
            isLocked = false
            elapsed = 0
            samples = []
            startMetering()
        } catch {
            failed = "Couldn't start recording."
        }
    }

    public func lock() {
        isLocked = true
    }

    public func cancel() {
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
        return (url, duration, wave)
    }

    private func startMetering() {
        stopMetering()
        meterTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, let recorder = self.recorder, self.isRecording {
                recorder.updateMeters()
                self.elapsed = recorder.currentTime
                let level = VoiceMessageMath.normalizeDecibels(recorder.averagePower(forChannel: 0))
                self.samples.append(level)
                if self.samples.count > 120 { self.samples.removeFirst() }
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
public struct VoiceRecordSheet: View {
    @Bindable var recorder: VoiceRecorder
    let onSend: (URL, TimeInterval, [Double]) -> Void
    let onCancel: () -> Void
    @State private var dragX: CGFloat = 0

    public init(
        recorder: VoiceRecorder,
        onSend: @escaping (URL, TimeInterval, [Double]) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.recorder = recorder
        self.onSend = onSend
        self.onCancel = onCancel
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s5) {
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
            .padding(.top, Space.s3)

            Spacer(minLength: Space.s2)

            if recorder.permissionDenied {
                EmptyCard(
                    "Allow the microphone",
                    systemImage: "mic.slash",
                    detail: "Turn on Microphone for Totality in Settings to send voice messages."
                )
                .padding(.horizontal, Space.s4)
            } else if let failed = recorder.failed {
                EmptyCard("Couldn't record", systemImage: "exclamationmark.triangle", detail: failed)
                    .padding(.horizontal, Space.s4)
            } else {
                Text(VoiceMessageMath.format(recorder.elapsed))
                    .font(Typeface.display.monospacedDigit())
                    .foregroundStyle(theme.textPrimary.color)
                    .contentTransition(.numericText())

                VoiceWaveformView(
                    samples: VoiceMessageMath.resample(recorder.samples),
                    progress: 1.0,
                    activeColor: theme.textPrimary.color,
                    inactiveColor: theme.textTertiary.color
                )
                .frame(height: 36)
                .padding(.horizontal, Space.s6)
                .offset(x: min(0, dragX))

                Text(recorder.isLocked ? "Recording locked" : "Slide left to cancel, lift to send")
                    .font(Typeface.caption)
                    .foregroundStyle(VoiceMessageMath.shouldCancel(horizontalTranslation: dragX) ? theme.danger.color : theme.textSecondary.color)
            }

            Spacer(minLength: Space.s2)

            HStack(spacing: Space.s3) {
                HeaderPill("Cancel", expands: true) {
                    recorder.cancel()
                    onCancel()
                }
                HeaderPill("Send", isProminent: true, expands: true) {
                    if let result = recorder.finish() {
                        Haptics.play(.send)
                        onSend(result.url, result.duration, result.waveform)
                    } else {
                        onCancel()
                    }
                }
                .disabled(!recorder.isRecording || recorder.elapsed < 0.4)
            }
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s5)
        }
        .background(Backdrop())
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    dragX = value.translation.width
                    if VoiceMessageMath.shouldLock(verticalTranslation: value.translation.height) {
                        recorder.lock()
                    }
                }
                .onEnded { value in
                    if VoiceMessageMath.shouldCancel(horizontalTranslation: value.translation.width) {
                        recorder.cancel()
                        onCancel()
                    }
                    dragX = 0
                }
        )
        .task {
            await recorder.start()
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
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(Array(samples.enumerated()), id: \.offset) { index, value in
                    let fraction = Double(index + 1) / Double(max(1, samples.count))
                    Capsule()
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
    let title: String
    let duration: TimeInterval
    let waveform: [Double]
    let isOwn: Bool
    let resolveURL: () async -> URL?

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
        title: String,
        duration: TimeInterval,
        waveform: [Double] = [],
        isOwn: Bool,
        resolveURL: @escaping () async -> URL?
    ) {
        self.id = id
        self.title = title
        self.duration = duration
        self.waveform = waveform
        self.isOwn = isOwn
        self.resolveURL = resolveURL
    }

    public var body: some View {
        let theme = Theme.current
        let fg = isOwn ? theme.accentOn.color : theme.textPrimary.color
        let dim = isOwn ? theme.accentOn.color.opacity(0.35) : theme.textTertiary.color
        HStack(spacing: Space.s2) {
            Button {
                if isActive {
                    if let url = playback.activeURL {
                        playback.toggle(id: id, title: title, url: url, waveform: waveform)
                    } else {
                        loading = true
                        Task {
                            if let url = await resolveURL() {
                                playback.toggle(id: id, title: title, url: url, waveform: waveform)
                            }
                            loading = false
                        }
                    }
                } else {
                    loading = true
                    Task {
                        if let url = await resolveURL() {
                            playback.toggle(id: id, title: title, url: url, waveform: waveform)
                        }
                        loading = false
                    }
                }
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(Typeface.callout)
                    .foregroundStyle(fg)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(TextPress())
            .accessibilityLabel(isPlaying ? "Pause voice message" : "Play voice message")

            VoiceWaveformView(
                samples: VoiceMessageMath.resample(waveform),
                progress: progress,
                activeColor: fg,
                inactiveColor: dim,
                onSeek: isActive ? { playback.seek(fraction: $0) } : nil
            )
            .frame(width: 120, height: 24)

            Text(VoiceMessageMath.format(isActive ? max(0, duration - playback.currentTime) : duration))
                .font(Typeface.micro.monospacedDigit())
                .foregroundStyle(isOwn ? theme.accentOn.color.opacity(0.8) : theme.textSecondary.color)

            Button {
                playback.cycleSpeed()
                Haptics.play(.toggle)
            } label: {
                Text(playback.speed.label)
                    .font(Typeface.micro.weight(.semibold))
                    .foregroundStyle(fg)
                    .padding(.horizontal, Space.s1 + 2)
                    .padding(.vertical, 2)
                    .background(fg.opacity(0.12), in: Capsule())
            }
            .buttonStyle(TextPress())
            .accessibilityLabel("Playback speed \(playback.speed.label)")
        }
        .padding(.horizontal, Space.s3)
        .padding(.vertical, Space.s2)
        .background(
            isOwn ? theme.accent.color : theme.surface.color,
            in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        )
        .opacity(loading ? 0.7 : 1)
    }
}
