import AVFoundation
import Foundation
import Observation

/// A locally available on-device voice for Listen (`am_michael` neural voice or an installed `AVSpeechSynthesisVoice`).
public struct ListenVoiceOption: Identifiable, Equatable, Sendable {
    public static let naturalID = "natural.am_michael"
    public static let naturalVoiceKey = "am_michael"

    public let id: String
    public let name: String
    public let detail: String
    public let isNatural: Bool
    public let language: String

    public static var isNaturalSupported: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        if #available(iOS 18, macOS 15, *) { return true }
        return false
        #endif
    }

    public static var isNaturalPackBundled: Bool {
        Bundle.main.url(forResource: "Voice", withExtension: nil) != nil
    }

    public static var naturalOption: ListenVoiceOption {
        ListenVoiceOption(
            id: naturalID,
            name: "Michael (\(naturalVoiceKey))",
            detail: "On-device neural voice",
            isNatural: true,
            language: "en-US"
        )
    }

    public static func availableVoices(
        includeNatural: Bool = isNaturalSupported,
        systemVoices: [AVSpeechSynthesisVoice] = AVSpeechSynthesisVoice.speechVoices()
    ) -> [ListenVoiceOption] {
        var options: [ListenVoiceOption] = []
        if includeNatural {
            options.append(naturalOption)
        }
        let preferredLang = Locale.current.language.languageCode?.identifier ?? "en"
        var seen: Set<String> = []
        let mapped: [ListenVoiceOption] = systemVoices.compactMap { voice in
            guard seen.insert(voice.identifier).inserted else { return nil }
            let localeName = Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
            let qualityLabel: String = switch voice.quality {
            case .premium: "Premium"
            case .enhanced: "Enhanced"
            default: "Standard"
            }
            return ListenVoiceOption(
                id: voice.identifier,
                name: voice.name,
                detail: "\(localeName) · \(qualityLabel)",
                isNatural: false,
                language: voice.language
            )
        }
        .sorted { lhs, rhs in
            let lPref = lhs.language.hasPrefix(preferredLang)
            let rPref = rhs.language.hasPrefix(preferredLang)
            if lPref != rPref { return lPref }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        options.append(contentsOf: mapped)
        return options
    }
}

/// Shared local voice preference and status coordinator so `VoicePickerSheet` and `ListenBar` can
/// switch voices or retry natural voice loading without modifying `ListenController.swift`.
@MainActor
@Observable
public final class ListenVoiceStore {
    public static let shared = ListenVoiceStore()
    public static let voiceIDKey = "reader.listen.voiceID"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var activeVoices: [WeakVoices] = []

    private final class WeakVoices {
        weak var value: ListenVoices?
        init(_ value: ListenVoices) { self.value = value }
    }

    public var selectedVoiceID: String {
        didSet {
            defaults.set(selectedVoiceID, forKey: Self.voiceIDKey)
            for box in activeVoices {
                box.value?.applySelectedVoice(selectedVoiceID)
            }
        }
    }

    public private(set) var naturalFailureNotice: String?
    public private(set) var isNaturalStorageFull = false

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.string(forKey: Self.voiceIDKey)
        if let stored, !stored.isEmpty {
            self.selectedVoiceID = stored
        } else {
            self.selectedVoiceID = ListenVoiceOption.naturalID
        }
    }

    func attach(_ voices: ListenVoices) {
        activeVoices.removeAll { $0.value == nil || $0.value === voices }
        activeVoices.append(WeakVoices(voices))
        voices.applySelectedVoice(selectedVoiceID)
    }

    public func selectVoice(_ id: String) {
        selectedVoiceID = id
        if id == ListenVoiceOption.naturalID {
            retryNaturalVoice()
        }
    }

    public func retryNaturalVoice() {
        activeVoices.removeAll { $0.value == nil }
        for box in activeVoices {
            box.value?.retryNaturalVoice()
        }
    }

    func recordNaturalFailure(_ notice: String, storageFull: Bool) {
        naturalFailureNotice = notice
        isNaturalStorageFull = storageFull
    }

    func clearNaturalFailure() {
        naturalFailureNotice = nil
        isNaturalStorageFull = false
    }
}

/// Listen's voice: the natural one (`am_michael`), with installed local system voices as backup and
/// selectable alternatives. Transient natural load errors can be retried cleanly without restarting.
@MainActor
public final class ListenVoices: SpeechEngine {
    public var onFinish: (() -> Void)?
    public var onWord: ((Int) -> Void)?
    public var onStatus: ((String?) -> Void)?

    private let system: any SpeechEngine
    private let natural: NaturalSpeechEngine?
    private let store: ListenVoiceStore
    private var speaking: (any SpeechEngine)?
    private var speed = 1.0
    /// Avoids retrying a failed voice on every sentence during playback; cleared on explicit retry or new item.
    private var naturalFailed = false
    private var naturalStorageFull = false

    public convenience init() {
        var natural: NaturalSpeechEngine?
        #if !targetEnvironment(simulator)
        if #available(iOS 18, macOS 15, *), let pack = Bundle.main.url(forResource: "Voice", withExtension: nil),
           let directory = Self.voiceDirectory() {
            natural = NaturalSpeechEngine(
                synthesizer: KokoroSynthesizer(pack: pack, directory: directory),
                output: EngineVoiceOutput()
            )
        }
        #endif
        self.init(system: SystemSpeechEngine(), natural: natural, store: .shared)
    }

    init(
        system: any SpeechEngine,
        natural: NaturalSpeechEngine?,
        store: ListenVoiceStore? = nil
    ) {
        self.system = system
        self.natural = natural
        self.store = store ?? ListenVoiceStore(defaults: UserDefaults(suiteName: "ListenVoices-\(UUID().uuidString)")!)
        let engines: [any SpeechEngine] = natural.map { [system, $0] } ?? [system]
        for engine in engines {
            engine.onFinish = { [weak self] in self?.onFinish?() }
            engine.onWord = { [weak self] in self?.onWord?($0) }
            engine.onStatus = { [weak self] in self?.onStatus?($0) }
        }
        natural?.onFailure = { [weak self] text, notice in self?.fellBack(text, notice: notice) }
        self.store.attach(self)
    }

    private var usesNaturalVoice: Bool {
        store.selectedVoiceID == ListenVoiceOption.naturalID && natural != nil
    }

    func applySelectedVoice(_ id: String) {
        if let systemEngine = system as? SystemSpeechEngine {
            systemEngine.voiceIdentifier = (id == ListenVoiceOption.naturalID) ? nil : id
        }
        if id != ListenVoiceOption.naturalID {
            onStatus?(nil)
        }
    }

    /// Retries loading the natural voice after a transient failure without requiring an app restart.
    public func retryNaturalVoice() {
        guard !naturalStorageFull else { return }
        naturalFailed = false
        natural?.resetTransientFailure()
        store.clearNaturalFailure()
        onStatus?(nil)
        natural?.warmUp(speakingSoon: true)
    }

    public func speak(_ text: String, speed: Double) {
        self.speed = speed
        if let natural, usesNaturalVoice, !naturalFailed {
            speaking = natural
            natural.speak(text, speed: speed)
        } else {
            if let systemEngine = system as? SystemSpeechEngine {
                systemEngine.voiceIdentifier = (store.selectedVoiceID == ListenVoiceOption.naturalID) ? nil : store.selectedVoiceID
            }
            speaking = system
            system.speak(text, speed: speed)
        }
    }

    public func prepare(_ text: String?) {
        guard usesNaturalVoice, !naturalFailed else { return }
        natural?.prepare(text)
    }

    public func warmUp(speakingSoon: Bool) {
        guard usesNaturalVoice else { return }
        if speakingSoon, naturalFailed, !naturalStorageFull {
            naturalFailed = false
            natural?.resetTransientFailure()
            store.clearNaturalFailure()
            onStatus?(nil)
        }
        guard !naturalFailed else { return }
        natural?.warmUp(speakingSoon: speakingSoon)
    }

    public func pause() {
        speaking?.pause()
    }

    public func resume() {
        speaking?.resume()
    }

    public func stop() {
        system.stop()
        natural?.stop()
        speaking = nil
    }

    /// Listening carries on in the system voice, because a failed voice shouldn't end the book. Text
    /// the voice can't read, like a lone bullet, only sends that text there.
    private func fellBack(_ text: String, notice: String?) {
        if let notice {
            naturalFailed = true
            naturalStorageFull = notice.localizedCaseInsensitiveContains("Storage")
            store.recordNaturalFailure(notice, storageFull: naturalStorageFull)
            onStatus?(notice)
        }
        if let systemEngine = system as? SystemSpeechEngine {
            systemEngine.voiceIdentifier = (store.selectedVoiceID == ListenVoiceOption.naturalID) ? nil : store.selectedVoiceID
        }
        speaking = system
        system.speak(text, speed: speed)
    }

    private nonisolated static func voiceDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Voices", isDirectory: true)
    }
}
