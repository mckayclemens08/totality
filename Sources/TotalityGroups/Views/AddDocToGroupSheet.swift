import SwiftUI
import TotalityCore
import TotalityUI

/// Makes a group doc from a doc's words, in the group you pick.
public struct AddDocToGroupSheet: View {
    @Bindable var model: GroupsModel
    let writing: GroupDocText
    let onOpen: (Group) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var adding: Group?
    @State private var added: Group?
    @State private var problem: String?

    public init(model: GroupsModel, writing: GroupDocText, onOpen: @escaping (Group) -> Void) {
        self.model = model
        self.writing = writing
        self.onOpen = onOpen
    }

    public var body: some View {
        let groups = model.groups.filter { model.canCreateDocs(in: $0) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.triangle") }
                    if let added {
                        EmptyCard("Added to \(added.name)", systemImage: "checkmark") {
                            HeaderPill("Open group", isProminent: true) {
                                dismiss()
                                onOpen(added)
                            }
                        }
                    } else if let adding {
                        LoadingCard(adding.name, status: "Adding \(writing.title)")
                    } else if model.phase == .loading {
                        LoadingCard("Groups", status: "Opening your groups")
                    } else if groups.isEmpty {
                        EmptyCard("You don’t run any groups yet", systemImage: "person.3")
                    } else {
                        // Said before the tap.
                        ForEach(writing.leftOut, id: \.self) { StateBanner($0, systemImage: "exclamationmark.triangle") }
                        ForEach(groups) { group in
                            Button { add(to: group) } label: { GroupPageRow(group.name, systemImage: "person.3") }
                                .buttonStyle(SoftPress())
                        }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Add to a group", close: added == nil ? "Cancel" : "Done", isCloseDisabled: adding != nil,
                         onClose: { dismiss() })
        }
        .halfSheet()
        .interactiveDismissDisabled(adding != nil)
        .task { if model.groups.isEmpty { await model.load() } }
    }

    private func add(to group: Group) {
        guard adding == nil else { return }
        (adding, problem, model.notice) = (group, nil, nil)
        Task {
            if await model.createDoc(writing, in: group) != nil { added = group }
            else { problem = model.notice ?? "Couldn’t add it. Try again." }
            adding = nil
        }
    }
}
