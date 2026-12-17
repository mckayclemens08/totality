import SwiftUI
import TotalityCore
import TotalityUI

/// Deleting a group, after the confirmation: progress while everyone is removed, then either the group is
/// gone (the sheet closes) or the rooms still holding people are named, with Try again.
struct GroupDeletingView: View {
    let model: GroupsModel
    let group: Group
    let onDone: () -> Void
    @State private var running = true

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let progress = model.deletionProgress {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        Text("Removing everyone from \(group.name)")
                            .font(Typeface.callout)
                            .foregroundStyle(theme.textPrimary.color)
                        ProgressView(value: progress)
                            .tint(theme.textPrimary.color)
                    }
                    .itemCard()
                } else if running {
                    ProgressView().frame(maxWidth: .infinity)
                } else if model.unfinishedGroupDeletions[group.room] != nil, let notice = model.notice {
                    ProblemCard("Not deleted yet", systemImage: "exclamationmark.triangle",
                                detail: notice) {
                        HeaderPill("Try again", isProminent: true) { Task { await run() } }
                    }
                } else {
                    ProblemCard("Not deleted", systemImage: "exclamationmark.triangle",
                                detail: model.notice ?? "Check your connection.") {
                        HeaderPill("Try again", isProminent: true) { Task { await run() } }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Space.s4)
            .background(Backdrop().ignoresSafeArea())
            .navigationTitle("Delete group")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: onDone).disabled(model.deletionProgress != nil)
                }
            }
        }
        .interactiveDismissDisabled(model.deletionProgress != nil)
        .task { await run() }
    }

    private func run() async {
        running = true
        defer { running = false }
        model.notice = nil
        if await model.deleteGroup(group) { onDone() }
    }
}
