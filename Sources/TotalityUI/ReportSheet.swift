import SwiftUI
import TotalityCore

/// The one shared Report sheet for Messages, Social, Groups, and Mail (Ruling C5, GAP-60).
/// Always shows all 8 canonical `ReportReason` values and an accurate disclosure.
/// Never sends message, email, or private post bodies.
public struct UnifiedReportSheet: View {
    private let target: ReportTargetKind
    private let onReport: (ReportReason) async -> Bool
    private let onClose: () -> Void
    @State private var sending = false
    @State private var selected: ReportReason?
    @State private var failed = false

    public init(
        target: ReportTargetKind,
        onReport: @escaping (ReportReason) async -> Bool,
        onClose: @escaping () -> Void
    ) {
        self.target = target
        self.onReport = onReport
        self.onClose = onClose
    }

    public var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s4) {
            ModuleHeader(target.title, backTitle: "Close", onBack: onClose)
            Text(target.disclosure)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if failed {
                StateBanner("Couldn’t send report", systemImage: "exclamationmark.triangle", detail: "Check your connection and try again.", isProblem: true) {
                    EmptyView()
                }
            }
            PageScroll {
                VStack(spacing: 0) {
                    ForEach(Array(ReportReason.allCases.enumerated()), id: \.element.id) { index, reason in
                        if index > 0 {
                            Divider().overlay(theme.line.color)
                        }
                        Button {
                            selected = reason
                        } label: {
                            HStack(spacing: Space.s3) {
                                Text(reason.rawValue)
                                    .font(Typeface.body)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Circle()
                                    .strokeBorder(selected == reason ? theme.accent.color : theme.textTertiary.color, lineWidth: 1.5)
                                    .background {
                                        if selected == reason {
                                            Circle().fill(theme.accent.color)
                                        }
                                    }
                                    .overlay {
                                        if selected == reason {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(theme.accentOn.color)
                                        }
                                    }
                                    .frame(width: Metric.choiceMark, height: Metric.choiceMark)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, Space.s3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SoftPress())
                        .disabled(sending)
                        .accessibilityLabel(reason.rawValue)
                        .accessibilityAddTraits(selected == reason ? .isSelected : [])
                    }
                }
                .padding(.horizontal, Space.s4)
                .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            }
            .topScrollFade()

            HeaderPill("Send report", isProminent: true, expands: true) {
                guard let selected else { return }
                Task {
                    sending = true
                    failed = false
                    let ok = await onReport(selected)
                    sending = false
                    if ok {
                        Haptics.play(.send)
                        onClose()
                    } else {
                        Haptics.play(.fail)
                        failed = true
                    }
                }
            }
            .disabled(selected == nil || sending)
        }
        .headerPageInsets()
        .background(Backdrop().ignoresSafeArea())
    }
}
