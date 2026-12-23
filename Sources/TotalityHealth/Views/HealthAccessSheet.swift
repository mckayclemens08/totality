import SwiftUI
import TotalityUI

/// Which Apple Health types Health may read (mockup screen 3), each chosen on its own with why. iOS then asks
/// in its own sheet, and the person can change it any time in Settings.
struct HealthAccessSheet: View {
    let model: HealthModel
    let onDone: () -> Void
    @State private var chosen: Set<HealthReadKind> = []
    @State private var connecting = false
    @State private var saves = true

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text("Choose each one. iOS then asks in its own sheet; change it any time in Settings › Health.")
                        .font(Typeface.callout.weight(.regular))
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    GlassGroup {
                        ForEach(Array(HealthReadKind.allCases.enumerated()), id: \.element) { index, kind in
                            Toggle(isOn: Binding(
                                get: { chosen.contains(kind) },
                                set: { on in if on { chosen.insert(kind) } else { chosen.remove(kind) } }
                            )) {
                                HStack(spacing: Space.s3) {
                                    Image(systemName: kind.systemImage)
                                        .font(Typeface.callout)
                                        .foregroundStyle(theme.textPrimary.color)
                                        .fixedIcon()
                                        .frame(width: Space.s5)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                        Text(kind.name)
                                            .font(Typeface.callout)
                                            .foregroundStyle(theme.textPrimary.color)
                                        Text(kind.detail)
                                            .font(Typeface.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                            }
                            .tint(theme.accent.color)
                            .padding(.vertical, Space.s3)
                            if index < HealthReadKind.allCases.count - 1 {
                                Divider().overlay(theme.highlight.color)
                            }
                        }
                    }
                    GlassGroup {
                        Toggle(isOn: $saves) {
                            HStack(spacing: Space.s3) {
                                Image(systemName: "square.and.arrow.down")
                                    .font(Typeface.callout)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .fixedIcon()
                                    .frame(width: Space.s5)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                                    Text("Save workouts and food")
                                        .font(Typeface.callout)
                                        .foregroundStyle(theme.textPrimary.color)
                                    Text("Finished workouts, hikes and what you log go to Apple Health")
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                            }
                        }
                        .tint(theme.accent.color)
                        .padding(.vertical, Space.s3)
                    }
                    Text("Read on this iPhone only. Totality never uploads your Apple Health data, and your Health numbers are never public.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: Space.s2) {
                        HeaderPill(connecting ? "Opening Apple Health…" : "Continue", isProminent: true, expands: true) {
                            Task {
                                connecting = true
                                await model.connect(chosen, saves: saves)
                                connecting = false
                                onDone()
                            }
                        }
                        .disabled(connecting || chosen.isEmpty)
                        HeaderPill("Not now", expands: true, action: onDone)
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Read from Apple Health", close: "Close", isCloseDisabled: connecting, onClose: onDone)
        }
        .onAppear {
            chosen = model.chosen
            saves = model.savesToHealth
        }
    }
}
