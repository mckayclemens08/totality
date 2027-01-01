import SwiftUI
import TotalityCore
import TotalityUI

/// The Shared row at the top of the Reader (issue 228).
struct SharedFace: View {
    let shared: SharedDocsModel
    let username: String
    var diameter: CGFloat = Space.s5 + Space.s1

    var body: some View {
        PersonFace(photo: shared.photo(of: username), name: username == shared.own ? username : shared.name(of: username), diameter: diameter)
    }
}

/// The Shared page, opened from a link to it.
struct SharedDocsView: View {
    let shared: SharedDocsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SharedDocsList(shared: shared) { EmptyView() }
            .background(Backdrop())
            .pageHeader(onBack: { dismiss() }) { ModuleHeader("Shared", backTitle: "Library", onBack: { dismiss() }) }
    }
}

/// Every shared doc and invitation, on that page and under the library's Shared pill.
struct SharedDocsList<Header: View>: View {
    let shared: SharedDocsModel
    /// Rows above the list, such as the front page's search and pills.
    @ViewBuilder var header: () -> Header

    var body: some View {
        let theme = Theme.current
        List {
            header()
            switch shared.phase {
            case .idle, .loading:
                ProgressView("Opening shared docs")
                    .frame(maxWidth: .infinity)
                    .bareListRow()
            case .unavailable(let reason):
                EmptyCard("Sharing isn't available", systemImage: "person.2.slash", detail: reason)
                    .bareListRow()
            case .ready:
                if !shared.invites.isEmpty {
                    SectionLabel("Invitations").bareListRow()
                }
                ForEach(shared.invites) { invite in
                    InviteRow(shared: shared, invite: invite)
                        .modifier(CardRow())
                }
                if shared.docs.isEmpty, shared.invites.isEmpty {
                    EmptyCard("Nothing shared yet", systemImage: "person.2")
                        .bareListRow()
                }
                ForEach(Array(shared.docs.enumerated()), id: \.element.id) { index, doc in
                    NavigationLink(value: ReaderRoute.sharedDoc(doc.room)) {
                        HStack(spacing: Space.s3) {
                            SharedDocIcon(key: doc.room)
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text(rowTitle(for: doc))
                                    .font(Typeface.headline)
                                    .foregroundStyle(theme.textPrimary.color)
                                Text(shared.detail(of: doc))
                                    .font(Typeface.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                    }
                    .glassGroupRow(GlassGroupPosition(index: index, count: shared.docs.count))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if !doc.isComplete {
                            Button("Remove", role: .destructive) {
                                Task {
                                    if shared.isOwner(doc.room) {
                                        _ = await shared.stopSharing(doc.room)
                                    } else {
                                        _ = await shared.leave(doc.room)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            EncryptedLabel(detail: "End-to-end encrypted. The server sees who a doc is shared with, never what's in it.")
                .padding(.top, Space.s2)
                .bareListRow()
        }
        .listStyle(.plain)
        .contentMargins(.top, Space.s2, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .refreshable { await shared.refresh() }
        .task { await shared.refresh() }
    }

    private func rowTitle(for doc: SharedDocState) -> String {
        if doc.isComplete { return doc.displayTitle }
        if shared.isOwner(doc.room), !shared.hasOtherMembers(doc) {
            return "Unavailable on this device"
        }
        return "Waiting for a copy"
    }

}

private struct InviteRow: View {
    let shared: SharedDocsModel
    let invite: SharedRoomInvite
    @State private var working = false

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s3) {
                SharedDocIcon(key: invite.room)
                VStack(alignment: .leading, spacing: Space.s1) {
                    // Its title is sealed until accepted, so only who sent it is known.
                    Text(invite.inviter.map { "\(shared.firstName(of: $0)) shared a doc with you" } ?? "A doc was shared with you")
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text("Declining is quiet: they aren't told.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            HStack(spacing: Space.s2) {
                HeaderPill("Accept", isProminent: true, expands: true) {
                    working = true
                    Task { await shared.acceptAndOpen(invite); working = false }
                }
                HeaderPill("Decline", expands: true) {
                    working = true
                    Task { await shared.decline(invite); working = false }
                }
            }
            .disabled(working)
        }
        .padding(.vertical, Space.s1)
    }
}

private struct SharedDocIcon: View {
    /// The doc's room, so its color is its own wherever it stands in the list.
    let key: String

    var body: some View {
        Image(systemName: "doc.text")
            .font(Typeface.callout)
            .foregroundStyle(Theme.light.accentOn.color)
            .fixedIcon()
            .frame(width: Space.s7, height: Space.s7)
            .background(CoverTone.tone(for: key).color, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// What the Share sheet shares: a private doc that becomes shared, or more people for a shared one.
enum ShareDocTarget: Equatable {
    case item(ReaderItem)
    case room(String)
}

/// Share with someone you chat with, or by handle.
struct ShareDocSheet: View {
    let model: ReaderModel
    let shared: SharedDocsModel
    let target: ShareDocTarget
    let onDone: (String?) -> Void
    /// The people picked, while the person says whether their marks go too.
    @State private var asking: [String: SharedRole]?

    var body: some View {
        ShareWithSheet(
            title: "Share", people: shared.people,
            privacy: "End-to-end encrypted. Only the people you pick can read it; the server sees who it's shared with, not what it says.",
            partners: { await shared.chatPartners() }, onCancel: { onDone(nil) }
        ) { invitees in
            switch target {
            case .item(let item):
                if await model.movingMarks(of: item.id).isEmpty { onDone(await model.share(item, with: invitees)) }
                else { asking = invitees }
            case .room(let room):
                for (person, role) in invitees.sorted(by: { $0.key < $1.key }) { _ = await shared.invite(person, as: role, to: room) }
                onDone(room)
            }
        }
        .asksAboutMarks(isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })) { [asking] share in
            if case .item(let item) = target, let asking {
                Task { onDone(await model.share(item, with: asking, sharingMarks: share)) }
            }
        }
    }
}

extension SharedDocsModel {
    var people: SharingPeople { SharingPeople(own: own, name: name(of:), photo: photo(of:)) }
}

/// Who a doc is shared with, and what can be done about it: the doc's Share sheet.
struct SharedPeopleSheet: View {
    let model: ReaderModel
    let shared: SharedDocsModel
    let room: String
    let onInvite: () -> Void
    let onGone: () -> Void
    let onDone: () -> Void
    @Environment(\.groupDocPresenter) private var groupDocPresenter
    @State private var confirmLeave = false
    @State private var confirmStop = false
    @State private var removing: String?
    @State private var toGroup: GroupDocText?

    var body: some View {
        let theme = Theme.current
        let doc = shared.doc(room)
        let isOwner = shared.isOwner(room)
        let others = (doc?.members ?? []).filter { $0.username != shared.own }
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s3) {
                    if !others.isEmpty {
                        GlassGroup {
                            ForEach(others) { member in
                                if member.id != others.first?.id { RowLine() }
                                HStack(spacing: Space.s3) {
                                    PersonFace(photo: shared.photo(of: member.username), name: shared.name(of: member.username),
                                               diameter: Metric.headerButton)
                                    Text(shared.name(of: member.username)).font(Typeface.headline)
                                    Spacer(minLength: Space.s2)
                                    role(of: member, isOwner: isOwner)
                                }
                                .padding(.vertical, Space.s3)
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    if isOwner {
                        HeaderPill("Add people", systemImage: "plus", expands: true, action: onInvite)
                    }
                    GlassGroup {
                        HStack {
                            Text("Photos go along too")
                            Spacer()
                            Image(systemName: "checkmark").foregroundStyle(theme.success.color).accessibilityHidden(true)
                        }
                        .frame(minHeight: Metric.headerButton)
                        .padding(.vertical, Space.s1)
                        RowLine()
                        row(isOwner ? "Stop sharing" : "Leave this doc") {
                            if isOwner { confirmStop = true } else { confirmLeave = true }
                        }
                        if isOwner, groupDocPresenter != nil, doc?.isComplete == true {
                            RowLine()
                            row("Put it in a group", chevron: true) {
                                Task {
                                    // Read from the room now: no answer means no.
                                    if let copy = await shared.freshOwnText(room) { toGroup = copy }
                                    else { shared.notice = "Can’t check right now. Try again." ; onDone() }
                                }
                            }
                        }
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .padding(Space.s4)
                .fitsSheet()
            }
            .background(Backdrop())
            .sheetHeader("Share", onClose: onDone) {
                if isOwner, let doc, doc.members.contains(where: { $0.role.canEdit && !$0.isInvited && $0.username != shared.own }) {
                    HeaderMenu("More", systemImage: "ellipsis") {
                        Menu("Hand over and leave") {
                            ForEach(doc.members.filter { $0.role.canEdit && !$0.isInvited && $0.username != shared.own }) { heir in
                                Button(shared.name(of: heir.username)) {
                                    Task { if await shared.handOverAndLeave(room, to: heir.username) { onDone(); onGone() } }
                                }
                            }
                        }
                    }
                }
            }
            .sheet(item: $toGroup) { copy in groupDocPresenter?(copy) }
            .confirmationDialog(
                "Remove \(removing.map(shared.name(of:)) ?? "")?",
                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible
            ) {
                Button("Remove", role: .destructive) {
                    if let removing { Task { await shared.remove(removing, from: room) } }
                    removing = nil
                }
            } message: {
                let name = removing.map(shared.name(of:)) ?? "They"
                Text("\(name) stops getting changes and can't read anything written after this. What \(name) already saw stays on their devices.")
            }
        }
        .underGrabber()
        .presentationDragIndicator(.visible)
        .confirmationDialog("Leave \(doc?.displayTitle ?? "this doc")?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { if await shared.leave(room) { onDone(); onGone() } } }
            Button("Save to my Reader and leave") {
                Task {
                    // Leaving is for good, so it waits for the copy.
                    if let doc { guard await model.keepBeforeLeaving(doc) else { onDone(); return } }
                    if await shared.leave(room) { onDone(); onGone() }
                }
            }
        } message: {
            Text("It leaves your Reader. The owner can invite you again.")
        }
        .confirmationDialog("Stop sharing \(doc?.displayTitle ?? "this doc")?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop sharing", role: .destructive) {
                Task {
                    // Saved to Reader first when readable, so a failure part way can never lose the doc.
                    // Incomplete/unreadable rooms still stop sharing cleanly so owners aren't stuck with them.
                    if let doc, doc.isComplete {
                        // Closed, so the screen behind can say why nothing changed.
                        guard await model.keepBeforeLeaving(doc) else { onDone(); return }
                    }
                    if await shared.stopSharing(room) != nil {
                        onDone()
                        onGone()
                    }
                }
            }
        } message: {
            Text(doc?.isComplete == true
                ? "It leaves everyone else's Reader, and stays private in yours. What people already saw stays on their devices."
                : "This removes the unopenable shared room from everyone's Shared list.")
        }
    }

    @ViewBuilder private func role(of member: SharedRoomMember, isOwner: Bool) -> some View {
        let words = member.isInvited ? "Invited" : member.role.name
        let label = Text(words).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
        if isOwner {
            Menu {
                Picker("Role", selection: Binding(get: { member.role }, set: { role in
                    Task { await shared.setRole(role, for: member.username, in: room) }
                })) {
                    Text(SharedRole.editor.name).tag(SharedRole.editor)
                    Text(SharedRole.viewer.name).tag(SharedRole.viewer)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                if !member.isInvited, member.role.canEdit {
                    Button("Make owner") { Task { await shared.setRole(.owner, for: member.username, in: room) } }
                }
                Button(member.isInvited ? "Take back invitation" : "Remove", role: .destructive) { removing = member.username }
            } label: {
                label.frame(minHeight: Metric.headerButton).contentShape(Rectangle())
            }
        } else {
            label
        }
    }

    private func row(_ name: String, chevron: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(name)
                Spacer()
                if chevron { Chevron() }
            }
            .frame(minHeight: Metric.headerButton)
            .padding(.vertical, Space.s1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

}
