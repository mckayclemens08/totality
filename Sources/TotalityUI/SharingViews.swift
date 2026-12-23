import SwiftUI
import TotalityCore

// What every module shares with: one sheet for asking people in, one for who's in, and their pieces.

/// The lock and "End-to-end encrypted". Only for something this device checked is encrypted.
public struct EncryptedLabel: View {
    let detail: String
    let systemImage: String

    public init(detail: String = "End-to-end encrypted", systemImage: String = "lock") {
        self.detail = detail
        self.systemImage = systemImage
    }

    public var body: some View {
        // Beside the first line, not halfway down a long one.
        HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
            Image(systemName: systemImage).accessibilityHidden(true)
            Text(detail).fixedSize(horizontal: false, vertical: true)
        }
        .font(Typeface.caption)
        .foregroundStyle(Theme.current.textSecondary.color)
        .accessibilityElement(children: .combine)
    }
}

/// A sheet with a title and a main button beside Cancel; with nothing to confirm, just Done.
public struct SheetFrame<Content: View>: View {
    let title: String
    let confirm: String?
    let canConfirm: Bool
    let hasChanges: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void
    let content: Content
    @State private var confirmingDiscard = false

    public init(
        title: String, confirm: String?, canConfirm: Bool = true, hasChanges: Bool = false,
        onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void = {}, @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.confirm = confirm
        self.canConfirm = canConfirm
        self.hasChanges = hasChanges
        self.onCancel = onCancel
        self.onConfirm = onConfirm
        self.content = content()
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(title, close: confirm == nil ? "Done" : "Cancel", onClose: {
                if confirm != nil, hasChanges { confirmingDiscard = true } else { onCancel() }
            }) {
                if let confirm { HeaderPill(confirm, isProminent: true, action: onConfirm).disabled(!canConfirm) }
            }
            .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive, action: onCancel)
                Button("Cancel", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .tint(Theme.current.accent.color)
    }
}

/// The words above a part of a sheet.
public struct SheetCaption: View {
    let text: String

    public init(_ text: String) { self.text = text }

    public var body: some View {
        SectionLabel(text).padding(.top, Space.s2)
    }
}

/// How a module shows the people it shares with.
public struct SharingPeople {
    public let own: String?
    public let name: (String) -> String
    public let photo: (String) -> Data?

    public init(own: String?, name: @escaping (String) -> String, photo: @escaping (String) -> Data?) {
        self.own = own
        self.name = name
        self.photo = photo
    }
}

/// Someone's face, name and handle.
struct SharingPersonLabel: View {
    let people: SharingPeople
    let username: String
    var note: String?

    var body: some View {
        let theme = Theme.current
        let name = people.name(username)
        HStack(spacing: Space.s3) {
            PersonFace(photo: people.photo(username), name: username == people.own ? username : name, diameter: Space.s6)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(name).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                Text("@\(username)" + (note.map { " · \($0)" } ?? "")).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
        }
    }
}

/// Share with someone you chat with, or by handle, as Can edit or Can view.
public struct ShareWithSheet: View {
    let title: String
    let people: SharingPeople
    /// What each role may do, and who can read it.
    let privacy: String
    let partners: () async -> [String]
    let onCancel: () -> Void
    let onSend: ([String: SharedRole]) async -> Void
    @State private var typed = ""
    @State private var picked: Set<String> = []
    @State private var role = SharedRole.editor
    @State private var known: [String] = []
    @State private var isSending = false

    public init(
        title: String, people: SharingPeople, privacy: String, partners: @escaping () async -> [String],
        onCancel: @escaping () -> Void, onSend: @escaping ([String: SharedRole]) async -> Void
    ) {
        self.title = title
        self.people = people
        self.privacy = privacy
        self.partners = partners
        self.onCancel = onCancel
        self.onSend = onSend
    }

    /// A handle as typed, with any @, server and spaces taken off, lowercased.
    static func handle(_ typed: String) -> String {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().drop { $0 == "@" }
        return String(text.prefix { $0 != ":" })
    }

    private var chosen: Set<String> {
        let handle = Self.handle(typed)
        return handle.isEmpty || handle == people.own ? picked : picked.union([handle])
    }

    public var body: some View {
        let theme = Theme.current
        SheetFrame(title: title, confirm: isSending ? "Sharing…" : "Share", canConfirm: !chosen.isEmpty && !isSending, onCancel: onCancel, onConfirm: send) {
            if !known.isEmpty {
                SheetCaption("People you chat with")
                VStack(spacing: 0) {
                    ForEach(known, id: \.self) { person in
                        Button {
                            if picked.contains(person) { picked.remove(person) } else { picked.insert(person) }
                        } label: {
                            HStack(spacing: Space.s3) {
                                SharingPersonLabel(people: people, username: person)
                                Spacer(minLength: 0)
                                TickMark(isDone: picked.contains(person))
                            }
                            .padding(.vertical, Space.s2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SoftPress())
                        .accessibilityAddTraits(picked.contains(person) ? .isSelected : [])
                    }
                }
                .itemCard()
            }
            SheetCaption(known.isEmpty ? "Invite by handle" : "Someone else, by handle")
            HStack(spacing: Space.s2) {
                Text("@").foregroundStyle(theme.textSecondary.color)
                TextField("handle", text: $typed, prompt: .prompt("handle"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
            }
            .raisedField()
            SheetCaption("They can")
            HStack(spacing: Space.s2) {
                FilterPill(SharedRole.editor.name, isSelected: role == .editor) { role = .editor }
                FilterPill(SharedRole.viewer.name, isSelected: role == .viewer) { role = .viewer }
            }
            EncryptedLabel(detail: privacy)
        }
        .task { known = await partners() }
    }

    private func send() {
        isSending = true
        let people = Dictionary(uniqueKeysWithValues: chosen.map { ($0, role) })
        Task {
            await onSend(people)
            isSending = false
        }
    }
}

/// Who's in something shared. The owner changes roles and removes people. `ending` is how it stops: leaving,
/// handing it over, or ending it for everyone.
public struct SharedPeopleList<Ending: View>: View {
    let title: String
    let members: [SharedRoomMember]
    let people: SharingPeople
    let isOwner: Bool
    let removal: (String) -> String
    let onInvite: () -> Void
    let onMakeOwner: ((String) -> Void)?
    let onChange: (String, SharedRole) -> Void
    let onRemove: (String) -> Void
    let onDone: () -> Void
    let ending: Ending
    @State private var removing: String?

    /// `removal` says what removing someone does. `onMakeOwner` is given only when the owner can stay on after.
    public init(
        title: String, members: [SharedRoomMember], people: SharingPeople, isOwner: Bool, removal: @escaping (String) -> String,
        onInvite: @escaping () -> Void, onMakeOwner: ((String) -> Void)? = nil, onChange: @escaping (String, SharedRole) -> Void,
        onRemove: @escaping (String) -> Void, onDone: @escaping () -> Void, @ViewBuilder ending: () -> Ending
    ) {
        self.title = title
        self.members = members
        self.people = people
        self.isOwner = isOwner
        self.removal = removal
        self.onInvite = onInvite
        self.onMakeOwner = onMakeOwner
        self.onChange = onChange
        self.onRemove = onRemove
        self.onDone = onDone
        self.ending = ending()
    }

    public var body: some View {
        let theme = Theme.current
        SheetFrame(title: "People", confirm: nil, onCancel: onDone) {
            Text(title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
            VStack(spacing: 0) {
                ForEach(members) { member in
                    HStack(spacing: Space.s3) {
                        SharingPersonLabel(people: people, username: member.username, note: member.isInvited ? "invited" : nil)
                        Spacer(minLength: 0)
                        if isOwner, member.username != people.own {
                            let canOwn = !member.isInvited && member.role.canEdit
                            RoleMenu(role: member.role, onMakeOwner: canOwn ? onMakeOwner.map { make in { make(member.username) } } : nil) {
                                onChange(member.username, $0)
                            } onRemove: {
                                removing = member.username
                            }
                        } else {
                            Text(member.role.name).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .padding(.vertical, Space.s2)
                }
            }
            .itemCard()
            if isOwner {
                HeaderPill("Invite someone", systemImage: "person.badge.plus", expands: true, action: onInvite)
            }
            ending
        }
        .confirmationDialog(
            "Remove \(removing.map(people.name) ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let removing { onRemove(removing) }
                removing = nil
            }
        } message: {
            Text(removal(removing.map(people.name) ?? "They"))
        }
    }
}

/// The owner's way out of something shared: someone else who can edit takes it over first. Nothing shows when
/// nobody could.
public struct HandOverAndLeaveButton: View {
    let what: String
    let title: String
    let members: [SharedRoomMember]
    let people: SharingPeople
    let onHandOver: (String) -> Void
    @State private var choosing = false

    /// `what` is "list" or "doc"; `title` is its name.
    public init(_ what: String, title: String, members: [SharedRoomMember], people: SharingPeople, onHandOver: @escaping (String) -> Void) {
        self.what = what
        self.title = title
        self.members = members
        self.people = people
        self.onHandOver = onHandOver
    }

    private var heirs: [SharedRoomMember] {
        members.filter { $0.role.canEdit && !$0.isInvited && $0.username != people.own }
    }

    public var body: some View {
        if !heirs.isEmpty {
            HeaderPill("Hand over and leave", systemImage: "arrow.right.arrow.left", expands: true) { choosing = true }
                .confirmationDialog("Who owns \(title) next?", isPresented: $choosing, titleVisibility: .visible) {
                    ForEach(heirs) { member in
                        Button(people.name(member.username)) { onHandOver(member.username) }
                    }
                } message: {
                    Text("They become the owner and you leave the \(what).")
                }
        }
    }
}
