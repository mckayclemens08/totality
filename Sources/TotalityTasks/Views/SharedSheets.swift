import SwiftUI
import TotalityCore
import TotalityUI

/// What the Share sheet shares: a private list that becomes shared, or a shared list's room.
enum ShareTarget: Equatable {
    case list(TaskList, [TaskItem])
    case room(String)
}

/// Share with someone you chat with, or by handle.
struct ShareSheet: View {
    let shared: SharedListsModel
    let target: ShareTarget
    let onDone: (String?) -> Void

    var body: some View {
        ShareWithSheet(
            title: "Share", people: shared.people,
            privacy: "End-to-end encrypted. Only the people in this list can read it; the server sees who's in it, not what's in it. Your other lists stay private.",
            partners: { await shared.chatPartners() }, onCancel: { onDone(nil) }
        ) { invitees in
            switch target {
            case .list(let list, let tasks):
                onDone(await shared.share(list, tasks: tasks, with: invitees))
            case .room(let room):
                for (person, role) in invitees.sorted(by: { $0.key < $1.key }) { _ = await shared.invite(person, as: role, to: room) }
                onDone(room)
            }
        }
    }
}

extension SharedListsModel {
    var people: SharingPeople { SharingPeople(own: own, name: name(of:), photo: photo(of:)) }
}

/// Give a task to someone in the list who can edit.
struct AssignSheet: View {
    let shared: SharedListsModel
    let room: String
    let taskID: UUID
    let onDone: () -> Void
    @State private var choice: String?
    @State private var messageThem = false
    @State private var loaded = false

    var body: some View {
        let theme = Theme.current
        let list = shared.list(room)
        SheetFrame(title: "Assign", confirm: "Done", onCancel: onDone, onConfirm: save) {
            SheetCaption("People in this list")
            VStack(spacing: 0) {
                ForEach(list?.members.filter { !$0.isInvited } ?? []) { member in
                    Button { if member.role.canEdit { choice = choice == member.username ? nil : member.username } } label: {
                        HStack(spacing: Space.s3) {
                            SharedFace(shared: shared, username: member.username)
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text(shared.name(of: member.username)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                                Text(member.role.name).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                            Spacer()
                            if member.role.canEdit { TickMark(isDone: choice == member.username) }
                            else { Text("View only").font(Typeface.caption).foregroundStyle(theme.textSecondary.color) }
                        }
                        .padding(.vertical, Space.s2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .disabled(!member.role.canEdit)
                }
            }
            .itemCard()
            Text("Only people who can edit can be given a task.").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            if let choice, choice != shared.own {
                Toggle(isOn: $messageThem) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Message \(shared.shortName(of: choice)) about it").font(Typeface.body)
                        Text("Sends a line in your chat with \(shared.shortName(of: choice))").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                }
                .itemCard()
            }
            EncryptedLabel(detail: "End-to-end encrypted. The assignment travels inside the list's encrypted room.")
        }
        .onAppear {
            guard !loaded, let list, let task = list.tasks[taskID] else { return }
            loaded = true
            choice = list.assignee(of: task)
        }
    }

    private func save() {
        let person = choice
        let message = messageThem
        onDone()
        Task { await shared.assign(taskID, in: room, to: person, messageThem: message) }
    }
}

/// Who's in a shared list. The owner changes roles and removes people; anyone can leave. The owner hands
/// it over before leaving, or deletes it for everyone.
struct PeopleSheet: View {
    let shared: SharedListsModel
    let room: String
    let onShare: () -> Void
    let onLeft: () -> Void
    let onDone: () -> Void
    @State private var confirmLeave = false
    @State private var confirmDelete = false

    var body: some View {
        let list = shared.list(room)
        let isOwner = shared.isOwner(room)
        SharedPeopleList(
            title: list?.displayName ?? "", members: list?.members ?? [], people: shared.people, isOwner: isOwner,
            removal: { "\($0) stops getting changes and can't read anything added after this. Their tasks go back to unassigned. What \($0) already saw stays on their phone." },
            onInvite: onShare,
            onChange: { person, role in Task { await shared.setRole(role, for: person, in: room) } },
            onRemove: { person in Task { await shared.remove(person, from: room) } }, onDone: onDone
        ) {
            if isOwner {
                HandOverAndLeaveButton("list", title: list?.displayName ?? "this list", members: list?.members ?? [], people: shared.people) { person in
                    Task { if await shared.handOverAndLeave(room, to: person) { onDone(); onLeft() } }
                }
                HeaderPill("Delete for everyone", expands: true, isDestructive: true) { confirmDelete = true }
            } else {
                HeaderPill("Leave this list", expands: true, isDestructive: true) { confirmLeave = true }
            }
        }
        .confirmationDialog("Leave \(list?.displayName ?? "this list")?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { if await shared.leave(room) { onDone(); onLeft() } } }
        } message: {
            Text("Its tasks leave your Tasks. Your assigned tasks go back to unassigned. Your comments stay. The owner can invite you again.")
        }
        .confirmationDialog("Delete \(list?.displayName ?? "this list") for everyone?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete for everyone", role: .destructive) { Task { if await shared.deleteForEveryone(room) { onDone(); onLeft() } } }
        } message: {
            Text("It leaves everyone's Tasks. What people already saw stays on their phones.")
        }
    }
}
