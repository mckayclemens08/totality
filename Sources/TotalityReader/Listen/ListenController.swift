import Foundation
import Observation
import TotalityCore
#if os(iOS) && canImport(MediaPlayer)
import MediaPlayer
#endif

public struct ListenTrack: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let title: String
    public let script: ListenScript
    public let startOffset: Int
    public let source: ContentRef?

    /// Nil when there is nothing to say.
    public init?(id: UUID, title: String, text: String, startOffset: Int = 0, source: ContentRef? = nil) {
        self.init(id: id, title: title, script: ListenScript(text: text), startOffset: startOffset, source: source)
    }

    /// Nil when there is nothing to say.
    public init?(id: UUID, title: String, script: ListenScript, startOffset: Int = 0, source: ContentRef? = nil) {
        guard !script.sentences.isEmpty else { return nil }
        self.id = id
        self.title = title
        self.script = script
        self.startOffset = startOffset
        self.source = source
    }
}

/// Play, pause, speed, queue, and resume position for Listen. It moves behind a shared player
/// protocol when the Player module starts (docs/module-contracts.md).
@MainActor
@Observable
public final class ListenController {
    /// Something asked for that's still being read and split. The bar shows it straight away, because
    /// a long book takes seconds to get ready and a button that does nothing for that long looks broken.
    public struct Opening: Equatable, Sendable {
        public let id: UUID
        public let title: String
        fileprivate let token = UUID()
    }

    public static let speeds: [Double] = [0.75, 1, 1.25, 1.5, 2]

    public private(set) var current: ListenTrack?
    public private(set) var opening: Opening?
    public private(set) var queue: [ListenTrack] = []
    public private(set) var sentence = 0
    /// How far into the current sentence speech has reached. It only moves the bar, so a saved
    /// position still lands on the start of a sentence.
    public private(set) var spoken = 0
    public private(set) var isPaused = false
    public private(set) var speed = 1.0
    /// Why speech hasn't started, such as a voice still downloading.
    public private(set) var status: String?

    /// Called with the offset to resume from whenever that changes.
    public var onPosition: ((UUID, Int) -> Void)?
    /// Shared audio-focus coordinator so playing Music cleanly pauses Listen and vice-versa.
    public weak var audioFocus: AudioTransportCoordinator? {
        didSet {
            guard oldValue !== audioFocus else { return }
            oldValue?.releaseFocus(for: .reader)
            audioFocus?.registerPauseHandler(for: .reader) { [weak self] in
                self?.pause()
            }
            audioFocus?.register(.togglePlayPause, for: .reader) { [weak self] in self?.togglePause() }
            audioFocus?.register(.skipForward, for: .reader) { [weak self] in self?.skipForward() }
            audioFocus?.register(.skipBackward, for: .reader) { [weak self] in self?.skip(by: -1) }
            audioFocus?.register(.stop, for: .reader) { [weak self] in self?.stop() }
        }
    }

    #if DEBUG
    @ObservationIgnored private var startedAt: ContinuousClock.Instant?
    private(set) var firstWordDelay: Duration?
    private(set) var previewTimes: (Int, Int)?

    /// An isolated controller with no engine calls, audio focus or position writes.
    func stageSample(_ track: ListenTrack, waiting: [ListenTrack], word: Int) {
        current = track
        queue = waiting
        sentence = track.script.index(at: track.startOffset)
        spoken = word
        speed = 1.25
        previewTimes = (252, 460)
    }
    #endif

    private let engine: any SpeechEngine
    private var restartOnResume = false
    private var playsStandalone = false
    /// The silence where a heading or running head was skipped, before the next sentence starts.
    var gap: Task<Void, Never>?
    static let skippedPause = Duration.milliseconds(450)

    public init(engine: any SpeechEngine) {
        self.engine = engine
        engine.onFinish = { [weak self] in self?.sentenceFinished() }
        engine.onWord = { [weak self] offset in
            guard let self, self.current != nil, !self.isPaused else { return }
            #if DEBUG
            if let start = self.startedAt {
                self.startedAt = nil
                let elapsed = start.duration(to: .now)
                self.firstWordDelay = elapsed
                print("Listen request to first word: \(elapsed)")
            }
            #endif
            self.spoken = offset
            self.publishSummary(updateSystem: false)
        }
        engine.onStatus = { [weak self] in self?.status = $0 }
    }

    /// True while the bar should show: something is playing, or on its way.
    public var isActive: Bool {
        current != nil || opening != nil
    }

    var isPreparing: Bool {
        opening != nil || status == NaturalSpeechEngine.preparingStatus
    }

    /// Shows the bar for something that's still being got ready, and starts the voice loading meanwhile.
    /// Whatever was playing stops, its place saved, and the queue stays, as when one track replaces another.
    public func open(_ id: UUID, title: String) -> Opening {
        if current != nil { stopCurrent() }
        #if DEBUG
        firstWordDelay = nil
        startedAt = .now
        #endif
        let opening = Opening(id: id, title: title)
        self.opening = opening
        engine.warmUp(speakingSoon: true)
        return opening
    }

    /// Plays what was opened, unless it was stopped or something else was opened since.
    public func play(_ track: ListenTrack, opened: Opening) {
        guard opening == opened else { return }
        play(track)
    }

    /// What was opened has nothing to read, so the bar goes again.
    public func cancel(_ opened: Opening) {
        if opening == opened {
            opening = nil
            #if DEBUG
            startedAt = nil
            #endif
        }
    }

    /// Loads the voice ahead of time, for when Listen is likely soon.
    public func warmUp() {
        engine.warmUp(speakingSoon: false)
    }

    public var progress: Double {
        #if DEBUG
        if let (elapsed, remaining) = previewTimes { return Double(elapsed) / Double(elapsed + remaining) }
        #endif
        return current?.script.progress(at: sentence, spoken: spoken) ?? 0
    }

    public func play(_ track: ListenTrack) {
        playsStandalone = false
        opening = nil
        current = track
        sentence = track.script.index(at: track.startOffset)
        audioFocus?.claimFocus(for: .reader)
        speakCurrent()
    }

    /// Plays one standalone track without clearing or advancing into an existing Reader queue.
    public func playSingle(_ track: ListenTrack) {
        stopCurrent()
        playsStandalone = true
        current = track
        sentence = track.script.index(at: track.startOffset)
        audioFocus?.claimFocus(for: .reader)
        speakCurrent()
    }

    /// Plays one that was waiting now. The others keep their order.
    public func playQueued(at index: Int) {
        guard queue.indices.contains(index) else { return }
        play(queue.remove(at: index))
    }

    public func removeQueued(at index: Int) {
        guard queue.indices.contains(index) else { return }
        queue.remove(at: index)
        publishSummary()
    }

    public func enqueue(_ track: ListenTrack) {
        // Explicitly adding Up next while an article plays joins the queue.
        // An untouched standalone article still leaves an old queue alone.
        playsStandalone = false
        queue.append(track)
        if current == nil, opening == nil {
            advanceQueue()
        } else {
            publishSummary()
        }
    }

    public func togglePause() {
        guard current != nil else { return }
        if !isPaused {
            pause()
            return
        }
        audioFocus?.claimFocus(for: .reader)
        if restartOnResume {
            speakCurrent()
        } else {
            isPaused = false
            engine.resume()
            publishSummary()
        }
    }

    private func pause() {
        guard current != nil, !isPaused else { return }
        // Paused in the gap where something was skipped: play starts the sentence.
        if gap != nil {
            gap?.cancel()
            gap = nil
            restartOnResume = true
        }
        isPaused = true
        engine.pause()
        publishSummary()
    }

    private func skipForward() {
        guard let current else { return }
        if sentence + 1 < current.script.sentences.count {
            skip(by: 1)
        } else if !playsStandalone, !queue.isEmpty {
            reportPosition()
            play(queue.removeFirst())
        }
    }

    public func skip(by count: Int) {
        jump(to: sentence + count)
    }

    /// Reads from a sentence, playing if it was paused, because that's what tapping one asks for.
    public func jump(to index: Int) {
        guard let track = current else { return }
        audioFocus?.claimFocus(for: .reader)
        sentence = min(max(0, index), track.script.sentences.count - 1)
        speakCurrent()
    }

    public func setSpeed(_ speed: Double) {
        guard abs(self.speed - speed) > 0.001 else { return }
        self.speed = speed
        settingChanged()
    }

    public func stop() {
        let wasStandalone = playsStandalone
        stopCurrent()
        if !wasStandalone {
            queue = []
        }
    }

    private func stopCurrent(report: Bool = true) {
        #if DEBUG
        startedAt = nil
        #endif
        gap?.cancel()
        gap = nil
        engine.stop()
        engine.prepare(nil)
        if report { reportPosition() }
        current = nil
        opening = nil
        sentence = 0
        isPaused = false
        restartOnResume = false
        playsStandalone = false
        audioFocus?.releaseFocus(for: .reader)
    }

    /// Drops an item that no longer exists, so its text does not stay in memory or keep playing.
    public func remove(_ id: UUID) {
        queue.removeAll { $0.id == id }
        if opening?.id == id { opening = nil }
        guard current?.id == id else {
            publishSummary()
            return
        }
        let wasStandalone = playsStandalone
        stopCurrent(report: false)
        if !wasStandalone { advanceQueue() }
    }

    // A setting only reaches the engine with a new utterance, so the sentence restarts.
    func voiceChanged() { settingChanged() }

    private func settingChanged() {
        guard current != nil else { return }
        if isPaused { restartOnResume = true } else { speakCurrent() }
    }

    private func speakCurrent() {
        gap?.cancel()
        gap = nil
        guard let track = current else { return }
        isPaused = false
        restartOnResume = false
        spoken = 0
        engine.stop()
        reportPosition()
        engine.speak(track.script.sentences[sentence].text, speed: speed)
        let next = sentence + 1 < track.script.sentences.count ? track.script.sentences[sentence + 1].text : nil
        engine.prepare(next)
        publishSummary()
    }

    private func reportPosition() {
        guard let track = current else { return }
        if track.source == nil { onPosition?(track.id, track.script.sentences[sentence].offset) }
    }

    private func sentenceFinished() {
        guard let track = current else { return }
        if isPaused {
            // An utterance can finish while a pause is taking effect.
            restartOnResume = true
            return
        }
        if sentence + 1 < track.script.sentences.count {
            sentence += 1
            guard track.script.sentences[sentence].pauseBefore else {
                speakCurrent()
                return
            }
            // A heading or running head was skipped here, so a short silence takes its place.
            spoken = 0
            reportPosition()
            publishSummary()
            gap = Task { [weak self] in
                try? await Task.sleep(for: Self.skippedPause)
                guard !Task.isCancelled, let self, self.gap != nil else { return }
                self.speakCurrent()
            }
            return
        }
        // Finished, so the next listen starts from the top.
        if track.source == nil { onPosition?(track.id, 0) }
        let wasStandalone = playsStandalone
        current = nil
        sentence = 0
        playsStandalone = false
        if wasStandalone {
            engine.prepare(nil)
            audioFocus?.releaseFocus(for: .reader)
        } else {
            advanceQueue()
        }
    }

    private func advanceQueue() {
        if queue.isEmpty {
            engine.prepare(nil)
            audioFocus?.releaseFocus(for: .reader)
        } else {
            play(queue.removeFirst())
        }
    }

    private func publishSummary(updateSystem: Bool = true) {
        guard let track = current, let audioFocus, audioFocus.activeModule == .reader else { return }
        let subtitle = "Sentence \(sentence + 1) of \(track.script.sentences.count)"
        audioFocus.updateSummary(NowPlayingSummary(
            module: .reader, title: track.title, subtitle: subtitle, badge: .readerListen,
            isPlaying: !isPaused, progress: progress, itemID: track.id, source: track.source,
            canSkipForward: sentence + 1 < track.script.sentences.count || (!playsStandalone && !queue.isEmpty),
            canSkipBackward: sentence > 0
        ))
        #if os(iOS) && canImport(MediaPlayer)
        if updateSystem {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = [
                MPMediaItemPropertyTitle: track.title,
                MPMediaItemPropertyAlbumTitle: subtitle,
                MPNowPlayingInfoPropertyPlaybackRate: isPaused ? 0 : speed
            ]
        }
        #endif
    }
}
