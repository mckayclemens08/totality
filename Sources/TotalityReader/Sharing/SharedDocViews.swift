import SwiftUI
import TotalityCore
import TotalityUI

/// The Shared row at the top of the Reader (issue 228).
struct SharedDocsRow: View {
    let shared: SharedDocsModel

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            Image(systemName: "person.2")
                .foregroundStyle(theme.accent.color)
                .font(Typeface.body).fixedIcon()
                .frame(width: Space.s5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Shared")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
            if !shared.invites.isEmpty {
                Text("\(shared.invites.count)")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.accentOn.color)
                    .padding(.horizontal, Space.s2)
                    .padding(.vertical, Space.s1 / 2)
                    .background(theme.accent.color, in: Capsule())
                    .accessibilityLabel("\(shared.invites.count) waiting")
            }
        }
        .padding(.vertical, Space.s1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .task { await shared.refresh() }
    }

    private var detail: String {
        if case .unavailable = shared.phase { return "Needs Messages to connect" }
        let docs = shared.docs.count == 1 ? "1 doc" : "\(shared.docs.count) docs"
        switch shared.invites.count {
        case 0: return shared.docs.isEmpty ? "Nothing yet" : docs
        case 1: return "\(docs) · 1 invitation"
        default: return "\(docs) · \(shared.invites.count) invitations"
        }
    }
}

struct SharedFace: View {
    let shared: SharedDocsModel
    let username: String
    var diameter: CGFloat = Space.s5 + Space.s1

    var body: some View {
        PersonFace(photo: shared.photo(of: username), name: username == shared.own ? username : shared.name(of: username), diameter: diameter)
    }
}

/// The Shared page, opened from the library's Shared tile.
struct SharedDocsView: View {
    let shared: SharedDocsModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SharedDocsList(shared: shared)
            .background(Backdrop())
            .pageHeader(onBack: { dismiss() }) { ModuleHeader("Shared", backTitle: "Library", onBack: { dismiss() }) }
    }
}

/// Every shared doc and invitation, on that page and under the library's Shared pill.
struct SharedDocsList: View {
    let shared: SharedDocsModel

    var body: some View {
        let theme = Theme.current
        List {
            switch shared.phase {
            case .idle, .loading:
                ProgressView("Opening shared docs")
                    .frame(maxWidth: .infinity)
                    .bareListRow()
            case .unavailable(let reason):
                EmptyCard("Sharing isn't available", systemImage: "person.2.slash", detail: reason)
                    .bareListRow()
            case .ready:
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
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(rowTitle(for: doc))
                                .font(Typeface.headline)
                                .foregroundStyle(theme.textPrimary.color)
                            Text(shared.detail(of: doc))
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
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
            Text(invite.inviter.map { "\(shared.name(of: $0)) shared a doc with you" } ?? "A doc was shared with you")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("Accept to open it. Declining is quiet: they aren't told.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: Space.s2) {
                HeaderPill("Accept", isProminent: true) {
                    working = true
                    Task { await shared.accept(invite); working = false }
                }
                HeaderPill("Decline") {
                    working = true
                    Task { await shared.decline(invite); working = false }
                }
            }
            .disabled(working)
        }
        .padding(.vertical, Space.s1)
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

    var body: some View {
        ShareWithSheet(
            title: "Share", people: shared.people,
            privacy: "End-to-end encrypted. Only the people you pick can read it; the server sees who it's shared with, not what it says."
                + (isNew ? " Images in your Reader don't go with it yet." : ""),
            partners: { await shared.chatPartners() }, onCancel: { onDone(nil) }
        ) { invitees in
            switch target {
            case .item(let item):
                onDone(await model.share(item, with: invitees))
            case .room(let room):
                for (person, role) in invitees.sorted(by: { $0.key < $1.key }) { _ = await shared.invite(person, as: role, to: room) }
                onDone(room)
            }
        }
    }

    private var isNew: Bool { if case .item = target { true } else { false } }
}

extension SharedDocsModel {
    var people: SharingPeople { SharingPeople(own: own, name: name(of:), photo: photo(of:)) }
}

/// Who a doc is shared with, and the owner's controls.
struct SharedPeopleSheet: View {
    let model: ReaderModel
    let shared: SharedDocsModel
    let room: String
    let onInvite: () -> Void
    let onGone: () -> Void
    let onDone: () -> Void
    @State private var confirmLeave = false
    @State private var confirmStop = false

    var body: some View {
        let doc = shared.doc(room)
        let isOwner = shared.isOwner(room)
        SharedPeopleList(
            title: doc?.displayTitle ?? "", members: doc?.members ?? [], people: shared.people, isOwner: isOwner,
            removal: { "\($0) stops getting changes and can't read anything written after this. What \($0) already saw stays on their devices." },
            onInvite: onInvite,
            onMakeOwner: { person in Task { await shared.setRole(.owner, for: person, in: room) } },
            onChange: { person, role in Task { await shared.setRole(role, for: person, in: room) } },
            onRemove: { person in Task { await shared.remove(person, from: room) } }, onDone: onDone
        ) {
            if isOwner {
                HandOverAndLeaveButton("doc", title: doc?.displayTitle ?? "this doc", members: doc?.members ?? [], people: shared.people) { person in
                    Task { if await shared.handOverAndLeave(room, to: person) { onDone(); onGone() } }
                }
                HeaderPill("Stop sharing for everyone", expands: true, isDestructive: true) { confirmStop = true }
            } else {
                HeaderPill("Leave this doc", expands: true, isDestructive: true) { confirmLeave = true }
            }
        }
        .confirmationDialog("Leave \(doc?.displayTitle ?? "this doc")?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { if await shared.leave(room) { onDone(); onGone() } } }
            Button("Save to my Reader and leave") {
                Task {
                    if let doc { await model.keepPrivateCopy(title: doc.title, text: doc.text) }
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
                        guard await model.keepPrivateCopy(title: doc.title, text: doc.text) != nil else { return }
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
}
