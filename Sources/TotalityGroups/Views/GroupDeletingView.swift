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
            .sheetHeader("Delete group", isCloseDisabled: model.deletionProgress != nil, onClose: onDone)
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

/// Asked before a group is deleted: what goes, and its name typed exactly.
struct GroupDeleteConfirm: View {
    let model: GroupsModel
    let group: Group
    let onDelete: () -> Void
    let onClose: () -> Void
    @State private var typed = ""

    static func matches(_ typed: String, _ name: String) -> Bool { typed == name }

    static func consequence(docs: Int, hasArticles: Bool) -> String {
        "Everyone loses the chats" + (docs == 0 ? "" : " and \(docs) \(docs == 1 ? "doc" : "docs")") + "."
            + (hasArticles ? " Its articles are taken down." : "") + " This can’t be undone. Saved copies may remain."
    }

    private var live: Group { model.group(group.room) ?? group }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s4) {
                    Text(Self.consequence(docs: model.listedDocs(of: live).filter { !$0.pool }.count,
                                          hasArticles: live.articlesPage != nil))
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                        .multilineTextAlignment(.center)
                    TextField("Type \(live.name)", text: $typed, prompt: .prompt("Type \(live.name)"))
                        .autocorrectionDisabled()
                        .raisedField()
                    HeaderPill("Delete", expands: true, isDestructive: true, action: onDelete)
                        .disabled(!Self.matches(typed, live.name) || model.ownRole(in: live) != .owner)
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Delete \(live.name)?", onClose: onClose)
        }
    }
}

/// An owner can't leave, so the way out is handing the group over.
struct OwnerLeaveSheet: View {
    let name: String
    let canHandOver: Bool
    let onHandOver: () -> Void
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s4) {
                    Text("You own it, so hand it over first.")
                        .font(Typeface.callout)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .multilineTextAlignment(.center)
                    if canHandOver { HeaderPill("Hand over", isProminent: true, expands: true, action: onHandOver) }
                    HeaderPill("Stay", expands: true, action: onClose)
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Leave \(name)?", onClose: onClose)
        }
    }
}
