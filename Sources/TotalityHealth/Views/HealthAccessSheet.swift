import SwiftUI
import TotalityUI

/// Apple Health (mockup "ahealth"): what is saved there, and which types Health may read, each on its own.
/// Until Apple Health is connected, Continue shows iOS's sheet; after that each switch applies at once.
struct HealthAccessSheet: View {
    let model: HealthModel
    let onDone: () -> Void
    @State private var chosen: Set<HealthReadKind> = []
    @State private var saving: Set<HealthSaveKind> = []
    @State private var connecting = false

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    GlassGroup {
                        ForEach(Array(HealthSaveKind.allCases.enumerated()), id: \.element) { index, kind in
                            if index > 0 { Divider().overlay(theme.highlight.color) }
                            toggle(kind.title, isOn: Binding(
                                get: { model.connected ? model.saving.contains(kind) : saving.contains(kind) },
                                set: { on in
                                    if model.connected {
                                        Task { await model.setSaving(kind, on) }
                                    } else if on {
                                        saving.insert(kind)
                                    } else {
                                        saving.remove(kind)
                                    }
                                }
                            ))
                        }
                    }
                    SectionLabel("Read")
                    GlassGroup {
                        ForEach(Array(HealthReadKind.allCases.enumerated()), id: \.element) { index, kind in
                            if index > 0 { Divider().overlay(theme.highlight.color) }
                            toggle(kind.name, isOn: Binding(
                                get: { model.connected ? model.chosen.contains(kind) : chosen.contains(kind) },
                                set: { on in
                                    if model.connected {
                                        Task { await model.setReading(kind, on) }
                                    } else if on {
                                        chosen.insert(kind)
                                    } else {
                                        chosen.remove(kind)
                                    }
                                }
                            ))
                        }
                    }
                    Text("What we read from Apple Health never leaves this iPhone.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.connected {
                        HeaderPill(connecting ? "Opening Apple Health…" : "Continue", isProminent: true, expands: true) {
                            Task {
                                connecting = true
                                await model.connect(chosen, saving: saving)
                                connecting = false
                                onDone()
                            }
                        }
                        .disabled(connecting || (chosen.isEmpty && saving.isEmpty))
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Apple Health", isCloseDisabled: connecting, onClose: onDone)
        }
        .onAppear {
            chosen = model.chosen
            saving = model.saving
        }
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(Typeface.callout)
            .tint(Theme.current.accent.color)
            .padding(.vertical, Space.s3)
    }
}
