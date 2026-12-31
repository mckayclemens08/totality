import SwiftUI
import TotalityUI
import TotalityCore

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
                        if index > 0 { Divider().padding(.leading, Space.s4) }
                        Button {
                            listen.playQueued(at: index)
                            dismiss()
                        } label: {
                            HStack(spacing: Space.s3) {
                                let article = track.source?.module == .news
                                TileIconSquare(article ? "newspaper" : "doc.text",
                                               color: (article ? Theme.current.teal : Theme.current.gold).color,
                                               size: Space.s6 + Space.s2)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(track.title).lineLimit(2)
                                    Text("\(max(1, (track.estimatedSeconds(speed: listen.speed) + 59) / 60)) min")
                                        .font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                                }
                                .padding(.vertical, Space.s2)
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
                .fitsSheet()
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .sheetHeader("Up next", onClose: { dismiss() })
        .underGrabber()
    }
}

/// The same queue is reachable from the Reader capsule and from Home or another module.
struct ListenQueueGesture: ViewModifier {
    let listen: ListenController?
    @State private var showing = false

    @ViewBuilder func body(content: Content) -> some View {
        if let listen {
            content
                .simultaneousGesture(DragGesture(minimumDistance: Space.s6).onEnded { drag in
                    if ReaderHomeView.opensUpNext(drag.translation) { showing = true }
                })
                .accessibilityAction(named: "Up next") { showing = true }
                .sheet(isPresented: $showing) { UpNextSheet(listen: listen) }
        } else { content }
    }
}
