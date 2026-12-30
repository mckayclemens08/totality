import SwiftUI
import TotalityCore

/// The one shared Report sheet for Messages, Social, Groups, and Mail (Ruling C5, GAP-60).
/// Always shows all 8 canonical `ReportReason` values and an accurate disclosure.
/// Never sends message, email, or private post bodies.
public struct UnifiedReportSheet: View {
    private let target: ReportTargetKind
    private let onReport: (ReportReason) async -> Bool
    /// Blocks them after the report goes. Nil where there's no one person to block.
    private let onBlock: (() async -> Bool)?
    private let onClose: () -> Void
    @State private var sending = false
    @State private var selected: ReportReason?
    @State private var problem: String?
    @State private var blocksToo = true
    /// The report went, and only the block is left to try again.
    @State private var reported = false

    public init(
        target: ReportTargetKind,
        onReport: @escaping (ReportReason) async -> Bool,
        onBlock: (() async -> Bool)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.target = target
        self.onReport = onReport
        self.onBlock = onBlock
        self.onClose = onClose
    }

    public var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Metric.tileGap) {
                GlassGroup {
                    ForEach(Array(ReportReason.allCases.enumerated()), id: \.element.id) { index, reason in
                        if index > 0 { RowLine() }
                        ChoiceMarkRow(reason.rawValue, isOn: selected == reason) { selected = reason }
                            .disabled(sending || reported)
                    }
                }
                if onBlock != nil {
                    GlassGroup { SwitchRow("Block them too", isOn: $blocksToo).disabled(sending) }
                }
                Text(target.disclosure)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let problem {
                    Text(problem).font(Typeface.callout).foregroundStyle(theme.danger.color)
                }
                HeaderPill(reported ? "Try blocking again" : "Send report", isProminent: true, expands: true, action: send)
                    .disabled(selected == nil || sending)
                    .padding(.top, Space.s2)
            }
            .padding(Space.s4)
        }
        .sheetHeader(target.title, onClose: onClose)
    }

    private func send() {
        guard let selected, !sending else { return }
        Task {
            sending = true
            defer { sending = false }
            problem = nil
            if !reported {
                guard await onReport(selected) else {
                    Haptics.play(.fail)
                    problem = "Couldn’t send the report. Check your connection and try again."
                    return
                }
                reported = true
            }
            if blocksToo, let onBlock, await !onBlock() {
                Haptics.play(.fail)
                problem = "Your report was sent, but they couldn’t be blocked."
                return
            }
            Haptics.play(.send)
            onClose()
        }
    }
}
