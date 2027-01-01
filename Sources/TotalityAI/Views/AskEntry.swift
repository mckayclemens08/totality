import SwiftUI
import TotalityCore
import TotalityUI

/// Wraps the suggestion pills onto as many lines as they need.
struct AskFlow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, place(subviews, width: bounds.width).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += row + Space.s2
                row = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + Space.s2
            row = max(row, size.height)
            widest = max(widest, x - Space.s2)
        }
        return (CGSize(width: widest, height: y + row), frames)
    }
}

/// Earlier conversations, newest on top. Swipe or hold one to delete it. Nothing shows when there are none.
struct AskEarlierList: View {
    let threads: [AskThread]
    let onNew: () -> Void
    let onOpen: (AskThread) -> Void
    let onDelete: (AskThread) -> Void

    var body: some View {
        let theme = Theme.current
        if !threads.isEmpty {
            VStack(alignment: .leading, spacing: Space.s3) {
                HStack {
                    Text("Earlier")
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: onNew) {
                        Text("New").font(Typeface.callout.weight(.semibold))
                            .foregroundStyle(theme.textPrimary.color)
                            .touchTarget()
                    }
                    .buttonStyle(SoftPress())
                    .accessibilityLabel("New thread")
                }
                LazyVStack(spacing: 0) {
                    ForEach(threads) { thread in
                        if thread.id != threads.first?.id { Divider() }
                        row(thread)
                    }
                }
                .padding(.horizontal, Space.s4)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
            }
        }
    }

    private func row(_ thread: AskThread) -> some View {
        let theme = Theme.current
        let open = RowAction("Open", systemImage: "bubble.left") { onOpen(thread) }
        let delete = RowAction("Delete", systemImage: "trash", role: .destructive) { onDelete(thread) }
        return Button { onOpen(thread) } label: {
            HStack(spacing: Space.s3) {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(thread.title)
                        .font(Typeface.tileRow)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(3)
                    Text(Self.day(thread.date))
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, Space.s3)
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .swipeInCard(leading: open, trailing: delete)
        .contextMenu {
            Button(role: .destructive) { onDelete(thread) } label: { Label("Delete", systemImage: "trash") }
        }
        .accessibilityAction(named: "Delete") { onDelete(thread) }
    }

    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if now.timeIntervalSince(date) < 6 * 86_400 { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// A tappable line naming the thing something came from.
struct AskRow: View {
    let module: ModuleID
    let title: String
    var detail: String?
    /// The sign alone, small, with no square behind it.
    var isPlain = false
    var isPDF = false
    var sign: String?
    var action: (() -> Void)?

    var body: some View {
        let theme = Theme.current
        let mark = AIHomeView.mark(module)
        let line = HStack(spacing: Space.s3) {
            if isPlain {
                Image(systemName: sign ?? mark.icon)
                    .font(Typeface.body)
                    .foregroundStyle(mark.color)
                    .frame(width: Space.s5)
                    .accessibilityHidden(true)
            } else {
                TileIconSquare(isPDF ? "doc.text" : mark.icon, color: isPDF ? theme.clay.color : mark.color, size: Space.s7)
            }
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                if let detail { Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if action != nil {
                Image(systemName: "chevron.right")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        if let action {
            Button(action: action) { line }
                .buttonStyle(SoftPress())
                .accessibilityHint("Opens it")
        } else {
            line.accessibilityElement(children: .combine)
        }
    }
}

/// The day at a glance, only when asked: the forecast, what's timed, and how many tasks are left.
struct AskDayCard: View {
    struct Line: Identifiable, Equatable {
        let id: Int
        let module: ModuleID
        let title: String
        let source: SearchHit?
        var detail: String?
    }

    let brief: AIBrief
    let onOpen: (ModuleID, SearchHit?) -> Void

    static func lines(_ brief: AIBrief) -> [Line] {
        let weather = brief.rows.filter { $0.module == .weather }
        let timed = brief.rows.filter { $0.module != .weather && $0.module != .tasks }
        let tasks = brief.rows.filter { $0.module == .tasks }
        var lines: [(ModuleID, String, SearchHit?, String?)] = weather.map { ($0.module, $0.text, $0.source, nil) }
        lines += timed.map { ($0.module, "\($0.time) \($0.text)", $0.source, $0.detail) }
        if !tasks.isEmpty {
            lines.append((.tasks, tasks.count == 1 ? "1 task left" : "\(tasks.count) tasks left", nil, nil))
        }
        return lines.enumerated().map { Line(id: $0.offset, module: $0.element.0, title: $0.element.1, source: $0.element.2, detail: $0.element.3) }
    }

    /// The weather's own sign, from its words.
    static func weatherSign(_ words: String) -> String {
        let lower = words.lowercased()
        let signs = [("thunder", "cloud.bolt.rain"), ("snow", "snowflake"), ("sleet", "cloud.sleet"), ("rain", "cloud.rain"),
                     ("drizzle", "cloud.drizzle"), ("shower", "cloud.rain"), ("fog", "cloud.fog"), ("partly", "cloud.sun"),
                     ("cloud", "cloud"), ("overcast", "cloud"), ("clear", "sun.max"), ("sunny", "sun.max")]
        return signs.first { lower.contains($0.0) }?.1 ?? "cloud.sun"
    }

    var body: some View {
        let lines = Self.lines(brief)
        VStack(alignment: .leading, spacing: Space.s3) {
            ForEach(lines) { line in
                if line.id > 0 { Divider() }
                AskRow(module: line.module, title: line.title, detail: line.detail, isPlain: true,
                       sign: line.module == .weather ? Self.weatherSign(line.title) : nil) { onOpen(line.module, line.source) }
            }
            if let note = brief.note ?? (lines.isEmpty ? "Nothing on today." : nil) {
                Text(note)
                    .font(Typeface.body)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile))
    }
}
