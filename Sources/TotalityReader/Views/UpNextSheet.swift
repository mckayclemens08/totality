import SwiftUI
import TotalityUI

/// What Listen reads next, in order.
struct UpNextSheet: View {
    let listen: ListenController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PageScroll {
            if listen.queue.isEmpty {
                ReaderMessage(systemImage: "text.badge.plus", title: "Nothing up next", detail: "")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(listen.queue.enumerated()), id: \.offset) { index, track in
                        Button {
                            listen.playQueued(at: index)
                            dismiss()
                        } label: {
                            HStack(spacing: Space.s3) {
                                Image(systemName: "doc.text").accessibilityHidden(true)
                                Text(track.title).lineLimit(2)
                                Spacer(minLength: 0)
                            }
                            .font(Typeface.body)
                            .frame(minHeight: Metric.headerButton)
                            .padding(.horizontal, Space.s4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Remove", systemImage: "minus.circle", role: .destructive) { listen.removeQueued(at: index) }
                        }
                        .accessibilityAction(named: "Remove") { listen.removeQueued(at: index) }
                    }
                }
                .padding(.vertical, Space.s2)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                .padding(Space.s4)
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .sheetHeader("Up next", onClose: { dismiss() })
        .halfSheet()
    }
}
