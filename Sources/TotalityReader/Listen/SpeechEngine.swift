import AVFoundation

/// Speaks one piece of text at a time. Speech stays on the device.
@MainActor
public protocol SpeechEngine: AnyObject {
    var onFinish: (() -> Void)? { get set }
    /// Called as each word starts, with how far into the text it is, in UTF-16 units.
    var onWord: ((Int) -> Void)? { get set }
    /// Something the person should see while speech can't start yet. Nil clears it.
    var onStatus: ((String?) -> Void)? { get set }
    func speak(_ text: String, speed: Double)
    /// A hint at what comes next, so it can start straight after this sentence. Nil drops anything held.
    func prepare(_ text: String?)
    /// Gets the voice loaded before it's needed, so the first sentence starts sooner. `speakingSoon` says a
    /// sentence is on its way, so nothing else should get in front of it.
    func warmUp(speakingSoon: Bool)
    func pause()
    func resume()
    func stop()
}

public extension SpeechEngine {
    func prepare(_ text: String?) {}
    func warmUp(speakingSoon: Bool) {}
}

@MainActor
public final class SystemSpeechEngine: NSObject, SpeechEngine, AVSpeechSynthesizerDelegate {
    public var onFinish: (() -> Void)?
    public var onWord: ((Int) -> Void)?
    public var onStatus: ((String?) -> Void)?
    /// Selected `AVSpeechSynthesisVoice` identifier, or nil for the system default voice.
    public var voiceIdentifier: String?
    /// Tests set this to zero so they make no sound.
    var volume: Float = 1

    private let synthesizer = AVSpeechSynthesizer()
    private var utterance: AVSpeechUtterance?
    private lazy var output = EngineVoiceOutput()
    private var playbackID: UUID?
    private var position: Task<Void, Never>?
    private var renderTimeout: Task<Void, Never>?
    private var paused = false

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    public func speak(_ text: String, speed: Double) {
        stop()
        let rate = Self.playbackRate(for: speed)
        guard rate != 1 else {
            speakDirectly(text)
            return
        }

        let id = UUID()
        playbackID = id
        let pcm = SystemVoicePCM()
        // Apple voices generate at their own cadence. The shared player applies speed and preserves pitch.
        synthesizer.write(makeUtterance(text), toBufferCallback: { @Sendable [weak self] buffer in
            guard let pcmBuffer = buffer as? AVAudioPCMBuffer,
                  let rendered = pcm.consume(pcmBuffer) else { return }
            Task { @MainActor in self?.play(rendered, text: text, rate: rate, id: id) }
        })
        renderTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.fallback(text, id: id)
        }
    }

    static func playbackRate(for speed: Double) -> Double {
        guard speed.isFinite else { return 1 }
        return min(2, max(0.5, speed))
    }

    private func makeUtterance(_ text: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        if let voiceIdentifier, let voice = AVSpeechSynthesisVoice(identifier: voiceIdentifier) {
            utterance.voice = voice
        }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.volume = volume
        return utterance
    }

    private func speakDirectly(_ text: String) {
        #if os(iOS)
        // Without this, the ring switch silences Listen.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let utterance = makeUtterance(text)
        self.utterance = utterance
        synthesizer.speak(utterance)
        if paused { synthesizer.pauseSpeaking(at: .immediate) }
    }

    private func play(_ rendered: SystemVoicePCM.Rendered, text: String, rate: Double, id: UUID) {
        guard playbackID == id else { return }
        renderTimeout?.cancel()
        guard !rendered.samples.isEmpty else {
            fallback(text, id: id)
            return
        }
        do {
            try output.play(rendered.samples, sampleRate: rendered.sampleRate, rate: rate) { [weak self] in
                guard let self, self.playbackID == id else { return }
                self.position?.cancel()
                self.position = nil
                self.output.stop()
                self.playbackID = nil
                self.onFinish?()
            }
        } catch {
            fallback(text, id: id)
            return
        }
        if paused { output.pause() }
        let length = text.utf16.count
        position = Task { [weak self] in
            var lastOffset: Int?
            while !Task.isCancelled, let self, self.playbackID == id {
                if !self.paused {
                    let offset = NaturalSpeechEngine.offset(forFraction: self.output.playedFraction, inTextOfLength: length)
                    if offset != lastOffset {
                        self.onWord?(offset)
                        lastOffset = offset
                    }
                }
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            }
        }
    }

    private func fallback(_ text: String, id: UUID) {
        guard playbackID == id else { return }
        playbackID = nil
        output.stop()
        synthesizer.stopSpeaking(at: .immediate)
        speakDirectly(text)
    }

    public func pause() {
        paused = true
        if playbackID != nil { output.pause() }
        else { synthesizer.pauseSpeaking(at: .word) }
    }

    public func resume() {
        paused = false
        if playbackID != nil {
            if position != nil { output.resume() }
        } else { synthesizer.continueSpeaking() }
    }

    public func stop() {
        paused = false
        utterance = nil
        position?.cancel()
        position = nil
        renderTimeout?.cancel()
        renderTimeout = nil
        if playbackID != nil { output.stop() }
        playbackID = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    // The delegate can fire off the main actor, and after a stop has already moved on. The identity
    // checks drop anything that belongs to an earlier utterance.
    public nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance
    ) {
        let speaking = ObjectIdentifier(utterance)
        let offset = characterRange.location
        Task { @MainActor in
            guard let current = self.utterance, ObjectIdentifier(current) == speaking else { return }
            self.onWord?(offset)
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finished = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard let current = self.utterance, ObjectIdentifier(current) == finished else { return }
            self.utterance = nil
            self.onFinish?()
        }
    }
}

/// Copies PCM while the speech callback still owns its buffer. The zero-length callback ends a render.
final class SystemVoicePCM: @unchecked Sendable {
    struct Rendered: Sendable {
        let samples: [Float]
        let sampleRate: Double
    }

    private let lock = NSLock()
    private var samples: [Float] = []
    private var sampleRate = 0.0
    private var finished = false

    func consume(_ buffer: AVAudioPCMBuffer) -> Rendered? {
        lock.withLock {
            guard !finished else { return nil }
            let count = Int(buffer.frameLength)
            if count == 0 {
                finished = true
                return Rendered(samples: samples, sampleRate: sampleRate)
            }
            sampleRate = buffer.format.sampleRate
            let stride = buffer.stride
            if let channel = buffer.floatChannelData?[0] {
                for frame in 0..<count { samples.append(channel[frame * stride]) }
            } else if let channel = buffer.int16ChannelData?[0] {
                for frame in 0..<count { samples.append(Float(channel[frame * stride]) / 32_768) }
            } else if let channel = buffer.int32ChannelData?[0] {
                for frame in 0..<count { samples.append(Float(channel[frame * stride]) / 2_147_483_648) }
            }
            return nil
        }
    }
}
