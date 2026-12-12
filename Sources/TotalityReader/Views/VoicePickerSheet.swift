import AVFoundation
import SwiftUI
import TotalityCore
import TotalityUI

/// Selects the on-device voice for Listen (`am_michael` natural voice or any installed system voice)
/// and previews samples locally without network access.
struct VoicePickerSheet: View {
    let listen: ListenController
    var store: ListenVoiceStore = .shared

    @State private var query = ""
    @State private var voices = ListenVoiceOption.availableVoices()
    @State private var preview = VoicePreviewPlayer()
    @Environment(\.dismiss) private var dismiss

    private var naturalVoices: [ListenVoiceOption] {
        filteredVoices.filter(\.isNatural)
    }

    private var systemVoices: [ListenVoiceOption] {
        filteredVoices.filter { !$0.isNatural }
    }

    private var filteredVoices: [ListenVoiceOption] {
        let terms = SearchText.terms(in: query)
        guard !terms.isEmpty else { return voices }
        return voices.filter { option in
            let combined = "\(option.name) \(option.detail) \(option.language)"
            return terms.allSatisfy { SearchText.find($0, in: combined) != nil }
        }
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(spacing: Space.s3) {
                SearchBox("Search voices", text: $query)
                    .padding(.horizontal, Space.s4)

                if let status = preview.status {
                    Text(status)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .padding(.horizontal, Space.s4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if filteredVoices.isEmpty {
                    ReaderMessage(
                        systemImage: "waveform",
                        title: "No matching voices",
                        detail: "Try searching by voice name or language."
                    )
                } else {
                    List {
                        if !naturalVoices.isEmpty {
                            Section {
                                ForEach(naturalVoices) { option in
                                    voiceRow(option, theme: theme)
                                }
                                if let notice = store.naturalFailureNotice {
                                    HStack(spacing: Space.s2) {
                                        Text(notice)
                                            .font(Typeface.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                        Spacer(minLength: 0)
                                        if !store.isNaturalStorageFull {
                                            Button("Try again") {
                                                store.selectVoice(ListenVoiceOption.naturalID)
                                                if listen.current != nil {
                                                    listen.setSpeed(listen.speed)
                                                }
                                            }
                                            .font(Typeface.caption.weight(.semibold))
                                            .foregroundStyle(theme.accent.color)
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .listRowBackground(theme.surface.color)
                                }
                            } header: {
                                Text("Natural voice")
                            } footer: {
                                Text("Runs completely on this device. No audio or text leaves your device.")
                            }
                        }

                        if !systemVoices.isEmpty {
                            Section("Device voices") {
                                ForEach(systemVoices) { option in
                                    voiceRow(option, theme: theme)
                                }
                            }
                        }
                    }
                    #if os(iOS)
                    .listStyle(.insetGrouped)
                    #else
                    .listStyle(.inset)
                    #endif
                    .scrollContentBackground(.hidden)
                }
            }
            .padding(.top, Space.s3)
            .background(Backdrop())
            .navigationTitle("Voices")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onDisappear { preview.stop() }
        }
        .presentationDetents([.medium, .large])
    }

    private func voiceRow(_ option: ListenVoiceOption, theme: Theme) -> some View {
        let isSelected = store.selectedVoiceID == option.id
        let isPreviewing = preview.activeVoiceID == option.id
        return HStack(spacing: Space.s3) {
            Button {
                select(option)
            } label: {
                HStack(spacing: Space.s3) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(Typeface.callout)
                        .foregroundStyle(isSelected ? theme.accent.color : theme.textTertiary.color)
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(option.name)
                            .font(Typeface.body)
                            .foregroundStyle(theme.textPrimary.color)
                        Text(option.detail)
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Button {
                togglePreview(option)
            } label: {
                Label(isPreviewing ? "Stop" : "Preview", systemImage: isPreviewing ? "stop.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .font(Typeface.callout)
                    .foregroundStyle(isPreviewing ? theme.accent.color : theme.textSecondary.color)
                    .frame(width: Space.s6 + Space.s1, height: Space.s6 + Space.s1)
                    .neumorphic(.subtle, in: Circle())
                    .selectionWash(isPreviewing, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPreviewing ? "Stop preview of \(option.name)" : "Preview \(option.name)")
        }
        .listRowBackground(theme.surface.color)
    }

    private func select(_ option: ListenVoiceOption) {
        let changed = store.selectedVoiceID != option.id
        store.selectVoice(option.id)
        if (changed || option.isNatural), listen.current != nil {
            listen.setSpeed(listen.speed)
        }
        dismiss()
    }

    private func togglePreview(_ option: ListenVoiceOption) {
        if preview.activeVoiceID == option.id {
            preview.stop()
            return
        }
        if listen.current != nil, !listen.isPaused {
            listen.togglePause()
        }
        preview.play(option, speed: listen.speed)
    }
}

/// Plays short local on-device voice samples for `VoicePickerSheet`.
@MainActor
@Observable
final class VoicePreviewPlayer {
    static let sampleLine = "The harbor lights came on at dusk, and the water turned dark."

    private(set) var activeVoiceID: String?
    private(set) var status: String?

    @ObservationIgnored private var systemEngine: SystemSpeechEngine?
    @ObservationIgnored private var naturalEngine: NaturalSpeechEngine?

    func play(_ option: ListenVoiceOption, speed: Double) {
        stop()
        status = nil
        activeVoiceID = option.id

        if option.isNatural {
            #if targetEnvironment(simulator)
            activeVoiceID = nil
            status = "Michael requires a real iPhone (Apple Neural Engine); Simulator uses system voices."
            #else
            if #available(iOS 18, macOS 15, *),
               let pack = Bundle.main.url(forResource: "Voice", withExtension: nil),
               let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                   .appendingPathComponent("Voices", isDirectory: true) {
                let natural = NaturalSpeechEngine(
                    synthesizer: KokoroSynthesizer(pack: pack, directory: directory),
                    output: EngineVoiceOutput()
                )
                natural.onFinish = { [weak self] in
                    self?.activeVoiceID = nil
                }
                natural.onStatus = { [weak self] message in
                    self?.status = message
                }
                natural.onFailure = { [weak self] _, notice in
                    self?.status = notice ?? "Michael couldn't play this sample."
                    self?.activeVoiceID = nil
                }
                naturalEngine = natural
                natural.speak(Self.sampleLine, speed: speed)
            } else {
                activeVoiceID = nil
                status = "Michael's voice pack isn't included in this build."
            }
            #endif
            return
        }

        let system = SystemSpeechEngine()
        system.voiceIdentifier = option.id
        system.onFinish = { [weak self] in
            self?.activeVoiceID = nil
        }
        systemEngine = system
        system.speak(Self.sampleLine, speed: speed)
    }

    func stop() {
        systemEngine?.stop()
        systemEngine = nil
        naturalEngine?.stop()
        naturalEngine = nil
        activeVoiceID = nil
    }
}
