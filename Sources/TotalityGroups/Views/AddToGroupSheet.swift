import SwiftUI
import TotalityCore
import TotalityUI

/// Puts a book, file or doc from the Reader in one of your groups' Docs.
public struct AddToGroupSheet: View {
    @Bindable var model: GroupsModel
    let item: ReaderAttachment
    let source: any ReaderAttachmentSource
    let onOpen: (Group) -> Void
    @Environment(\.dismiss) private var dismiss
    /// The group it's on its way to, or that has it.
    @State private var chosen: Group?
    @State private var isAdded = false
    @State private var problem: String?

    public init(model: GroupsModel, item: ReaderAttachment, source: any ReaderAttachmentSource, onOpen: @escaping (Group) -> Void) {
        self.model = model
        self.item = item
        self.source = source
        self.onOpen = onOpen
    }

    private var groups: [Group] { model.groups.filter { model.canCreateDocs(in: $0) } }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.triangle") }
                    if let chosen {
                        if isAdded { added(to: chosen) } else { adding(to: chosen) }
                    } else if model.phase == .loading {
                        LoadingCard("Groups", status: "Opening your groups")
                    } else if groups.isEmpty {
                        EmptyCard("You don’t run any groups yet", systemImage: "person.3")
                    } else {
                        ForEach(groups) { group in row(group) }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Add to a group", close: isAdded ? "Done" : "Cancel", onClose: { dismiss() })
        }
        .halfSheet()
        .task { if model.groups.isEmpty { await model.load() } }
    }

    private func row(_ group: Group) -> some View {
        Button { add(to: group) } label: { GroupPageRow(group.name, systemImage: "person.3") }
            .buttonStyle(SoftPress())
    }

    @ViewBuilder private func adding(to group: Group) -> some View {
        if model.docUploadState[group.room] != nil {
            GroupUploadCard(model: model, group: group)
        } else {
            LoadingCard(group.name, status: "Adding \(item.filename)")
        }
    }

    private func added(to group: Group) -> some View {
        EmptyCard("Added to \(group.name)", systemImage: "checkmark") {
            HeaderPill("Open group", isProminent: true) {
                dismiss()
                onOpen(group)
            }
        }
    }

    private func add(to group: Group) {
        guard chosen == nil else { return }
        guard model.hasAvailablePoolRoom(in: group) else {
            problem = GroupsModel.poolEmptyMessage
            return
        }
        problem = nil
        chosen = group
        Task { await follow(group) }
    }

    /// To the end of it: added, tried again after failing, or put away and back to choosing. Closing the
    /// sheet doesn't stop it, and the group's Docs shows how it's going.
    private func follow(_ group: Group) async {
        var room = await model.addFromReader(item, source: source, in: group)
        let hadProblem = model.docUploadState[group.room] == nil
        while room == nil, hasFailed(in: group) {
            while hasFailed(in: group) {
                guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            }
            room = await model.docUploadTasks[group.room]?.value ?? nil
        }
        if room != nil {
            isAdded = true
        } else {
            chosen = nil
            if hadProblem { problem = model.notice }
        }
    }

    private func hasFailed(in group: Group) -> Bool {
        if case .failed = model.docUploadState[group.room] { return true }
        return false
    }
}
