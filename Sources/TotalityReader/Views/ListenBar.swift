import SwiftUI
import TotalityUI

/// The Listen transport. Speech is generated on this device, so text never leaves it to be read.
struct ListenBar: View {
    let listen: ListenController
    /// Called when Read headings changes, so what's playing can be read again the new way.
    var onReadHeadings: () -> Void = {}

    @AppStorage(ReaderItemView.readAlongKey) private var readAlong = false
    @AppStorage(ListenSkips.readHeadingsKey) private var readHeadings = false
    @State private var sleepTimer = ListenSleepTimer()
    @State private var showsVoices = false
    @State private var showsSpeed = false
    @State private var didRestoreSpeed = false

    private let voiceStore = ListenVoiceStore.shared

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text(listen.current?.title ?? listen.opening?.title ?? "")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let remaining = sleepTimer.formattedRemaining {
                    Label(remaining, systemImage: "moon.fill")
                        .font(Typeface.micro)
                        .foregroundStyle(theme.accent.color)
                        .monospacedDigit()
                        .padding(.horizontal, Space.s2)
                        .padding(.vertical, Space.s1)
                        .background(theme.highlight.color, in: Capsule())
                        .accessibilityLabel("Sleep timer \(remaining)")
                }
                if let track = listen.current {
                    // In a long file one sentence is less than a pixel of bar, so this shows it's moving.
                    Text(Self.label(forSentence: listen.sentence, of: track.script.sentences.count))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .monospacedDigit()
                        .accessibilityLabel("Sentence \(Self.label(forSentence: listen.sentence, of: track.script.sentences.count))")
                }
                Button {
                    sleepTimer.cancel()
                    listen.stop()
                } label: {
                    Image(systemName: "xmark")
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(width: Space.s6, height: Space.s6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(listen.isPreparing ? "Cancel preparation" : "Stop listening")
            }

            if listen.isPreparing || voiceStore.naturalFailureNotice != nil || listen.status != nil,
               let status = Self.status(listen) {
                HStack(spacing: Space.s2) {
                    Text(status)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if voiceStore.naturalFailureNotice != nil, !voiceStore.isNaturalStorageFull {
                        Button("Retry") {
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

            // Transport row: Chapter skip, Paragraph skip, Sentence skip, Play/Pause.
            HStack(spacing: 0) {
                if listen.hasChapterBoundaries {
                    compactControl("backward.end.fill", label: "Previous chapter") {
                        listen.skipChapter(by: -1)
                    }
                }
                compactControl("backward.fill", label: "Previous paragraph") {
                    listen.skipParagraph(by: -1)
                }
                compactControl("gobackward", label: "Previous sentence") {
                    listen.skip(by: -1)
                }
                Spacer(minLength: 0)
                if listen.isPreparing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(minWidth: Space.s7, minHeight: Space.s7)
                        .accessibilityLabel("Preparing playback")
                } else {
                    control(listen.isPaused ? "play.fill" : "pause.fill", label: listen.isPaused ? "Play" : "Pause") {
                        listen.togglePause()
                    }
                }
                Spacer(minLength: 0)
                compactControl("goforward", label: "Next sentence") {
                    listen.skip(by: 1)
                }
                compactControl("forward.fill", label: "Next paragraph") {
                    listen.skipParagraph(by: 1)
                }
                if listen.hasChapterBoundaries {
                    compactControl("forward.end.fill", label: "Next chapter") {
                        listen.skipChapter(by: 1)
                    }
                }
            }
            .foregroundStyle(theme.textPrimary.color)

            // Secondary row: Read along, Voice picker, Sleep timer, Headings, and Speed.
            HStack(spacing: Space.s2) {
                readAlongToggle
                voiceButton
                sleepTimerMenu
                headingsButton
                Spacer(minLength: 0)
                speedButton
            }
            .foregroundStyle(theme.textPrimary.color)
        }
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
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

    private func control(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).modifier(TapTarget())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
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

    /// Washed as well as coloured, so on and off don't differ by colour alone.
    private var readAlongToggle: some View {
        Button {
            readAlong.toggle()
        } label: {
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                .foregroundStyle(readAlong ? Theme.current.accent.color : Theme.current.textPrimary.color)
                .modifier(TapTarget())
                .selectionWash(readAlong, in: RoundedRectangle(cornerRadius: Radius.sm))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Read along")
        .accessibilityValue(readAlong ? "On" : "Off")
    }

    private var voiceButton: some View {
        Button {
            showsVoices = true
        } label: {
            Image(systemName: "waveform")
                .foregroundStyle(Theme.current.textPrimary.color)
                .modifier(TapTarget())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Voice")
    }

    private var sleepTimerMenu: some View {
        let theme = Theme.current
        return Menu {
            Section("Sleep timer") {
                ForEach(ListenSleepTimer.timedMinutes, id: \.self) { minutes in
                    Button("\(minutes) minutes") {
                        sleepTimer.start(.minutes(minutes), listen: listen)
                    }
                }
                if listen.hasChapters {
                    Button("End of chapter") {
                        sleepTimer.start(.endOfChapter, listen: listen)
                    }
                }
                if sleepTimer.isActive {
                    Button("Off", role: .destructive) {
                        sleepTimer.start(.off, listen: listen)
                    }
                }
            }
        } label: {
            Image(systemName: sleepTimer.isActive ? "moon.fill" : "moon")
                .foregroundStyle(sleepTimer.isActive ? theme.accent.color : theme.textPrimary.color)
                .modifier(TapTarget())
                .selectionWash(sleepTimer.isActive, in: RoundedRectangle(cornerRadius: Radius.sm))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(sleepTimer.formattedRemaining ?? "Off")
    }

    private var speedButton: some View {
        Button { showsSpeed = true } label: {
            Text(Self.label(forSpeed: listen.speed))
                .font(Typeface.callout)
                .monospacedDigit()
                .modifier(TapTarget())
        }
        .buttonStyle(.plain)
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
        .background(theme.bg.color)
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
            .fill(theme.surfaceSunken.color)
            .frame(height: Space.s1)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(theme.accent.color)
                        // Never narrower than it is tall, or the start of a long file draws as a sliver.
                        .frame(width: max(proxy.size.height, proxy.size.width * min(max(value, 0), 1)))
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Listening progress")
            .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}
