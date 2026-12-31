import SwiftUI
import TotalityUI

/// A new timer, or a preset being changed: name, length, sound, and whether to keep it. Saving and
/// removing a preset never start a timer.
struct TimerSheet: View {
    let model: ClockModel
    let preset: TimerPreset?
    let onDone: () -> Void
    @State private var name: String
    @State private var hours: Int
    @State private var minutes: Int
    @State private var seconds: Int
    @State private var sound: ClockSound
    @State private var keeps: Bool
    /// A preset's length shows big until it's tapped. A new timer's wheels are there at once.
    @State private var showsWheels: Bool

    init(model: ClockModel, preset: TimerPreset?, keeps: Bool = false, onDone: @escaping () -> Void) {
        self.model = model
        self.preset = preset
        self.onDone = onDone
        let total = preset?.seconds ?? 300
        _name = State(initialValue: preset?.name ?? "")
        _hours = State(initialValue: total / 3600)
        _minutes = State(initialValue: total % 3600 / 60)
        _seconds = State(initialValue: total % 60)
        _sound = State(initialValue: preset?.sound ?? .standard)
        _keeps = State(initialValue: preset != nil || keeps)
        _showsWheels = State(initialValue: preset == nil)
    }

    private var total: Int { hours * 3600 + minutes * 60 + seconds }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    Text("Name").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    TextField("Name", text: $name, prompt: .prompt("Name, like Tea"))
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .raisedField()
                    Button { showsWheels.toggle() } label: {
                        Text(ClockMath.duration(TimeInterval(total)))
                            .font(Typeface.heroNumber)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.4)
                            .foregroundStyle(theme.textPrimary.color)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("Length, \(ClockMath.length(total))")
                    .accessibilityHint("Change the length")
                    if showsWheels {
                        HStack(spacing: 0) {
                            wheel("Hours", $hours, 0..<24, "h")
                            wheel("Minutes", $minutes, 0..<60, "min")
                            wheel("Seconds", $seconds, 0..<60, "s")
                        }
                        .itemCard()
                    }
                    GlassGroup {
                        VStack(spacing: 0) {
                            NavigationLink {
                                SoundPicker(model: model, sound: $sound)
                            } label: {
                                ClockValueRow(label: "Sound", value: model.soundName(sound))
                            }
                            Divider()
                            Toggle("Keep as a preset", isOn: $keeps)
                                .frame(minHeight: Metric.headerButton)
                                .padding(.vertical, Space.s1)
                        }
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                    }
                    if model.ringsAsAlarm {
                        Text("Timers ring through silent mode and Focus.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    ClockButton(title: "Start", isProminent: true, action: start)
                        .disabled(total == 0)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Timer", onClose: onDone) {
                if preset != nil || keeps {
                    HeaderButton("Save preset", systemImage: "checkmark", action: save)
                        .disabled(total == 0)
                }
            }
        }
        .tint(theme.accent.color)
        .halfSheet()
    }

    private func start() {
        let (length, label, ring) = (total, name, sound)
        Task {
            await keepChoice()
            await model.startTimer(seconds: length, label: label, sound: ring)
        }
        onDone()
    }

    private func save() {
        Task { await keepChoice() }
        onDone()
    }

    private func keepChoice() async {
        if let preset {
            if keeps {
                await model.updatePreset(preset.id, name: name, seconds: total, sound: sound)
            } else {
                await model.removePreset(preset.id)
            }
        } else if keeps {
            await model.addPreset(name: name, seconds: total, sound: sound)
        }
    }

    private func wheel(_ name: String, _ value: Binding<Int>, _ range: Range<Int>, _ unit: String) -> some View {
        Picker(name, selection: value) {
            ForEach(range, id: \.self) { Text("\($0) \(unit)").tag($0) }
        }
        #if os(iOS)
        .pickerStyle(.wheel)
        #endif
        .frame(maxWidth: .infinity)
    }
}
