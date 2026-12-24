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
    @State private var chosen: String?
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
                    if model.phase == .loading {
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
            .sheetHeader("Add to a group", close: "Cancel", onClose: { dismiss() })
        }
        .halfSheet()
        .task { if model.groups.isEmpty { await model.load() } }
    }

    @ViewBuilder private func row(_ group: Group) -> some View {
        if chosen == group.room {
            GroupUploadCard(model: model, group: group)
        }
        if chosen != group.room || model.docUploadState[group.room] == nil {
            Button { add(to: group) } label: {
                GroupPageRow(group.name, systemImage: "person.3", note: nil)
            }
            .buttonStyle(SoftPress())
            .disabled(chosen.map { model.docUploadState[$0] != nil } ?? false)
        }
    }

    private func add(to group: Group) {
        guard model.hasAvailablePoolRoom(in: group) else {
            problem = GroupsModel.poolEmptyMessage
            return
        }
        problem = nil
        chosen = group.room
        Task {
            guard await model.addFromReader(item, source: source, in: group) != nil else {
                if model.docUploadState[group.room] == nil { problem = model.notice }
                return
            }
            dismiss()
            onOpen(group)
        }
    }
}
