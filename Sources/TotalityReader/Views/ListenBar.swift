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

    init(listen: ListenController, timer: ListenSleepTimer, isFull: Bool = false, onReadHeadings: @escaping () -> Void) {
        self.isFull = isFull
        self.listen = listen
        self.onReadHeadings = onReadHeadings
        _sleepTimer = State(initialValue: timer)
    }

    /// The player's own page: the sentence being read, large controls, and speed, voice and sleep.
    var isFull = false
    private var sampleTimes: (Int, Int)? {
        #if DEBUG
        listen.previewTimes
        #else
        nil
        #endif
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
            if sampleTimes == nil, listen.isPreparing || voiceStore.naturalFailureNotice != nil || (listen.current != nil && listen.status != nil) || listen.current == nil,
               let status = Self.status(listen) {
                HStack(spacing: Space.s2) {
                    if listen.current == nil { ProgressView().controlSize(.mini) }
                    Text(status)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(2)
                    if voiceStore.naturalFailureNotice != nil, !voiceStore.isNaturalStorageFull {
                        Button {
                            voiceStore.retryNaturalVoice()
                            if listen.current != nil {
                                listen.voiceChanged()
                            }
                        } label: {
                            Text("Try again")
                                .font(Typeface.caption.weight(.semibold))
                                .foregroundStyle(theme.accent.color)
                                .touchTarget()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if isFull { sentenceText }

            ListenProgress(value: listen.progress)

            if isFull {
                fullControls
            } else {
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
        }
        .modifier(TransportSurface(full: isFull))
        .modifier(ListenQueueGesture(listen: isFull ? nil : listen))
        .onAppear {
            if !didRestoreSpeed, sampleTimes == nil {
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
            VoicePickerSheet(listen: listen, store: voiceStore, onReadHeadings: onReadHeadings)
        }
        .sheet(isPresented: $showsSpeed) {
            speedSheet
        }
    }

    @ViewBuilder private var sentenceText: some View {
        if let track = listen.current, track.script.sentences.indices.contains(listen.sentence) {
            let previous = listen.sentence > 0 ? track.script.sentences[listen.sentence - 1].text : ""
            let prefix = previous.isEmpty || previous.count > 65 ? "" : previous + " "
            Text(Self.context(prefix, sentence: track.script.sentences[listen.sentence].text, spoken: listen.spoken))
                .font(Typeface.reading(scale: 1))
                .foregroundStyle(Theme.current.textPrimary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, Space.s3)
        }
    }

    /// The sentence with the word being spoken lit. `spoken` counts UTF-16 units into it.
    nonisolated static func word(in sentence: String, at spoken: Int) -> Range<String.Index>? {
        let units = sentence.utf16
        guard spoken >= 0, spoken < units.count,
              let at = units.index(units.startIndex, offsetBy: spoken).samePosition(in: sentence),
              !sentence[at].isWhitespace
        else { return nil }
        let start = sentence[..<at].lastIndex(where: \.isWhitespace).map { sentence.index(after: $0) } ?? sentence.startIndex
        let end = sentence[at...].firstIndex(where: \.isWhitespace) ?? sentence.endIndex
        return start..<end
    }

    private static func context(_ prefix: String, sentence: String, spoken: Int) -> AttributedString {
        var text = AttributedString(prefix)
        text.foregroundColor = Theme.current.textSecondary.color
        text.append(lit(sentence, at: spoken))
        return text
    }

    static func lit(_ sentence: String, at spoken: Int) -> AttributedString {
        var text = AttributedString(sentence)
        if let word = word(in: sentence, at: spoken), let range = Range(word, in: text) {
            text[range].backgroundColor = Theme.current.highlightYellow.color
        }
        return text
    }

    nonisolated static func clock(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private var fullControls: some View {
        VStack(spacing: Space.s4) {
            if let track = listen.current {
                let total = track.estimatedSeconds(speed: listen.speed)
                let elapsed = Int(Double(total) * listen.progress)
                let times = sampleTimes ?? (elapsed, max(0, total - elapsed))
                HStack {
                    Text(Self.clock(times.0))
                    Spacer()
                    Text("\(Self.clock(times.1)) left")
                }
                    .accessibilityHint("Estimated listening time")
                    .font(Typeface.tileDetail)
                    .monospacedDigit()
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
            transportButtons
            HStack(spacing: Space.s3) {
                Menu {
                    Picker("Playback speed", selection: Binding(
                        get: { listen.speed },
                        set: { ListenPreferences.saveSpeed($0); listen.setSpeed($0) }
                    )) {
                        ForEach(ListenPreferences.availableSpeeds, id: \.self) { speed in
                            Text(Self.label(forSpeed: speed)).tag(speed)
                        }
                    }
                } label: { pill(Self.label(forSpeed: listen.speed)) }
                .accessibilityLabel("Playback speed")
                .accessibilityValue(Self.label(forSpeed: listen.speed))
                Button { showsVoices = true } label: { pill("Voice") }
                Menu { sleepChoices } label: { pill(sleepTimer.formattedRemaining ?? "Sleep") }
                    .accessibilityLabel("Sleep timer")
                    .accessibilityValue(sleepTimer.formattedRemaining ?? "Off")
            }
            .menuStyle(.button)
            .buttonStyle(SoftPress())
            if sampleTimes == nil { moreMenu }
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(Theme.current.textPrimary.color)
    }

    private func pill(_ words: String) -> some View {
        Text(words)
            .font(Typeface.callout.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.current.textPrimary.color)
            .frame(maxWidth: .infinity, minHeight: Metric.headerButton)
            .neumorphic(.raised, in: Capsule())
            .contentShape(Capsule())
    }

    @ViewBuilder private var sleepChoices: some View {
        ForEach(ListenSleepTimer.timedMinutes, id: \.self) { minutes in
            Button("\(minutes) minutes", systemImage: "moon") { sleepTimer.start(.minutes(minutes), listen: listen) }
        }
        if listen.hasChapters {
            Button("End of chapter", systemImage: "moon") { sleepTimer.start(.endOfChapter, listen: listen) }
        }
        if sleepTimer.isActive {
            Button("Off", role: .destructive) { sleepTimer.start(.off, listen: listen) }
        }
    }

    private var transportButtons: some View {
        let theme = Theme.current
        let size = isFull ? Space.s7 + Space.s5 : Space.s7
        return HStack(spacing: isFull ? Space.s5 : Space.s2) {
            compactControl(isFull ? "backward.end.fill" : "gobackward", label: "Previous sentence") { listen.skip(by: -1) }
            if listen.isPreparing {
                ProgressView()
                    .frame(width: size, height: size)
                    .accessibilityLabel("Preparing playback")
            } else {
                Button {
                    listen.togglePause()
                } label: {
                    Image(systemName: listen.isPaused ? "play.fill" : "pause.fill")
                        .font(Typeface.headline)
                        .foregroundStyle(theme.accentOn.color)
                        .fixedIcon()
                        .frame(width: size, height: size)
                        .background(theme.accent.color, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(SoftPress())
                .accessibilityLabel(listen.isPaused ? "Play" : "Pause")
            }
            compactControl(isFull ? "forward.end.fill" : "goforward", label: "Next sentence") { listen.skip(by: 1) }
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
                .frame(minWidth: isFull ? Metric.headerButton : Space.s6 + Space.s1, minHeight: isFull ? Metric.headerButton : Space.s7)
                .background { if isFull { Circle().fill(Theme.current.highlight.color) } }
                .touchTarget(gap: Space.s2)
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
            Menu("Sleep timer", systemImage: sleepTimer.isActive ? "moon.fill" : "moon") { sleepChoices }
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
                .touchTarget()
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
            ModuleHeader("Playback speed", backTitle: "Close", onBack: { showsSpeed = false })
            .padding(.bottom, Space.s2)
            PageScroll {
                VStack(spacing: 0) {
                    ForEach(ListenPreferences.availableSpeeds, id: \.self) { speed in
                        let selected = abs(listen.speed - speed) < 0.001
                        Button {
                            ListenPreferences.saveSpeed(speed)
                            listen.setSpeed(speed)
                            showsSpeed = false
                        } label: {
                            HStack(spacing: Space.s2) {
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
            .topScrollFade()
        }
        .foregroundStyle(theme.textPrimary.color)
        .headerPageInsets()
        .background(Backdrop())
        #if os(iOS)
        .halfSheet()
        #else
        .frame(minWidth: 320, idealHeight: 390)
        #endif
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

private struct TransportSurface: ViewModifier {
    let full: Bool
    func body(content: Content) -> some View {
        if full { content }
        else {
            content.padding(.horizontal, Space.s4).padding(.vertical, Space.s3)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        }
    }
}

extension ListenTrack {
    /// Until a voice synthesizes a sentence its exact duration is unknown.
    /// Approximate 150 words per minute, six UTF-16 units per word.
    func estimatedSeconds(speed: Double) -> Int {
        max(1, Int((Double(script.length) / (15 * max(0.5, speed))).rounded()))
    }
}
