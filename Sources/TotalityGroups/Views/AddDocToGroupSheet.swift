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
    /// The group waiting to hear whether the marks go too.
    @State private var asking: Group?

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
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(adding.name).font(Typeface.headline)
                            ProgressView("Adding \(writing.title)").font(Typeface.callout)
                        }.itemCard()
                    } else if model.phase == .loading && groups.isEmpty {
                        PageShape(.list)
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
        .asksAboutMarks(isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })) { [asking] share in
            if let asking { add(to: asking, sharingMarks: share) }
        }
        .halfSheet()
        .interactiveDismissDisabled(adding != nil)
        .task { if model.groups.isEmpty { await model.load() } }
    }

    private func add(to group: Group, sharingMarks: Bool? = nil) {
        guard adding == nil else { return }
        (adding, problem, model.notice) = (group, nil, nil)
        Task {
            if sharingMarks == nil, await model.asksAboutMarks(writing) {
                (adding, asking) = (nil, group)
                return
            }
            var going = writing
            going.sharesMarks = sharingMarks == true
            if await model.createDoc(going, in: group) != nil { added = group }
            else { problem = model.notice ?? "Couldn’t add it. Try again." }
            adding = nil
        }
    }
}
