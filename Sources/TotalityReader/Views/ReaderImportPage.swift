import SwiftUI
import TotalityUI

/// "Adding 14 files": how far it has got, how many are in, and each one that isn't (importing mockup).
struct ImportPage: View {
    let outcomes: [LibraryImportOutcome]
    let step: LibraryImportStep?
    let isRunning: Bool
    let retry: (LibraryImportOutcome) -> Void
    let onBack: () -> Void
    @State private var showsAdded = false

    static func total(outcomes: [LibraryImportOutcome], step: LibraryImportStep?, isRunning: Bool) -> Int {
        isRunning ? max(step?.total ?? 0, outcomes.count) : outcomes.count
    }

    static func fraction(outcomes: [LibraryImportOutcome], step: LibraryImportStep?, isRunning: Bool) -> Double {
        let total = total(outcomes: outcomes, step: step, isRunning: isRunning)
        guard total > 0 else { return 0 }
        let current = isRunning && step?.index == outcomes.count ? step?.file.fraction ?? 0 : 0
        let added = isRunning ? Double(outcomes.count) : Double(outcomes.filter { $0.failure == nil }.count)
        return min(1, (added + current) / Double(total))
    }

    var body: some View {
        let theme = Theme.current
        let total = Self.total(outcomes: outcomes, step: step, isRunning: isRunning)
        let added = outcomes.filter { $0.failure == nil }
        let failed = outcomes.filter { $0.failure != nil }
        VStack(spacing: Space.s3) {
            ModuleHeader(total == 1 ? "Adding 1 file" : "Adding \(total) files", backTitle: "Back", onBack: onBack)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.surface.color)
                    Capsule().fill(theme.accent.color)
                        .frame(width: geometry.size.width * Self.fraction(outcomes: outcomes, step: step, isRunning: isRunning))
                }
            }
            .frame(height: Space.s1)
            .accessibilityLabel("\(added.count) of \(total) added")
            PageScroll {
                if !outcomes.isEmpty {
                    GlassGroup {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            Button { showsAdded.toggle() } label: {
                                HStack(spacing: Space.s3) {
                                    Image(systemName: "checkmark").foregroundStyle(theme.success.color)
                                    Text("\(added.count) added").font(Typeface.headline)
                                    Spacer(minLength: 0)
                                    Chevron()
                                }
                                .padding(.vertical, Space.s3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SoftPress())
                            .disabled(added.isEmpty)
                            if showsAdded {
                                ForEach(added) { outcome in
                                    Text(outcome.name)
                                        .font(Typeface.callout)
                                        .foregroundStyle(theme.textSecondary.color)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.vertical, Space.s1)
                                }
                            }
                            ForEach(failed) { outcome in
                                RowLine()
                                HStack(spacing: Space.s3) {
                                    Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.danger.color)
                                    VStack(alignment: .leading, spacing: Space.s1) {
                                        Text(outcome.name).font(Typeface.headline)
                                        Text(outcome.failure ?? "")
                                            .font(Typeface.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                    Spacer(minLength: 0)
                                    HeaderPill("Try again") { retry(outcome) }.disabled(isRunning)
                                }
                                .padding(.vertical, Space.s2)
                            }
                        }
                    }
                }
            }
            .topScrollFade()
        }
        .foregroundStyle(theme.textPrimary.color)
        .headerPageInsets()
        .background(Backdrop())
    }
}
