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
    @State private var problem: String?
    @State private var writingGroup: Group?

    public init(model: GroupsModel, item: ReaderAttachment, source: any ReaderAttachmentSource, onOpen: @escaping (Group) -> Void) {
        self.model = model
        self.item = item
        self.source = source
        self.onOpen = onOpen
    }

    /// Read from Groups rather than kept here, so Try again and closing this sheet change nothing about it.
    private var progress: GroupsModel.ReaderAdd? {
        chosen.flatMap { model.readerAdds[$0.room] }.flatMap { $0.item == item.id ? $0 : nil }
    }
    private var isAdded: Bool { progress?.isDone == true }

    private var groups: [Group] { model.groups.filter { model.canCreateDocs(in: $0) } }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.triangle") }
                    if let chosen, progress != nil {
                        if isAdded { added(to: chosen) } else { adding(to: chosen) }
                    } else if model.phase == .loading && groups.isEmpty {
                        PageShape(.list)
                    } else if groups.isEmpty {
                        EmptyCard("You don’t run any groups yet", systemImage: "person.3")
                    } else {
                        ForEach(groups) { group in row(group) }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Add to a group", close: isAdded ? "Done" : progress == nil ? "Cancel" : "Close", onClose: { dismiss() })
        }
        .halfSheet()
        .sheet(item: $writingGroup, onDismiss: { dismiss() }) { group in
            GroupWritingChoice(model: model, item: item, source: source, group: group)
        }
        .onChange(of: progress) { _, now in
            guard now == nil, chosen != nil else { return }
            chosen = nil
            problem = model.notice
        }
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
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(group.name).font(Typeface.headline)
                ProgressView("Adding \(item.filename)").font(Typeface.callout)
            }.itemCard()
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
        guard progress == nil else { return }
        // Your own writing asks first: a doc to edit together, or a PDF.
        if item.makesPDF { writingGroup = group; return }
        guard model.hasAvailablePoolRoom(in: group) else {
            problem = GroupsModel.poolEmptyMessage
            return
        }
        problem = nil
        model.notice = nil
        chosen = group
        // It carries on if this closes, and the group's Docs shows how it's going.
        model.startReaderUpload(item, source: source, in: group)
    }
}
