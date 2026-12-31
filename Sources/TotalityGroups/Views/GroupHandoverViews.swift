import SwiftUI
import TotalityCore
import TotalityUI

/// Someone's name in any list of a group, with @username only where there's no name.
@MainActor
func personName(_ username: String, _ faces: (any PeopleFaces)?) -> String {
    guard let name = faces?.shownName(of: username).trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name.lowercased() != username.lowercased() else { return "@\(username)" }
    return name
}

@MainActor
func firstName(_ username: String, _ faces: (any PeopleFaces)?) -> String {
    guard let name = faces?.shownName(of: username).trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name.lowercased() != username.lowercased() else { return "@\(username)" }
    return name.split(separator: " ").first.map(String.init) ?? name
}

/// Where handing the group over stands, above its tabs. Only the two people it's between see one.
struct GroupHandoverBanner: View {
    let model: GroupsModel
    let group: Group
    let onChoose: () -> Void
    let onLeave: () -> Void
    @Environment(\.peopleFaces) private var faces

    var body: some View {
        let icon = "arrow.left.arrow.right"
        switch model.handoverCard(for: group) {
        case nil:
            EmptyView()
        case .waiting(let heir, let days):
            StateBanner("Waiting for \(name(heir)) to accept", systemImage: icon, detail: days == 1 ? "1 day left" : "\(days) days left", isProblem: false) {
                HeaderPill("Cancel request", expands: true) { run { await model.cancelHandover(in: group) } }
            }
            .disabled(model.isWorking)
        case .asked(let owner):
            StateBanner("\(name(owner)) wants you to own \(group.name)", systemImage: icon,
                        detail: "You would manage its members, settings and deletion", isProblem: false) {
                HStack(spacing: Space.s2) {
                    HeaderPill("Accept", isProminent: true, expands: true) { run { await model.answerHandover(true, in: group) } }
                    HeaderPill("Decline", expands: true) { run { await model.answerHandover(false, in: group) } }
                }
            }
            .disabled(model.isWorking)
        case .moving(let moved, let total, let waitsFor, let needsUpdate, let isPaused, let isElsewhere, let canCancel):
            StateBanner("Moving \(moved) of \(total) chats", systemImage: icon,
                        detail: movingDetail(waitsFor: waitsFor, needsUpdate: needsUpdate, isPaused: isPaused, isElsewhere: isElsewhere, isOwner: canCancel),
                        isProblem: false) {
                ProgressView(value: Double(moved), total: Double(max(total, 1)))
                    .tint(Theme.current.textPrimary.color)
                if canCancel {
                    HeaderPill("Cancel", expands: true) { run { await model.cancelHandover(in: group) } }
                        .disabled(model.isWorking)
                }
            }
        case .broken(let owner, let canCancel):
            StateBanner("Part of the handover is missing", systemImage: "exclamationmark.triangle",
                        detail: canCancel ? "Cancel it, then ask again" : "Only \(name(owner)) can cancel it and ask again", isProblem: true) {
                if canCancel { HeaderPill("Cancel", expands: true) { run { await model.cancelHandover(in: group) } } }
            }
            .disabled(model.isWorking)
        case .takingBack(let heir):
            StateBanner("Giving \(name(heir)) back their earlier access", systemImage: icon, detail: "Keep Totality open")
        case .failed(let place, let moved, let total):
            StateBanner("Couldn’t move \(place)", systemImage: "exclamationmark.triangle",
                        detail: "\(moved) of \(total) chats moved. Everyone can still use the group.", isProblem: true) {
                HeaderPill("Try again", isProminent: true, expands: true) { Task { await model.retryHandover(in: group) } }
            }
        case .declined(let heir):
            StateBanner("\(name(heir)) declined", systemImage: icon, detail: "You still own \(group.name)", isProblem: false) {
                HeaderPill("Choose someone else", isProminent: true, expands: true, action: onChoose)
            }
        case .unanswered(let heir):
            StateBanner("\(name(heir)) didn’t answer", systemImage: icon, detail: "You still own \(group.name)", isProblem: false) {
                HeaderPill("Choose someone else", isProminent: true, expands: true, action: onChoose)
            }
        case .finished(let owner):
            StateBanner("\(name(owner)) now owns \(group.name)", systemImage: "checkmark", detail: "You are an admin", isProblem: false) {
                HStack(spacing: Space.s2) {
                    HeaderPill("Stay", expands: true) { model.stayAfterHandover(in: group) }
                    HeaderPill("Leave group", expands: true, isDestructive: true, action: onLeave)
                }
            }
        case .missing(let people):
            StateBanner("Couldn’t move \(people.map { name($0) }.formatted(.list(type: .and)))", systemImage: "exclamationmark.triangle",
                        detail: "They can still read the earlier chats.", isProblem: true) {
                HStack(spacing: Space.s2) {
                    HeaderPill("Try again", isProminent: true, expands: true) { Task { await model.retryHandover(in: group) } }
                    HeaderPill("Dismiss", expands: true) { model.dismissMissing(in: group) }
                }
            }
            .disabled(model.isWorking)
        }
    }

    private func name(_ username: String) -> String { firstName(username, faces) }

    private func movingDetail(waitsFor: String?, needsUpdate: [String], isPaused: Bool, isElsewhere: Bool, isOwner: Bool) -> String {
        if !needsUpdate.isEmpty { return "Waiting for \(needsUpdate.map { name($0) }.formatted(.list(type: .and))) to open the latest Totality" }
        if isOwner { return "On \(waitsFor.map { name($0) } ?? "the new owner")’s phone" }
        if let waitsFor { return "Waiting for \(name(waitsFor))’s phone" }
        if isElsewhere { return "Open Totality on the phone that started it" }
        return isPaused ? "Paused. It carries on by itself." : "Keep Totality open"
    }

    private func run(_ work: @escaping @MainActor () async -> Bool) { Task { _ = await work() } }
}

/// Choosing who gets the group, then saying what that means before they're asked.
struct NewOwnerView: View {
    let model: GroupsModel
    let group: Group
    let onInvite: () -> Void
    let onDone: () -> Void
    @State private var chosen: String?
    @State private var isLoading = true
    @State private var confirming = false
    @Environment(\.peopleFaces) private var faces

    private var people: [GroupMember] { model.possibleOwners(of: model.group(group.room) ?? group) }
    private var member: GroupMember? { people.first { $0.username == chosen } }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let notice = model.notice {
                        StateBanner(notice, systemImage: "exclamationmark.circle")
                            .onTapGesture { model.notice = nil }
                    }
                    if !people.isEmpty {
                        LazyVStack(spacing: Space.s4) {
                            ForEach(people) { person in row(person) }
                        }
                        .itemCard()
                    } else if isLoading {
                        VStack(spacing: Space.s4) {
                            PlaceholderRow(first: 0.60, second: 0.35)
                            PlaceholderRow(first: 0.50, second: 0.35)
                            PlaceholderRow(first: 0.55, second: 0.35)
                            PlaceholderRow(first: 0.45, second: 0.35)
                        }
                        .itemCard()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Opening members")
                    } else {
                        EmptyCard("You’re the only one here", systemImage: "person.2") {
                            HeaderPill("Invite people", isProminent: true, action: onInvite)
                        }
                    }
                }
                .padding(Space.s4)
            }
            .safeAreaInset(edge: .bottom) {
                if let member {
                    let name = firstName(member.username, faces)
                    VStack(spacing: Space.s3) {
                        Text("\(name) has to accept. You stay as an admin. Until then you can cancel.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                        HeaderPill("Ask \(name)", isProminent: true, expands: true) { confirming = true }
                            .disabled(model.isWorking)
                    }
                    .padding(Space.s4)
                }
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Hand over \(group.name)", onClose: onDone)
            .confirmationDialog(member.map { "Hand \(group.name) to \(firstName($0.username, faces))?" } ?? "",
                                isPresented: $confirming, titleVisibility: .visible) {
                if let member {
                    Button("Ask \(firstName(member.username, faces))") {
                        Task { if await model.handOver(group, to: member) { onDone() } }
                    }
                    Button("Cancel", role: .cancel) {}
                }
            } message: {
                if let member { Text(Self.consequence(firstName(member.username, faces))) }
            }
        }
        .task {
            #if DEBUG
            if faces is TrailFaces {
                chosen = people.first?.username
                isLoading = false
                return
            }
            #endif
            await model.load()
            isLoading = false
        }
        .onDisappear { model.notice = nil }
    }

    /// The second paragraph is what they can see before it's finished, the third what doesn't come along. Keep it true: see `docs/groups-handover-design.md`.
    static func consequence(_ name: String) -> String {
        """
        \(name) gets full control, including removing you or deleting the group. You become an admin and can then leave. \
        Chats carry on in new encrypted rooms, and earlier messages stay readable.

        Once \(name) accepts, they can open every channel and doc, so their phone can copy them. If you cancel after that, your \
        phone puts their access back to what it was. What they’ve already seen stays seen.

        Open requests end. Each invite link works until the phone that made it turns it off. Doc comments become copies made \
        by \(name), and earlier versions of docs stay in the old rooms. Everyone turns Ask and shared availability on again.
        """
    }

    private func row(_ person: GroupMember) -> some View {
        let theme = Theme.current, isChosen = person.username == chosen
        let shown = personName(person.username, faces)
        return Button { chosen = person.username } label: {
            HStack(spacing: Space.s3) {
                MemberFace(person.username, opens: false)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(shown).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                    Text(person.roleName).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: Space.s2)
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .font(Typeface.headline).fixedIcon()
                    .foregroundStyle((isChosen ? theme.accent : theme.textSecondary).color)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
