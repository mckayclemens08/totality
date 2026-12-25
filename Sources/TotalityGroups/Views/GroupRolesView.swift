import SwiftUI
import TotalityCore
import TotalityUI

/// A group's roles (approved mockup 2026-12-23): its own first, then the built-in ones, with who has each.
struct GroupRolesView: View {
    let model: GroupsModel
    let group: Group
    @State private var making = false

    private var live: Group { model.group(group.room) ?? group }

    var body: some View {
        let waiting = model.rolesWait(for: live)
        let canEdit = model.canEditRoles(in: live)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if model.stale.contains(live.room) || live.listingIncomplete || live.roles.isIncomplete {
                    if model.refreshing {
                        LoadingCard("Roles", status: "Opening roles")
                    } else {
                        ProblemCard("Couldn’t load roles", systemImage: "exclamationmark.triangle",
                                    detail: live.roles.isIncomplete ? "@\(live.owner ?? "The owner")’s phone hasn’t sent them to this one yet." : "Check your connection.") {
                            HeaderPill("Try again", isProminent: true, expands: true) { Task { await model.load() } }
                        }
                    }
                } else {
                    if let work = model.roleWork[live.room] {
                        RoleWorkCard(work: work, isWorking: model.isWorking) { Task { await model.retryRoles(in: live) } }
                    }
                    if !waiting.isEmpty {
                        StateBanner("Waiting for \(waiting.map { "@\($0.username)" }.formatted(.list(type: .and)))", systemImage: "clock",
                                    detail: "The owner and every admin need the latest Totality before roles can change.")
                    }
                    if let notice = model.notice {
                        StateBanner(notice, systemImage: "exclamationmark.circle").onTapGesture { model.notice = nil }
                    }
                    if !live.roles.list.isEmpty {
                        VStack(spacing: Space.s4) {
                            ForEach(live.roles.list) { role in
                                NavigationLink {
                                    RoleEditorView(model: model, group: live, role: role, isNew: false) {}
                                } label: {
                                    row(role.name, people: live.members.filter { $0.customRole?.id == role.id }, opens: true)
                                }
                                .buttonStyle(.plain)
                                .disabled(!canEdit || model.isWorking)
                            }
                        }
                        .itemCard()
                    }
                    VStack(spacing: Space.s4) {
                        ForEach(GroupRole.allCases.reversed()) { role in
                            row(role.name, people: live.members.filter { $0.role == role && $0.customRole == nil }, opens: false)
                        }
                    }
                    .itemCard()
                    HeaderPill("New role", systemImage: "plus", isProminent: true, expands: true) { making = true }
                        .disabled(!canEdit || model.isWorking)
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader("Roles")
        .task { await model.askAboutRoles(in: live) }
        .onAppear { model.appeared() }
        .onDisappear { model.disappeared() }
        .navigationDestination(isPresented: $making) {
            NewRoleView(model: model, group: live) { making = false }
        }
    }

    private func row(_ name: String, people: [GroupMember], opens: Bool) -> some View {
        let theme = Theme.current
        let own = model.ownUsername?.lowercased()
        let names = people.prefix(4).map { $0.username.lowercased() == own ? "You" : "@\($0.username)" }
        let more = people.count - names.count
        return HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(name).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                Text(names.isEmpty ? "No one" : names.joined(separator: ", ") + (more > 0 ? " and \(more) more" : ""))
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: Space.s2)
            Text("\(people.count)").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
            if opens { RoleChevron() }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// How far a change has got: going, stuck with a way to try again, or waiting for the owner's phone.
struct RoleWorkCard: View {
    let work: GroupRoleWork
    let isWorking: Bool
    let retry: () -> Void

    var body: some View {
        switch work.phase {
        case .changing(let done, let total):
            VStack(alignment: .leading, spacing: Space.s3) {
                header(work.title, "person.2", "\(done) of \(total) channels and docs. Keep Totality open.")
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .tint(Theme.current.accent.color)
                    .accessibilityHidden(true)
            }
            .itemCard()
        case .failed(let detail):
            ProblemCard("Couldn’t finish \(work.title.prefix(1).lowercased())\(work.title.dropFirst())", systemImage: "exclamationmark.triangle", detail: detail) {
                HeaderPill("Try again", isProminent: true, expands: true, action: retry).disabled(isWorking)
            }
        case .waiting(let detail):
            header(work.title, "clock", detail).itemCard()
        }
    }

    private func header(_ title: String, _ image: String, _ detail: String) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            Image(systemName: image).font(Typeface.body).fixedIcon().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).font(Typeface.body)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(theme.textPrimary.color)
        .accessibilityElement(children: .combine)
    }
}

private struct RoleChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(Typeface.caption.weight(.semibold))
            .foregroundStyle(Theme.current.textSecondary.color)
            .accessibilityHidden(true)
    }
}

/// A name and a built-in role to start from.
private struct NewRoleView: View {
    let model: GroupsModel
    let group: Group
    let onDone: () -> Void
    @State private var name = ""
    @State private var start = GroupRole.member
    @State private var next: GroupCustomRole?

    private var isTaken: Bool {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return group.roles.list.contains { $0.name.lowercased() == typed }
    }

    var body: some View {
        let theme = Theme.current
        let role = GroupCustomRole(name: name, startingFrom: start, docDefault: group.docDefault)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                TextField("", text: $name, prompt: placeholder("Role name")).font(Typeface.headline).raisedField()
                if isTaken { StateBanner("Another role has this name.", systemImage: "exclamationmark.circle") }
                SectionLabel("Start from")
                FilterPills([GroupRole.guest, .member, .admin], selection: $start, title: \.name)
                VStack(spacing: Space.s4) {
                    fact("All channels", role.channels.name)
                    fact("Docs that follow group access", role.docs.roleName)
                    fact("Invite or remove people", role.people.name)
                    fact("Add and rename channels", role.addsChannels ? "Yes" : "No")
                }
                .itemCard()
                if start == .admin {
                    Text("Only the owner and admins can change roles, group settings and who can open a doc.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                HeaderPill("Next", isProminent: true, expands: true) {
                    var made = role
                    made.name = GroupNames.role(name) ?? name
                    next = made
                }
                .disabled(GroupNames.role(name) == nil || isTaken)
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader("New role")
        .navigationDestination(isPresented: Binding(get: { next != nil }, set: { if !$0 { next = nil } })) {
            if let next { RoleEditorView(model: model, group: group, role: next, isNew: true, onSaved: onDone) }
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack(spacing: Space.s2) {
            Text(title).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
            Spacer(minLength: Space.s2)
            Text(value).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
        }
        .accessibilityElement(children: .combine)
    }
}

extension GroupDocAccess {
    var roleName: String {
        switch self {
        case .noAccess: "No access"
        case .view: "View"
        case .comment: "Comment"
        case .edit: "Edit"
        }
    }
}

struct RoleEditorView: View {
    let model: GroupsModel
    let group: Group
    /// As it was when this opened, whatever other phones have done to it since.
    @State private var original: GroupCustomRole
    let isNew: Bool
    let onSaved: () -> Void
    @State private var role: GroupCustomRole
    @State private var confirming = false
    @State private var deleting = false
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    init(model: GroupsModel, group: Group, role: GroupCustomRole, isNew: Bool, onSaved: @escaping () -> Void) {
        self.model = model
        self.group = group
        self.isNew = isNew
        self.onSaved = onSaved
        _original = State(initialValue: role)
        _role = State(initialValue: role)
    }

    private var live: Group { model.group(group.room) ?? group }
    private var people: [GroupMember] { live.members.filter { $0.customRole?.id == role.id } }
    private var difference: GroupRoleDifference { model.difference(from: original, to: role, in: live) }

    /// Roles an invited person can start with: never Admin, and never one that can invite in turn.
    private var joinable: [(join: RoleJoin, name: String)] {
        [(join: RoleJoin.guest, name: GroupRole.guest.name), (join: RoleJoin.member, name: GroupRole.member.name)]
            + live.roles.list.filter { $0.id != role.id && $0.people == .neither }.map { (join: RoleJoin.role($0.id), name: $0.name) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if saving, let work = model.roleWork[live.room] { RoleWorkCard(work: work, isWorking: true) {} }
                if let notice = model.notice {
                    StateBanner(notice, systemImage: "exclamationmark.circle").onTapGesture { model.notice = nil }
                }
                SwiftUI.Group {
                    TextField("", text: $role.name, prompt: placeholder("Role name")).font(Typeface.headline).raisedField()
                    channels
                    docs
                    peopleCard
                }
                .disabled(saving)
                if !isNew {
                    HeaderPill("Delete role", systemImage: "trash", expands: true, isDestructive: true) { deleting = true }
                        .disabled(saving || model.isWorking)
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader(original.name, isBackDisabled: saving) {
            HeaderPill(saving ? "Saving…" : "Save", isProminent: true) {
                if !isNew, !people.isEmpty, difference.loses { confirming = true } else { save() }
            }
            .disabled(saving || model.isWorking || GroupNames.role(role.name) == nil || (!isNew && role == original))
        }
        .interactiveDismissDisabled(saving)
        .onDisappear { model.notice = nil }
        .confirmationDialog(takeAwayTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button("Take away", role: .destructive) { save() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(difference.sentence(for: Self.names(people), several: people.count > 1))
        }
        .sheet(isPresented: $deleting) {
            DeleteRoleView(model: model, group: live, role: original) { deleted in
                deleting = false
                if deleted { dismiss() }
            }
        }
    }

    private var takeAwayTitle: String {
        let lost = difference.losesChannels + difference.losesDocs
        return lost.count == 1 ? "Take \(lost[0]) away from \(original.name)?" : "Take access away from \(original.name)?"
    }

    static func names(_ people: [GroupMember]) -> String {
        guard people.count > 3 else { return people.map { "@\($0.username)" }.formatted(.list(type: .and)) }
        return (people.prefix(2).map { "@\($0.username)" } + ["\(people.count - 2) more"]).formatted(.list(type: .and))
    }

    private var channels: some View {
        let list = live.channels.filter { $0.kind != .adminWiki }
        let different = list.filter { role.access(toChannel: $0.room) != role.channels }.count
        return VStack(alignment: .leading, spacing: Space.s3) {
            SectionLabel("All channels, new ones too")
            FilterPills(RoleChannelAccess.allCases, selection: $role.channels, wraps: true, title: \.name)
            NavigationLink {
                RoleExceptionsView(
                    title: "Channels", search: "Search channels", everything: "all channels",
                    items: list.map { RoleExceptionItem(id: $0.room, name: $0.kind == .text || $0.kind == .voice ? $0.name : $0.name.capitalized, image: Self.image($0.kind)) },
                    options: RoleChannelAccess.allCases, name: \.name, standard: role.channels, exceptions: $role.channelExceptions,
                    footer: "People without access can still see a channel’s name."
                )
            } label: { differentIn(different, "channel") }
                .buttonStyle(.plain)
            Toggle("Add and rename channels", isOn: $role.addsChannels).font(Typeface.body).toggleStyle(GlassToggleStyle())
        }
        .itemCard()
    }

    private var docs: some View {
        let list = model.roleDocs(in: live)
        let different = list.filter { role.access(toDoc: $0.doc.room) != role.docs }.count
        return VStack(alignment: .leading, spacing: Space.s3) {
            SectionLabel("Docs that follow group access")
            FilterPills(GroupDocAccess.allCases, selection: $role.docs, wraps: true, title: \.roleName)
            NavigationLink {
                RoleExceptionsView(
                    title: "Docs", search: "Search docs", everything: "all docs",
                    items: list.map { RoleExceptionItem(id: $0.doc.room, name: $0.title, image: "doc") },
                    options: GroupDocAccess.allCases, name: \.roleName, standard: role.docs, exceptions: $role.docExceptions,
                    footer: nil
                )
            } label: { differentIn(different, "doc") }
                .buttonStyle(.plain)
        }
        .itemCard()
        .task { if model.docsLoadState[live.room] == nil { await model.loadDocs(in: live) } }
    }

    private var peopleCard: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionLabel("People")
            FilterPills(RolePeopleAccess.allCases, selection: $role.people, wraps: true, title: \.name)
            if role.people != .neither {
                RoleMenuRow(title: "Invited people join as", image: nil, options: joinable.map(\.join), selection: $role.joinAs, isDifferent: false) { join in
                    joinable.first { $0.join == join }?.name ?? GroupRole.member.name
                }
            }
        }
        .itemCard()
    }

    private func differentIn(_ count: Int, _ noun: String) -> some View {
        HStack(spacing: Space.s2) {
            Text("Different in").font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
            Spacer(minLength: Space.s2)
            Text(count == 0 ? "None" : "\(count) \(noun)\(count == 1 ? "" : "s")")
                .font(Typeface.callout)
                .foregroundStyle(Theme.current.textSecondary.color)
            RoleChevron()
        }
        .frame(minHeight: Metric.headerButton)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    static func image(_ kind: ChannelKind) -> String {
        switch kind {
        case .forum: "text.bubble"
        case .calendar: "calendar"
        case .wiki, .adminWiki: "book"
        case .voice: "speaker.wave.2"
        case .text, .doc: "number"
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        model.notice = nil
        Task {
            let done = await model.saveRole(role, replacing: isNew ? nil : original, in: live)
            saving = false
            // Saved but not finished everywhere: the Roles page says what's left, with a way to try again.
            guard done || live.roles.role(role.id)?.name == GroupNames.role(role.name) && model.notice == nil else { return }
            if isNew { onSaved() } else { dismiss() }
        }
    }
}

private struct RoleExceptionItem: Identifiable {
    let id: String
    let name: String
    let image: String
}

/// Every channel or doc with a menu each. What differs from the role's own setting is in bold.
private struct RoleExceptionsView<Access: Hashable>: View {
    let title: String
    let search: String
    let everything: String
    let items: [RoleExceptionItem]
    let options: [Access]
    let name: (Access) -> String
    let standard: Access
    @Binding var exceptions: [String: Access]
    let footer: String?
    @State private var query = ""

    var body: some View {
        let shown = query.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(query) }
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                SearchBox(search, text: $query)
                if shown.isEmpty {
                    EmptyCard(items.isEmpty ? "No \(title.lowercased()) yet" : "No matches", systemImage: "magnifyingglass")
                } else {
                    VStack(spacing: Space.s1) {
                        ForEach(shown) { item in
                            let now = exceptions[item.id] ?? standard
                            RoleMenuRow(title: item.name, image: item.image, options: options, selection: Binding(
                                get: { now }, set: { exceptions[item.id] = $0 == standard ? nil : $0 }
                            ), isDifferent: now != standard, label: name, standard: standard, everything: everything)
                        }
                    }
                    .itemCard()
                }
                if let footer {
                    Text(footer).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader(title)
    }
}

/// A name and what it's set to, opening a menu.
struct RoleMenuRow<Access: Hashable>: View {
    let title: String
    let image: String?
    let options: [Access]
    @Binding var selection: Access
    let isDifferent: Bool
    let label: (Access) -> String
    let standard: Access?
    let everything: String

    init(title: String, image: String?, options: [Access], selection: Binding<Access>, isDifferent: Bool,
         label: @escaping (Access) -> String, standard: Access? = nil, everything: String = "") {
        self.title = title
        self.image = image
        self.options = options
        _selection = selection
        self.isDifferent = isDifferent
        self.label = label
        self.standard = standard
        self.everything = everything
    }

    var body: some View {
        let theme = Theme.current
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { option in
                    Text(option == standard ? "\(label(option)) (\(everything))" : label(option)).tag(option)
                }
            }
        } label: {
            HStack(spacing: Space.s3) {
                if let image {
                    Image(systemName: image).font(Typeface.callout).fixedIcon()
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(width: Space.s5)
                        .accessibilityHidden(true)
                }
                Text(title).font(Typeface.body).foregroundStyle(theme.textPrimary.color).multilineTextAlignment(.leading)
                Spacer(minLength: Space.s2)
                Text(label(selection))
                    .font(isDifferent ? Typeface.callout.weight(.semibold) : Typeface.callout)
                    .foregroundStyle((isDifferent ? theme.textPrimary : theme.textSecondary).color)
                Image(systemName: "chevron.up.chevron.down").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            .frame(minHeight: Metric.headerButton)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("\(title), \(label(selection))")
    }
}

/// Everyone with the role moves to another before it goes.
private struct DeleteRoleView: View {
    let model: GroupsModel
    let group: Group
    let role: GroupCustomRole
    let onDone: (Bool) -> Void
    @State private var choice = GroupRoleChoice.base(.member)
    @State private var working = false

    private var live: Group { model.group(group.room) ?? group }

    var body: some View {
        let theme = Theme.current
        let people = live.members.filter { $0.customRole?.id == role.id }
        let choices = [GroupRoleChoice.base(.guest), .base(.member)] + live.roles.list.filter { $0.id != role.id }.map { GroupRoleChoice.custom($0.id) }
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text("Delete \(role.name)?")
                    .font(Typeface.screenTitle)
                    .accessibilityAddTraits(.isHeader)
                if !people.isEmpty {
                    Text("Move \(RoleEditorView.names(people)) to").font(Typeface.body)
                    FilterPills(choices, selection: $choice, wraps: true, title: title).disabled(working)
                    Text(choice == .base(.guest) ? "They lose every channel and doc until someone adds them."
                        : model.difference(from: .custom(role.id), to: choice, in: live).sentence(for: RoleEditorView.names(people), several: people.count > 1))
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if working, let work = model.roleWork[live.room] { RoleWorkCard(work: work, isWorking: true) {} }
                if let notice = model.notice { StateBanner(notice, systemImage: "exclamationmark.circle") }
                HeaderPill(working ? "Deleting…" : people.isEmpty ? "Delete role" : "Move them and delete", expands: true, isDestructive: true) {
                    working = true
                    model.notice = nil
                    Task {
                        let done = await model.deleteRole(role, movingTo: choice, in: live)
                        working = false
                        if done || live.roles.role(role.id) == nil { onDone(true) }
                    }
                }
                .disabled(working || model.isWorking)
                HeaderPill("Cancel", expands: true) { onDone(false) }.disabled(working)
            }
            .foregroundStyle(theme.textPrimary.color)
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .halfSheet()
        .interactiveDismissDisabled(working)
    }

    private func title(_ choice: GroupRoleChoice) -> String {
        switch choice {
        case .base(let role): role.name
        case .custom(let id): live.roles.role(id)?.name ?? ""
        }
    }
}
