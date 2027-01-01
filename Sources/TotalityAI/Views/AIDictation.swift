import Foundation
import Observation
#if os(iOS)
import AVFoundation
import Speech
#endif

/// Tap to start and stop on-device dictation. The transcript lands in the composer for review;
/// nothing is asked until the person sends it. Audio never leaves the iPhone: recognition is
/// required to run on the device, and dictation is offered only where that's supported.
@MainActor
@Observable
final class AIDictation {
    private(set) var isListening = false
    private(set) var problem: String?
    /// Counts starts and stops, so an answer that comes late never touches a newer recording.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var heard = false

    #if os(iOS)
    @ObservationIgnored private let recognizer = SFSpeechRecognizer()
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    #endif

    /// Only iPhone Settings can undo a no.
    private(set) var needsSettings = false

    func clearProblem() {
        problem = nil
        needsSettings = false
    }

    #if DEBUG
    func showDeniedMicrophone() {
        problem = "The microphone is off for Totality"
        needsSettings = true
    }
    #endif

    var isAvailable: Bool {
        #if os(iOS)
        recognizer?.supportsOnDeviceRecognition == true
        #else
        false
        #endif
    }

    /// Starts listening. `onText` receives the transcript so far, each time it changes.
    func start(onText: @escaping @MainActor @Sendable (String) -> Void) async {
        #if os(iOS)
        guard !isListening, let recognizer, recognizer.supportsOnDeviceRecognition else { return }
        clearProblem()
        turn += 1
        heard = false
        let mine = turn
        let speech = await Self.speechAccess()
        guard mine == turn else { return }
        guard speech == .authorized else {
            problem = "Speech Recognition is off for Totality"
            needsSettings = true
            return
        }
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard mine == turn else { return }
        guard microphone else {
            problem = "The microphone is off for Totality"
            needsSettings = true
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let engine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            let input = engine.inputNode
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0), block: Self.feeding(request))
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.request = request
            isListening = true
            task = recognizer.recognitionTask(with: request, resultHandler: Self.hearing { [weak self] text, done in
                guard let self, mine == self.turn else { return }
                if let text { onText(text); heard = true }
                guard done else { return }
                // Stopping by hand never gets here, so nothing heard means it failed.
                if !heard { problem = "Dictation couldn't start. Try again." }
                stop()
            })
        } catch {
            problem = "Dictation couldn't start. Try again."
            stop()
        }
        #endif
    }

    // The system calls these back on its own threads. A closure written inside this main-actor class would check
    // for the main thread there and crash, so they're made outside it.
    #if os(iOS)
    private nonisolated static func speechAccess() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    private nonisolated static func feeding(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func hearing(
        _ onWords: @escaping @MainActor @Sendable (String?, Bool) -> Void
    ) -> (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let done = error != nil || result?.isFinal == true
            Task { @MainActor in onWords(text, done) }
        }
    }
    #endif

    func stop() {
        turn += 1
        #if os(iOS)
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        engine = nil
        request = nil
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        isListening = false
    }
}
