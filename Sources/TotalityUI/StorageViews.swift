import SwiftUI
import TotalityCore

/// Settings' Storage section matching the approved mockup (ACC-11, GAP-73):
/// one unified total, a segmented bar by module, on-device breakdown, and a safe cache-clear action.
public struct StorageSection: View {
    let model: StorageModel
    var onClearCache: (() async -> Void)? = nil
    @State private var cacheBytes = URLCache.shared.currentDiskUsage
    @State private var confirmingClear = false
    @State private var clearedNotice: ToastNotice?
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(model: StorageModel, onClearCache: (() async -> Void)? = nil) {
        self.model = model
        self.onClearCache = onClearCache
    }

    public var body: some View {
        let theme = Theme.current
        let total = model.combinedQuota
        let colors = [theme.pine.color, theme.blue.color]
        let cloudBreakdown = Self.breakdown(for: model)
        let localTotal = model.parts.reduce(0) { $0 + $1.bytes }

        VStack(alignment: .leading, spacing: Metric.tileGap) {
            // Approved `storage-light.jpg`: one total, one segmented meter, module breakdown, and one on-device total.
            VStack(alignment: .leading, spacing: Space.s3) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(total.map { StorageQuota.bytes($0.used) } ?? "–")
                            .font(.custom("Geist", size: 38, relativeTo: .largeTitle).weight(.light))
                            .foregroundStyle(theme.textPrimary.color)
                            .monospacedDigit()
                        if let total {
                            Text("of \(StorageQuota.bytes(total.limit))")
                                .font(Typeface.body)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                        Text(total.map { StorageQuota.bytes($0.used) } ?? "–")
                            .font(.custom("Geist", size: 38, relativeTo: .largeTitle).weight(.light))
                            .foregroundStyle(theme.textPrimary.color)
                            .monospacedDigit()
                        Spacer(minLength: 0)
                        if let total {
                            Text("of \(StorageQuota.bytes(total.limit))")
                                .font(Typeface.body)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                }
                SegmentedStorageTrack(
                    parts: cloudBreakdown,
                    limit: max(total?.limit ?? 0, cloudBreakdown.reduce(0) { $0 + $1.bytes }),
                    colors: colors
                )
            }
            .itemCard()

            StorageBreakdownCard(parts: cloudBreakdown, colors: colors)

            GlassGroup {
                HStack {
                    Text("Kept on this iPhone")
                        .font(Typeface.tileRow.weight(.semibold))
                        .foregroundStyle(theme.textPrimary.color)
                    Spacer(minLength: Space.s2)
                    Text(StorageQuota.bytes(localTotal))
                        .font(Typeface.body)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(.vertical, Space.s2)
                ForEach(model.parts.filter { $0.bytes > 0 }) { part in
                    HStack {
                        Text(part.name)
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textSecondary.color)
                        Spacer(minLength: Space.s2)
                        Text(StorageQuota.bytes(part.bytes))
                            .font(Typeface.callout)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .padding(.vertical, Space.s1)
                }
            }

            if onClearCache != nil && cacheBytes > 0 {
                GlassGroup {
                    Button {
                        confirmingClear = true
                    } label: {
                        HStack(spacing: Space.s3) {
                            Text("Clear cached downloads")
                                .font(Typeface.body)
                                .foregroundStyle(theme.textPrimary.color)
                            Spacer(minLength: 0)
                            Text(StorageQuota.bytes(cacheBytes))
                                .font(Typeface.callout)
                                .monospacedDigit()
                                .foregroundStyle(theme.textSecondary.color)
                            Chevron()
                        }
                        .padding(.vertical, Space.s2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .task { await model.keepCurrent() }
        .toastNotice($clearedNotice)
        .confirmationDialog(
            "Clear cached downloads?",
            isPresented: $confirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear cache", role: .destructive) {
                Task {
                    await onClearCache?()
                    cacheBytes = URLCache.shared.currentDiskUsage
                    await model.refresh()
                    clearedNotice = ToastNotice(message: "Cleared cached downloads")
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only temporary network downloads are removed. Unsynced and local-only files stay safe.")
        }
    }

    /// Cloud usage segments strictly from server quotas so the breakdown always matches the hero total (ACC-11).
    /// Sealed store totals cannot be split by module on the server because content is encrypted before upload.
    static func breakdown(for model: StorageModel) -> [StoragePart] {
        var parts: [StoragePart] = []
        if let sealed = model.sealed.quota {
            parts.append(StoragePart(name: "Photos, Reader & Music", bytes: sealed.used))
        }
        if let mail = model.mailbox?.quota {
            parts.append(StoragePart(name: "Mail", bytes: mail.used))
        }
        return parts
    }
}

private struct StorageBreakdownCard: View {
    let parts: [StoragePart]
    let colors: [Color]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        GlassGroup {
            ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        HStack(spacing: Space.s2) {
                            Circle()
                                .fill(colors[index % colors.count])
                                .frame(width: 10, height: 10)
                                .accessibilityHidden(true)
                            Text(part.name)
                                .font(Typeface.tileRow.weight(.semibold))
                                .foregroundStyle(theme.textPrimary.color)
                        }
                        Text(StorageQuota.bytes(part.bytes))
                            .font(Typeface.body)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, Space.s2)
                } else {
                    HStack(spacing: Space.s3) {
                        Circle()
                            .fill(colors[index % colors.count])
                            .frame(width: 10, height: 10)
                            .accessibilityHidden(true)
                        Text(part.name)
                            .font(Typeface.tileRow.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: Space.s2)
                        Text(StorageQuota.bytes(part.bytes))
                            .font(Typeface.body)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .padding(.vertical, Space.s2)
                }
            }
        }
    }
}

private struct SegmentedStorageTrack: View {
    let parts: [StoragePart]
    let limit: Int
    let colors: [Color]

    var body: some View {
        let theme = Theme.current
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.chip.color)
                if limit > 0, !parts.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                            let share = min(1, Double(part.bytes) / Double(limit))
                            if share > 0 {
                                Rectangle()
                                    .fill(colors[index % colors.count])
                                    .frame(width: proxy.size.width * share)
                            }
                        }
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: Space.s3)
        .accessibilityHidden(true)
    }
}

/// One allowance: its name, "4.2 GB of 20 GB", a raised track with the used part filled, and a warning
/// once it's nearly full.
struct StorageBar: View {
    let title: String
    let meter: StorageMeter

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            SideBySide(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text(title)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textPrimary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let quota = meter.quota {
                    Text(quota.line)
                        .font(Typeface.caption)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            StorageTrack(fraction: meter.quota?.fraction, level: meter.quota?.level ?? .fine)
            if let note {
                Text(note.text)
                    .font(Typeface.caption)
                    .foregroundStyle(note.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibility)
        .padding(Space.s4)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }

    private var note: (text: String, color: Color)? {
        let theme = Theme.current
        switch meter {
        case .loading:
            return nil
        case .failed(let reason):
            return (reason, theme.textSecondary.color)
        case .lastKnown(_, let at):
            return ("Offline. This is from \(at.formatted(date: .abbreviated, time: .shortened)).", theme.textSecondary.color)
        case .current(let quota):
            switch quota.level {
            case .fine: return nil
            case .nearlyFull: return ("Nearly full. Delete what you don't need to make room.", theme.textPrimary.color)
            case .almostFull: return ("Almost full. New things may not save until you make room.", theme.danger.color)
            }
        }
    }

    private var accessibility: String {
        guard let quota = meter.quota else { return "\(title), loading" }
        return "\(title), \(quota.line) used, \(Int((quota.fraction * 100).rounded())) percent"
    }
}

struct StorageTrack: View {
    let fraction: Double?
    let level: StorageQuota.Level
    @State private var pulsing = false

    var body: some View {
        let theme = Theme.current
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.highlight.color)
                if let fraction {
                    Capsule()
                        .fill(fill)
                        .frame(width: max(fraction > 0 ? Space.s3 : 0, geometry.size.width * fraction))
                } else {
                    Capsule()
                        .fill(theme.surface.color)
                        .opacity(pulsing ? 0.9 : 0.3)
                        .onAppear {
                            withMotion(Motion.pulse) { pulsing = true }
                        }
                }
            }
        }
        .frame(height: Space.s3)
        .motion(Motion.smooth, value: fraction)
        .motion(Motion.smooth, value: level)
    }

    private var fill: Color {
        let theme = Theme.current
        switch level {
        case .fine: return theme.textTertiary.color
        case .nearlyFull: return theme.accent.color
        case .almostFull: return theme.danger.color
        }
    }
}

/// Each module's share on this device, with optional colour dots matching the segmented bar above.
struct StorageBreakdown: View {
    let parts: [StoragePart]
    var colors: [Color] = []

    var body: some View {
        let theme = Theme.current
        let palette = colors.isEmpty ? [theme.gold.color, theme.pine.color, theme.plum.color, theme.blue.color] : colors
        GlassGroup {
            SectionLabel("On this device")
                .padding(.top, Space.s2)
            ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                HStack(spacing: Space.s3) {
                    Circle()
                        .fill(palette[index % palette.count])
                        .frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                    Text(part.name)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    Spacer(minLength: Space.s2)
                    Text(StorageQuota.bytes(part.bytes))
                        .font(Typeface.body)
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(.vertical, Space.s2)
            }
        }
    }
}
