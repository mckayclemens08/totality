import SwiftUI
import TotalityCore
import TotalityUI

/// Who can open one group doc (mockup screen 10): a level per role and personal overrides.
/// A personal level overrides the role. Restoring someone previews the level they'll inherit.
struct DocumentAccessView: View {
    let model: GroupsModel
    let group: Group
    let doc: GroupDoc
    /// The doc is a whole folder, and every file in it is opened by the same people.
    var isFolder = false

    @State private var phase: Phase = .loading
    @State private var saveFailed = false
    @State private var confirmingRestore = false
    @State private var addingPerson = false
    @State private var requests: [GroupDocAccessRequest] = []
    @State private var retrying = false
    /// Everything saved after a retry, shown until the next change.
    @State private var finished = false

    enum Phase: Equatable {
        case loading
        case ready(GroupDocAccessSnapshot)
        case failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                switch phase {
                case .loading:
                    loading
                case .failed(let message):
                    ProblemCard("Couldn’t load permissions", systemImage: "exclamationmark.triangle", detail: message) {
                        HeaderPill("Try again", isProminent: true) { Task { await load() } }
                    }
                case .ready(let snapshot):
                    if let report, !report.changes.isEmpty, retrying || finished || !report.failed.isEmpty {
                        reportCard(report, snapshot)
                    } else if saveFailed {
                        failedBanner
                    }
                    if model.isWorking, !retrying { loading }
                    ready(snapshot)
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader(isFolder ? "Folder access" : "Doc access")
        .task(id: model.privateMessageRevision) { await load() }
        .confirmationDialog("Use the group’s access?", isPresented: $confirmingRestore, titleVisibility: .visible) {
            Button("Restore group access") { Task { await restoreGroup() } }
        } message: {
            Text("Personal levels are removed. Guests lose access.")
        }
    }

    private var loading: some View {
        HStack(spacing: Space.s2) {
            Spacer(minLength: 0)
            ProgressView("Checking permissions…")
                .font(Typeface.callout)
                .foregroundStyle(Theme.current.textSecondary.color)
            Spacer(minLength: 0)
        }
        .padding(.vertical, Space.s4)
    }

    private var report: GroupDocAccessReport? { model.accessReport.flatMap { $0.room == doc.room ? $0 : nil } }

    /// Which people's changes went through, with one button for the ones that didn't (approved mockup X80).
    @ViewBuilder
    private func reportCard(_ report: GroupDocAccessReport, _ snapshot: GroupDocAccessSnapshot) -> some View {
        let theme = Theme.current
        let failed = report.failed
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                Image(systemName: failed.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(Typeface.headline)
                    .accessibilityHidden(true)
                Text(report.summary).font(Typeface.headline)
            }
            .foregroundStyle(theme.textPrimary.color)
            if !failed.isEmpty {
                Text((failed.count == 1 ? "1 change did not apply." : "\(failed.count) changes did not apply.")
                    + " Former readers may still hold earlier versions of this \(isFolder ? "folder" : "doc").")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.danger.color)
                HStack(spacing: Space.s2) {
                    HeaderPill("Close", expands: true) { close() }
                    HeaderPill(retrying ? "Trying again…" : "Try \(failed.count) again", isProminent: true, expands: true) {
                        Task { await retry(report, snapshot) }
                    }
                }
                .disabled(model.isWorking || retrying)
            } else {
                HeaderPill("Done", expands: true) { close() }
            }
        }
        .itemCard()
        AccessLabel("Per-person status")
        VStack(spacing: Space.s2) {
            ForEach(report.changes) { change in
                HStack(spacing: Space.s3) {
                    MemberFace(change.username)
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text("@\(change.username)").font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                        Text(change.access == .noAccess ? (change.saved ? "Removed" : "Remove") : "Set to \(change.access.label)")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer(minLength: Space.s2)
                    Text(change.saved ? "Saved" : retrying ? "Pending" : "Failed")
                        .font(Typeface.caption.weight(.medium))
                        .foregroundStyle((change.saved || retrying ? theme.textSecondary : theme.danger).color)
                }
                .itemCard()
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func close() {
        model.accessReport = nil
        finished = false
        saveFailed = false
    }

    private func retry(_ report: GroupDocAccessReport, _ snapshot: GroupDocAccessSnapshot) async {
        retrying = true
        finished = await model.retryAccess(report, for: snapshot, in: model.group(group.room) ?? group)
        saveFailed = !finished
        await load()
        retrying = false
    }

    private var failedBanner: some View {
        StateBanner(
            "Couldn’t save changes. Previous permissions still apply.",
            systemImage: "exclamationmark.circle",
            detail: model.notice
        )
        .onTapGesture { saveFailed = false }
    }

    @ViewBuilder
    private func ready(_ snapshot: GroupDocAccessSnapshot) -> some View {
        if !requests.isEmpty {
            AccessLabel("Requests")
            VStack(spacing: Space.s2) {
                ForEach(requests) { request in requestRow(request, snapshot) }
            }
        }
        AccessLabel("Roles")
        VStack(spacing: Space.s2) {
            ForEach(GroupDocAccessSnapshot.roles) { role in
                NavigationLink {
                    RoleAccessView(snapshot: snapshot, role: role, isFolder: isFolder, isWorking: model.isWorking) { grants in
                        await save(grants, snapshot)
                    }
                } label: {
                    AccessRow(
                        title: role.pluralName,
                        detail: snapshot.access(for: role).label + (snapshot.isGroupDefault(role) ? " · Group default" : ""),
                        showsChevron: snapshot.canChange(role)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!snapshot.canChange(role) || model.isWorking)
            }
            ForEach(snapshot.customRoles) { role in
                NavigationLink {
                    CustomRoleAccessView(snapshot: snapshot, role: role, isFolder: isFolder, isWorking: model.isWorking) { await save($0, for: role, snapshot) }
                } label: {
                    AccessRow(
                        title: role.name,
                        detail: snapshot.access(for: role).label + (snapshot.access(for: role) == role.docs ? " · Role default" : ""),
                        showsChevron: true
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.isWorking)
            }
        }

        AccessLabel("People")
        if snapshot.overrides.isEmpty {
            EmptyCard("No custom rules", systemImage: "person.2")
        } else {
            VStack(spacing: Space.s2) {
                ForEach(snapshot.overrides) { member in
                    NavigationLink {
                        PersonAccessView(snapshot: snapshot, member: member, isWorking: model.isWorking) { grants in
                            await save(grants, snapshot)
                        }
                    } label: {
                        AccessRow(
                            person: member,
                            detail: member.roleName + " · " + (snapshot.override(for: member)?.label ?? ""),
                            showsChevron: snapshot.canChange(member.role)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!snapshot.canChange(member.role) || model.isWorking)
                }
            }
        }
        if !snapshot.addable.isEmpty {
            HeaderPill("+ Add a person") { addingPerson = true }
                .disabled(model.isWorking)
                .navigationDestination(isPresented: $addingPerson) {
                    AddPersonAccessView(snapshot: snapshot, isWorking: model.isWorking) { grants in
                        await save(grants, snapshot)
                    }
                }
        }

        if snapshot.restricted {
            HeaderPill("Restore group access", expands: true) { confirmingRestore = true }
                .padding(.top, Space.s3)
                .disabled(model.isWorking)
        }
    }

    private func requestRow(_ request: GroupDocAccessRequest, _ snapshot: GroupDocAccessSnapshot) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                MemberFace(request.username)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("@\(request.username)")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                    Text("Asks to view")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: Space.s2) {
                HeaderPill("Approve", isProminent: true, expands: true) { Task { await answer(request, approve: true, snapshot) } }
                HeaderPill("Decline", expands: true) { Task { await answer(request, approve: false, snapshot) } }
            }
            .disabled(model.isWorking)
        }
        .itemCard()
    }

    private func answer(_ request: GroupDocAccessRequest, approve: Bool, _ snapshot: GroupDocAccessSnapshot) async {
        saveFailed = false
        model.notice = nil
        let done = await model.answer(request, approve: approve, snapshot: snapshot, in: model.group(group.room) ?? group)
        saveFailed = !done
        await load()
    }

    private func load() async {
        if case .ready = phase {} else { phase = .loading }
        do {
            let live = model.group(group.room) ?? group
            let snapshot = try await model.docAccessSnapshot(doc, in: live)
            requests = (try? await model.accessRequests(for: snapshot, in: live)) ?? []
            phase = .ready(snapshot)
        } catch {
            phase = .failed(GroupsModel.describe(error))
        }
    }

    private func save(_ grants: GroupDocGrants, _ snapshot: GroupDocAccessSnapshot) async -> Bool {
        saveFailed = false
        finished = false
        model.notice = nil
        let saved = await model.saveDocAccess(grants, for: snapshot, in: model.group(group.room) ?? group)
        saveFailed = !saved
        await load()
        return saved
    }

    /// A doc that follows the group takes a role's level from the role, so that's what changes.
    private func save(_ access: GroupDocAccess, for role: GroupCustomRole, _ snapshot: GroupDocAccessSnapshot) async {
        guard !snapshot.restricted else {
            _ = await save(snapshot.setting(access, for: role), snapshot)
            return
        }
        saveFailed = false
        model.notice = nil
        var role = role
        role.docExceptions[doc.room] = access == role.docs ? nil : access
        saveFailed = !(await model.saveRole(role, in: model.group(group.room) ?? group))
        await load()
    }

    private func restoreGroup() async {
        saveFailed = false
        model.notice = nil
        let restored = await model.restoreGroupAccess(doc, in: model.group(group.room) ?? group)
        saveFailed = !restored
        await load()
    }
}

// MARK: - Role, person and add screens

/// One role's level for this doc.
private struct RoleAccessView: View {
    let snapshot: GroupDocAccessSnapshot
    let role: GroupRole
    let isFolder: Bool
    let isWorking: Bool
    let save: (GroupDocGrants) async -> Bool
    @State private var level: GroupDocAccess
    @Environment(\.dismiss) private var dismiss

    init(snapshot: GroupDocAccessSnapshot, role: GroupRole, isFolder: Bool, isWorking: Bool, save: @escaping (GroupDocGrants) async -> Bool) {
        self.isFolder = isFolder
        self.snapshot = snapshot
        self.role = role
        self.isWorking = isWorking
        self.save = save
        _level = State(initialValue: snapshot.access(for: role))
    }

    var body: some View {
        AccessScreen(title: role.pluralName) {
            AccessLabel("\(role.pluralName) · \(isFolder ? "This folder" : "This doc")")
            LevelPicker(selection: $level, options: GroupDocAccessSnapshot.levels)
            AccessButton("Save role access", warning: snapshot.warning(role, from: snapshot.access(for: role), to: level), disabled: isWorking || level == snapshot.access(for: role)) {
                _ = await save(snapshot.setting(level, for: role)); dismiss()
            }
        }
    }
}

/// One of the group's own roles in this doc.
private struct CustomRoleAccessView: View {
    let snapshot: GroupDocAccessSnapshot
    let role: GroupCustomRole
    let isFolder: Bool
    let isWorking: Bool
    let save: (GroupDocAccess) async -> Void
    @State private var level: GroupDocAccess
    @Environment(\.dismiss) private var dismiss

    init(snapshot: GroupDocAccessSnapshot, role: GroupCustomRole, isFolder: Bool, isWorking: Bool, save: @escaping (GroupDocAccess) async -> Void) {
        self.isFolder = isFolder
        self.snapshot = snapshot
        self.role = role
        self.isWorking = isWorking
        self.save = save
        _level = State(initialValue: snapshot.access(for: role))
    }

    var body: some View {
        AccessScreen(title: role.name) {
            AccessLabel("\(role.name) · \(isFolder ? "This folder" : "This doc")")
            LevelPicker(selection: $level, options: GroupDocAccessSnapshot.levels)
            AccessButton("Save role access", disabled: isWorking || level == snapshot.access(for: role)) {
                await save(level); dismiss()
            }
        }
    }
}

/// One person's personal level, with a way back to their role's level.
private struct PersonAccessView: View {
    let snapshot: GroupDocAccessSnapshot
    let member: GroupMember
    let isWorking: Bool
    let save: (GroupDocGrants) async -> Bool
    @State private var level: GroupDocAccess
    @Environment(\.dismiss) private var dismiss

    init(snapshot: GroupDocAccessSnapshot, member: GroupMember, isWorking: Bool, save: @escaping (GroupDocGrants) async -> Bool) {
        self.snapshot = snapshot
        self.member = member
        self.isWorking = isWorking
        self.save = save
        _level = State(initialValue: snapshot.override(for: member) ?? snapshot.roleAccess(for: member))
    }

    var body: some View {
        AccessScreen(title: "@\(member.username)") {
            AccessRow(person: member, detail: member.roleName + " · " + (snapshot.override(for: member)?.label ?? ""), showsChevron: false)
            LevelPicker(selection: $level, options: GroupDocAccessSnapshot.levels)
            AccessButton("Save", warning: snapshot.warning("@\(member.username)", from: snapshot.override(for: member) ?? snapshot.roleAccess(for: member), to: level), disabled: isWorking || level == snapshot.override(for: member)) {
                _ = await save(snapshot.setting(level, for: member)); dismiss()
            }
            Text("@\(member.username) gets \(snapshot.roleAccess(for: member).label) \(member.customRole.map { "from the \($0.name) role" } ?? "as one of the \(member.role.pluralName.lowercased())") unless you choose something here.")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
            AccessButton("Use the group’s access", prominent: false,
                         warning: snapshot.override(for: member).flatMap { snapshot.warning("@\(member.username)", from: $0, to: snapshot.roleAccess(for: member)) },
                         disabled: isWorking) {
                _ = await save(snapshot.removingOverride(for: member)); dismiss()
            }
        }
    }
}

/// Gives someone in the group a personal level.
private struct AddPersonAccessView: View {
    let snapshot: GroupDocAccessSnapshot
    let isWorking: Bool
    let save: (GroupDocGrants) async -> Bool
    @State private var query = ""
    @State private var chosen: GroupMember?
    @State private var level: GroupDocAccess = .view
    @Environment(\.dismiss) private var dismiss

    private var matches: [GroupMember] {
        let typed = GroupsModel.handle(query)
        guard !typed.isEmpty else { return snapshot.addable }
        return snapshot.addable.filter { $0.username.lowercased().contains(typed) }
    }

    var body: some View {
        let theme = Theme.current
        AccessScreen(title: "Add a person") {
            HStack(spacing: Space.s2) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
                TextField("", text: $query, prompt: placeholder("Search the group"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
            }
            .raisedField()
            VStack(spacing: Space.s2) {
                ForEach(matches) { member in
                    Button {
                        chosen = member
                        level = snapshot.roleAccess(for: member)
                    } label: {
                        AccessRow(
                            person: member,
                            detail: member.roleName + " · " + snapshot.roleAccess(for: member).label,
                            showsChevron: false,
                            checked: chosen == member
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            if let chosen {
                LevelPicker(selection: $level, options: GroupDocAccessSnapshot.levels)
                AccessButton("Add @\(chosen.username)", warning: snapshot.warning("@\(chosen.username)", from: snapshot.roleAccess(for: chosen), to: level), disabled: isWorking) {
                    _ = await save(snapshot.setting(level, for: chosen)); dismiss()
                }
            }
        }
    }
}

// MARK: - Parts

private struct AccessScreen<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) { content }
                .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader(title)
    }
}

private struct AccessLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Typeface.caption.weight(.semibold))
            .foregroundStyle(Theme.current.textSecondary.color)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct AccessRow: View {
    let title: String
    let detail: String
    let person: GroupMember?
    let showsChevron: Bool
    let checked: Bool

    init(title: String, detail: String, showsChevron: Bool, checked: Bool = false) {
        self.title = title
        self.detail = detail
        self.person = nil
        self.showsChevron = showsChevron
        self.checked = checked
    }

    init(person: GroupMember, detail: String, showsChevron: Bool, checked: Bool = false) {
        self.title = "@\(person.username)"
        self.detail = detail
        self.person = person
        self.showsChevron = showsChevron
        self.checked = checked
    }

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            if let person {
                MemberFace(person.username, opens: false)
            }
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                if !detail.isEmpty {
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer(minLength: Space.s2)
            if checked {
                Image(systemName: "checkmark")
                    .font(Typeface.callout.weight(.semibold))
                    .foregroundStyle(theme.accent.color)
                    .accessibilityHidden(true)
            } else if showsChevron {
                Image(systemName: "chevron.right")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .itemCard()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

private struct LevelPicker: View {
    @Binding var selection: GroupDocAccess
    let options: [GroupDocAccess]

    var body: some View {
        VStack(spacing: Space.s2) {
            ForEach(options, id: \.self) { option in
                Button { selection = option } label: {
                    AccessRow(title: option.label, detail: "", showsChevron: false, checked: selection == option)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// What to confirm before access changes.
private struct AccessWarning: Identifiable {
    let title: String
    let button: String
    let message: String
    var id: String { title }
}

private extension GroupDocAccessSnapshot {
    /// Giving a doc its own access is confirmed, and so is taking editing of a database away: its editors have
    /// views nobody else gets.
    func warning(_ who: String, from old: GroupDocAccess, to new: GroupDocAccess) -> AccessWarning? {
        warning(who, from: old, to: new,
                losing: "\(who) stops receiving editors’ views and new ones are locked with a new key. A view \(who) already opened may stay on their phone.")
    }

    func warning(_ role: GroupRole, from old: GroupDocAccess, to new: GroupDocAccess) -> AccessWarning? {
        warning(role.pluralName, from: old, to: new,
                losing: "\(role.pluralName) stop receiving editors’ views, unless they can edit by name, and new ones are locked with a new key. Views they already opened may stay on their phones.")
    }

    private func warning(_ who: String, from old: GroupDocAccess, to new: GroupDocAccess, losing: String) -> AccessWarning? {
        let earlier = "Earlier versions stay readable to people who could open it before."
        if doc.docKind == .database, old == .edit, new != .edit {
            let level = switch new {
            case .edit: "can edit"
            case .comment: "comment only"
            case .view: "view only"
            case .noAccess: "no access"
            }
            return AccessWarning(title: "Change \(who) to \(level)?", button: "Change to \(level)",
                                 message: losing + (restricted ? "" : " " + earlier))
        }
        return restricted ? nil : AccessWarning(title: "Restrict access?", button: "Restrict access", message: earlier)
    }
}

/// The card that asks before access changes (approved editors' views mockup).
private struct AccessConfirmSheet: View {
    let warning: AccessWarning
    let confirm: () -> Void
    @State private var height: CGFloat = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(warning.title)
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(warning.message)
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                VStack(spacing: Space.s3) {
                    HeaderPill(warning.button, isProminent: true, expands: true) {
                        dismiss()
                        confirm()
                    }
                    HeaderPill("Cancel", expands: true) { dismiss() }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(Space.s4)
            .padding(.top, Space.s3)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Backdrop().ignoresSafeArea())
        .presentationDetents(height > 0 ? [.height(height)] : [.medium])
        .presentationDragIndicator(.visible)
    }
}

private struct AccessButton: View {
    let title: String
    let prominent: Bool
    let disabled: Bool
    let action: () async -> Void
    let warning: AccessWarning?
    @State private var confirming: AccessWarning?
    @State private var running = false

    init(_ title: String, prominent: Bool = true, warning: AccessWarning? = nil, disabled: Bool, action: @escaping () async -> Void) {
        self.title = title
        self.prominent = prominent
        self.warning = warning
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        HeaderPill(title, isProminent: prominent, expands: true) {
            if let warning { confirming = warning } else { save() }
        }
        .disabled(disabled || running)
        .sheet(item: $confirming) { warning in AccessConfirmSheet(warning: warning) { save() } }
    }

    private func save() {
        guard !disabled, !running else { return }
        running = true
        Task {
            await action()
            running = false
        }
    }
}

extension GroupRole {
    var pluralName: String {
        switch self {
        case .guest: "Guests"
        case .member: "Members"
        case .admin: "Admins"
        case .owner: "Owner"
        }
    }
}
