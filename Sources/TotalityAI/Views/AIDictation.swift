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

    #if os(iOS)
    @ObservationIgnored private let recognizer = SFSpeechRecognizer()
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    #endif

    var isAvailable: Bool {
        #if os(iOS)
        recognizer?.supportsOnDeviceRecognition == true
        #else
        false
        #endif
    }

    /// Starts listening. `onText` receives the transcript so far, each time it changes.
    func start(onText: @escaping @MainActor (String) -> Void) async {
        #if os(iOS)
        guard !isListening, let recognizer, recognizer.supportsOnDeviceRecognition else { return }
        problem = nil
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else {
            problem = "Allow Speech Recognition for Totality in Settings to dictate."
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            problem = "Allow the microphone for Totality in Settings to dictate."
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
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.request = request
            isListening = true
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let done = error != nil || result?.isFinal == true
                Task { @MainActor in
                    if let text { onText(text) }
                    if done { self?.stop() }
                }
            }
        } catch {
            problem = "Dictation couldn't start. Try again."
            stop()
        }
        #endif
    }

    func stop() {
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
