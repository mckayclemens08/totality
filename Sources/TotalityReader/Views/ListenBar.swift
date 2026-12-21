import SwiftUI
import TotalityUI

/// The Listen transport. Speech is generated on this device, so text never leaves it to be read.
public struct ListenBar: View {
    let listen: ListenController
    /// Called when Read headings changes, so what's playing can be read again the new way.
    var onReadHeadings: () -> Void

    public init(listen: ListenController, onReadHeadings: @escaping () -> Void = {}) {
        self.listen = listen
        self.onReadHeadings = onReadHeadings
    }

    init(listen: ListenController, timer: ListenSleepTimer, onReadHeadings: @escaping () -> Void) {
        self.listen = listen
        self.onReadHeadings = onReadHeadings
        _sleepTimer = State(initialValue: timer)
    }

    @AppStorage(ReaderItemView.readAlongKey) private var readAlong = false
    @AppStorage(ListenSkips.readHeadingsKey) private var readHeadings = false
    @State private var sleepTimer = ListenSleepTimer()
    @State private var showsVoices = false
    @State private var showsSpeed = false
    @State private var didRestoreSpeed = false

    private let voiceStore = ListenVoiceStore.shared

    public var body: some View {
        let theme = Theme.current
        // The canvas's player (2026-12-03): a thin progress line, then speed, back, a solid play button,
        // forward, and where it's up to. Everything else waits in More.
        VStack(alignment: .leading, spacing: Space.s2) {
            if listen.isPreparing || voiceStore.naturalFailureNotice != nil || (listen.current != nil && listen.status != nil) || listen.current == nil,
               let status = Self.status(listen) {
                HStack(spacing: Space.s2) {
                    if listen.current == nil { ProgressView().controlSize(.mini) }
                    Text(status)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(2)
                    if voiceStore.naturalFailureNotice != nil, !voiceStore.isNaturalStorageFull {
                        Button("Try again") {
                            voiceStore.retryNaturalVoice()
                            if listen.current != nil {
                                listen.setSpeed(listen.speed)
                            }
                        }
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.accent.color)
                        .buttonStyle(.plain)
                    }
                }
            }

            ListenProgress(value: listen.progress)

            HStack(spacing: Space.s1) {
                speedButton
                    .frame(maxWidth: .infinity, alignment: .leading)
                transportButtons
                    .layoutPriority(1)
                positionAndOptions
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .foregroundStyle(theme.textPrimary.color)
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .onAppear {
            if !didRestoreSpeed {
                didRestoreSpeed = true
                ListenPreferences.applySavedSpeed(to: listen)
            }
        }
        .onChange(of: listen.sentence) {
            sleepTimer.observePlayback(listen: listen)
        }
        .onChange(of: listen.current?.id) {
            sleepTimer.observePlayback(listen: listen)
        }
        .sheet(isPresented: $showsVoices) {
            VoicePickerSheet(listen: listen, store: voiceStore)
        }
        .sheet(isPresented: $showsSpeed) {
            speedSheet
        }
    }

    private var transportButtons: some View {
        let theme = Theme.current
        return HStack(spacing: Space.s2) {
            compactControl("gobackward", label: "Previous sentence") { listen.skip(by: -1) }
            if listen.isPreparing {
                ProgressView()
                    .frame(width: Space.s7, height: Space.s7)
                    .accessibilityLabel("Preparing playback")
            } else {
                Button {
                    listen.togglePause()
                } label: {
                    Image(systemName: listen.isPaused ? "play.fill" : "pause.fill")
                        .font(Typeface.headline)
                        .foregroundStyle(theme.accentOn.color)
                        .frame(width: Space.s7, height: Space.s7)
                        .background(theme.accent.color, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel(listen.isPaused ? "Play" : "Pause")
            }
            compactControl("goforward", label: "Next sentence") { listen.skip(by: 1) }
        }
    }

    private var positionAndOptions: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if let remaining = sleepTimer.formattedRemaining {
                Label(remaining, systemImage: "moon.fill")
                    .accessibilityLabel("Sleep timer \(remaining)")
            }
            if let track = listen.current {
                let position = Self.label(forSentence: listen.sentence, of: track.script.sentences.count)
                Text(position)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("Sentence \(position)")
            }
            moreMenu
        }
        .font(Typeface.tileDetail)
        .monospacedDigit()
        .foregroundStyle(Theme.current.textSecondary.color)
    }

    private func compactControl(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(Typeface.callout)
                .frame(minWidth: Space.s6 + Space.s1, minHeight: Space.s7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Read along, the voice, the sleep timer, bigger skips and Stop, kept off the bar itself.
    private var moreMenu: some View {
        Menu {
            Toggle("Read along", systemImage: "text.line.first.and.arrowtriangle.forward", isOn: $readAlong)
            Button("Voice", systemImage: "waveform") { showsVoices = true }
            Toggle("Read headings", systemImage: "textformat.size", isOn: Binding(
                get: { readHeadings },
                set: { readHeadings = $0; onReadHeadings() }
            ))
            Menu("Sleep timer", systemImage: sleepTimer.isActive ? "moon.fill" : "moon") {
                ForEach(ListenSleepTimer.timedMinutes, id: \.self) { minutes in
                    Button("\(minutes) minutes") { sleepTimer.start(.minutes(minutes), listen: listen) }
                }
                if listen.hasChapters {
                    Button("End of chapter") { sleepTimer.start(.endOfChapter, listen: listen) }
                }
                if sleepTimer.isActive {
                    Button("Off", role: .destructive) { sleepTimer.start(.off, listen: listen) }
                }
            }
            Section {
                Button("Previous paragraph", systemImage: "backward.fill") { listen.skipParagraph(by: -1) }
                Button("Next paragraph", systemImage: "forward.fill") { listen.skipParagraph(by: 1) }
                if listen.hasChapterBoundaries {
                    Button("Previous chapter", systemImage: "backward.end.fill") { listen.skipChapter(by: -1) }
                    Button("Next chapter", systemImage: "forward.end.fill") { listen.skipChapter(by: 1) }
                }
            }
            Button(listen.isPreparing ? "Cancel preparation" : "Stop listening", systemImage: "xmark", role: .destructive) {
                sleepTimer.cancel()
                listen.stop()
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(Typeface.callout)
                .frame(minWidth: Metric.headerButton, minHeight: Space.s6)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("More listening options")
    }

    private var speedButton: some View {
        Button { showsSpeed = true } label: {
            Text(Self.label(forSpeed: listen.speed))
                .font(Typeface.caption.weight(.medium))
                .monospacedDigit()
                .fixedSize()
                .padding(.horizontal, Space.s3)
                .frame(height: Space.s6 + Space.s1 / 2)
                .neumorphic(.raised, in: Capsule())
                .frame(minHeight: Space.s7)
                .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel("Playback speed")
        .accessibilityValue(Self.label(forSpeed: listen.speed))
    }

    private var speedSheet: some View {
        let theme = Theme.current
        return VStack(spacing: Space.s2) {
            HStack {
                Text("Playback speed")
                    .font(Typeface.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { showsSpeed = false }
                    .foregroundStyle(theme.accent.color)
                    .modifier(TapTarget())
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(ListenPreferences.availableSpeeds, id: \.self) { speed in
                        let selected = abs(listen.speed - speed) < 0.001
                        Button {
                            ListenPreferences.saveSpeed(speed)
                            listen.setSpeed(speed)
                            showsSpeed = false
                        } label: {
                            HStack {
                                Text(Self.label(forSpeed: speed)).monospacedDigit()
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(theme.accent.color)
                                        .accessibilityHidden(true)
                                }
                            }
                            .font(Typeface.body)
                            .frame(minHeight: Metric.headerButton)
                            .padding(.horizontal, Space.s3)
                            .background(selected ? theme.highlight.color : Color.clear, in: RoundedRectangle(cornerRadius: Radius.sm))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                    }
                }
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .padding(Space.s4)
        .background(Backdrop())
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #else
        .frame(minWidth: 320, idealHeight: 390)
        #endif
    }

    private var headingsButton: some View {
        Button {
            readHeadings.toggle()
            onReadHeadings()
        } label: {
            Image(systemName: "textformat.size")
                .foregroundStyle(readHeadings ? Theme.current.accent.color : Theme.current.textPrimary.color)
                .modifier(TapTarget())
                .selectionWash(readHeadings, in: RoundedRectangle(cornerRadius: Radius.sm))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Read headings")
        .accessibilityValue(readHeadings ? "On" : "Off")
    }

    /// The voice's own word comes first. Before there's a track, the bar says what it's waiting for.
    @MainActor
    static func status(_ listen: ListenController) -> String? {
        listen.status ?? (listen.current == nil && listen.opening != nil ? "Getting the book ready." : nil)
    }

    static func label(forSentence index: Int, of count: Int) -> String {
        "\((index + 1).formatted()) of \(count.formatted())"
    }

    static func label(forSpeed speed: Double) -> String {
        "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
    }
}

private struct TapTarget: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(minWidth: Space.s7, minHeight: Space.s7)
            .contentShape(Rectangle())
    }
}

/// Drawn from tokens so it matches the surface it sits on.
struct ListenProgress: View {
    let value: Double

    var body: some View {
        let theme = Theme.current
        Capsule()
            // A faint line, never a pressed-in groove (canvas, 2026-12-03).
            .fill(theme.textPrimary.color.opacity(Glass.chip * 1.5))
            .frame(height: Space.s1 - Space.hairline)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(theme.textPrimary.color)
                        // Never narrower than it is tall, or the start of a long file draws as a sliver.
                        .frame(width: max(proxy.size.height, proxy.size.width * min(max(value, 0), 1)))
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Listening progress")
            .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}
