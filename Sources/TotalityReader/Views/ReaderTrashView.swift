import SwiftUI
import TotalityUI

/// Everything deleted in the last 30 days, here or on another device.
struct ReaderTrashView: View {
    let model: ReaderModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingEmpty = false
    @State private var deleting: ReaderItem?

    /// Each device keeps its own Recently Deleted, so this can only speak for this one.
    private static let reach = "It can't be brought back on this device. A copy in Recently deleted on another device stays there until its 30 days are up."

    /// Rounds up, so something deleted just now shows the whole 30 days.
    static func left(_ entry: TrashedItem, now: Date = Date()) -> String {
        let remaining = entry.deletedAt.addingTimeInterval(ReaderVault.trashLifetime).timeIntervalSince(now)
        let days = max(0, Int((remaining / 86_400).rounded(.up)))
        return days == 1 ? "1 day left" : "\(days) days left"
    }

    var body: some View {
        let theme = Theme.current
        Group {
            if model.trash.isEmpty {
                ReaderMessage(systemImage: "trash", title: "Nothing here")
            } else {
                List {
                    ForEach(model.trash) { entry in
                        HStack(spacing: Space.s2) {
                            ReaderRow(item: entry.item, snippet: Self.left(entry))
                            HeaderPill("Restore") { restore(entry) }
                                .accessibilityLabel("Restore \(entry.item.displayTitle)")
                        }
                            .glassGroupRow(GlassGroupPosition(entry, in: model.trash))
                            .swipeActions(edge: .leading) {
                                Button("Restore", systemImage: "arrow.uturn.backward") { restore(entry) }
                                    .tint(theme.accent.color)
                            }
                            .swipeActions {
                                Button("Delete permanently", systemImage: "trash", role: .destructive) { deleting = entry.item }
                            }
                            .contextMenu {
                                Button("Restore", systemImage: "arrow.uturn.backward") { restore(entry) }
                                Button("Delete permanently", systemImage: "trash", role: .destructive) { deleting = entry.item }
                            }
                    }
                    HeaderPill("Delete all for good", expands: true, isDestructive: true) { confirmingEmpty = true }
                        .padding(.top, Space.s3)
                        .bareListRow()
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Backdrop())
        .pageHeader(onBack: { dismiss() }) {
            ModuleHeader("Recently Deleted", backTitle: "Back", onBack: { dismiss() })
        }
        .confirmationDialog("Permanently delete everything in Recently deleted?", isPresented: $confirmingEmpty, titleVisibility: .visible) {
            Button("Delete permanently", role: .destructive) {
                Task { await model.emptyTrash() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.reach)
        }
        .confirmationDialog(
            "Delete \(deleting?.displayTitle ?? "this") permanently?", isPresented: isDeleting, titleVisibility: .visible, presenting: deleting
        ) { item in
            Button("Delete permanently", role: .destructive) {
                Task { await model.deleteForever(item) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(Self.reach)
        }
        .task { await model.load() }
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private func restore(_ entry: TrashedItem) {
        Task { await model.restore(entry.item) }
    }
}
