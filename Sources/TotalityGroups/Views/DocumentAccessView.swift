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

    @Environment(\.isOffline) private var disconnected
    @Environment(\.peopleFaces) private var faces
    @State private var attempt = UUID()
    private var offline: Bool {
        #if DEBUG
        if model.debugDocs { return model.debugDocState == "offline" }
        #endif
        return disconnected || model.docNeedsInternet(in: group)
    }

    @State private var phase: Phase = .loading
    @State private var saveFailed = false
    @State private var confirmingRestore = false
    @State private var addingPerson = false
    @State private var requests: [GroupDocAccessRequest] = []
    @State private var retrying = false
    /// Everything saved after a retry, shown until the next change.
    @State private var finished = false
    @State private var confirming: PendingChange?
    /// The folder the open file is in, when it gets its access from that.
    var folderName: String?
    /// Shown as a sheet of its own, not pushed from the open doc.
    var isSheet = false

    private struct PendingChange: Identifiable {
        let warning: AccessWarning
        let run: () async -> Void
        var id: String { warning.id }
    }

    enum Phase: Equatable, Sendable {
        case loading
        case saved([SavedGroup.AccessRow])
        case ready(GroupDocAccessSnapshot)
        case failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                switch phase {
                case .loading:
                    loading
                case .saved(let rows):
                    savedList(rows)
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
                    ready(snapshot)
                        .disabled(offline)
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .modifier(AccessHeader(isSheet: isSheet))
        .sheet(item: $confirming) { change in
            AccessConfirmSheet(warning: change.warning) { Task { await change.run() } }
        }
        .task(id: offline) { await load() }
        .task(id: model.privateMessageRevision) { await refreshRequests() }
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
                        Text(personName(change.username, faces)).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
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
        guard !offline else { return }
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
        VStack(spacing: 0) {
            ForEach(GroupDocAccessSnapshot.roles) { role in
                let level = snapshot.access(for: role)
                levelMenu(level, can: snapshot.canChange(role)) { next in
                    choose(snapshot.warning(role, from: level, to: next)) { _ = await save(snapshot.setting(next, for: role), snapshot) }
                } label: {
                    AccessLine(title: role.pluralName, level: level) {
                        TileIconSquare(role == .guest ? "person" : "person.2", color: Self.tone(role))
                    }
                }
                if role != .guest || !snapshot.customRoles.isEmpty || !snapshot.overrides.isEmpty { RowLine() }
            }
            ForEach(snapshot.customRoles) { role in
                let level = snapshot.access(for: role)
                levelMenu(level, can: true) { next in
                    choose(nil) { await save(next, for: role, snapshot) }
                } label: {
                    AccessLine(title: role.name, level: level) {
                        TileIconSquare("person.2", color: CoverTone.tone(for: role.name).color)
                    }
                }
                if role.id != snapshot.customRoles.last?.id || !snapshot.overrides.isEmpty { RowLine() }
            }
            ForEach(snapshot.overrides) { member in
                let level = snapshot.override(for: member) ?? snapshot.roleAccess(for: member)
                levelMenu(level, can: snapshot.canChange(member.role)) { next in
                    choose(snapshot.warning(personName(member.username, faces), from: level, to: next)) { _ = await save(snapshot.setting(next, for: member), snapshot) }
                } more: {
                    Button("Use the group’s access", systemImage: "arrow.uturn.backward") {
                        choose(snapshot.warning(personName(member.username, faces), from: level, to: snapshot.roleAccess(for: member))) {
                            _ = await save(snapshot.removingOverride(for: member), snapshot)
                        }
                    }
                } label: {
                    AccessLine(title: personName(member.username, faces), level: level) { MemberFace(member.username, opens: false) }
                }
                if member.id != snapshot.overrides.last?.id { RowLine() }
            }
        }
        .itemCard()
        if !snapshot.addable.isEmpty {
            HeaderPill("+ Add a person", expands: true, primaryText: true) { addingPerson = true }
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
        if let folderName {
            Text("\(folderName), the folder this is in, gives members \(snapshot.access(for: .member).folderWord).")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
        }
    }

    private static func tone(_ role: GroupRole) -> Color {
        switch role {
        case .admin, .owner: ContentTone.purple.color
        case .member: CoverTone.all[0].color
        case .guest: Theme.current.textSecondary.color
        }
    }

    /// A row that opens the four levels, the one in force ticked.
    private func levelMenu<More: View, Label: View>(
        _ level: GroupDocAccess, can: Bool, set: @escaping (GroupDocAccess) -> Void,
        @ViewBuilder more: () -> More = { EmptyView() }, @ViewBuilder label: () -> Label
    ) -> some View {
        Menu {
            ForEach(GroupDocAccessSnapshot.levels.reversed(), id: \.self) { option in
                Button { if option != level { set(option) } } label: {
                    SwiftUI.Label(option.shortLabel, systemImage: option == level ? "checkmark" : option.symbol)
                }
                .accessibilityAddTraits(option == level ? .isSelected : [])
            }
            more()
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .disabled(!can || model.isWorking)
    }

    /// Some changes are asked about first.
    private func choose(_ warning: AccessWarning?, _ action: @escaping () async -> Void) {
        if let warning {
            confirming = PendingChange(warning: warning, run: action)
        } else {
            Task { await action() }
        }
    }

    private func requestRow(_ request: GroupDocAccessRequest, _ snapshot: GroupDocAccessSnapshot) -> some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                MemberFace(request.username)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text(personName(request.username, faces))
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
        guard !offline else { return }
        saveFailed = false
        model.notice = nil
        let done = await model.answer(request, approve: approve, snapshot: snapshot, in: model.group(group.room) ?? group)
        saveFailed = !done
        await load()
    }

    @ViewBuilder private func savedList(_ rows: [SavedGroup.AccessRow]) -> some View {
        StateBanner("Offline · Last known permissions", systemImage: "wifi.slash")
        LazyVStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                AccessLine(title: row.username.map { personName($0, faces) } ?? row.title, level: row.level) {
                    if let username = row.username {
                        MemberFace(username, opens: false)
                    } else {
                        TileIconSquare(row.role == .guest ? "person" : "person.2",
                                       color: row.role.map(Self.tone) ?? CoverTone.tone(for: row.title).color)
                    }
                }
                if index + 1 < rows.count { RowLine() }
            }
        }
        .itemCard()
        if let folderName, let level = rows.first(where: { $0.role == .member })?.level {
            Text("\(folderName), the folder this is in, gives members \(level.folderWord).")
                .font(Typeface.caption)
                .foregroundStyle(Theme.current.textSecondary.color)
        }
    }

    private func refreshRequests() async {
        guard case .ready(let snapshot) = phase, !offline else { return }
        let id = attempt
        let pending = try? await model.accessRequests(for: snapshot, in: model.group(group.room) ?? group)
        guard !Task.isCancelled, id == attempt, !offline else { return }
        requests = pending ?? []
    }

    /// A room read may ignore cancellation. End the wait independently of that read.
    static func check(timeout: Duration = .seconds(4),
                      read: @escaping @MainActor () async throws -> GroupDocAccessSnapshot) async -> Phase {
        let (stream, result) = AsyncStream<Phase>.makeStream()
        let worker = Task<Void, Never> {
            do { result.yield(.ready(try await read())) }
            catch { result.yield(.failed(GroupsModel.describe(error))) }
        }
        let timer = Task {
            do { try await Task.sleep(for: timeout) } catch { return }
            result.finish()
        }
        defer { worker.cancel(); timer.cancel(); result.finish() }
        var iterator = stream.makeAsyncIterator()
        return await iterator.next() ?? .failed("Check your connection and try again.")
    }

    private func load() async {
        let id = UUID()
        attempt = id
        requests = []
        let live = model.group(group.room) ?? group
        #if DEBUG
        if model.debugDocs {
            let sample = GroupsModel.sampleDocAccess(doc, in: live)
            phase = offline ? .saved(SavedGroup.AccessRow.rows(sample)) : .ready(sample)
            return
        }
        #endif
        if offline {
            addingPerson = false
            confirming = nil
            confirmingRestore = false
            if let rows = model.lastAccess(doc, in: live) {
                phase = .saved(rows)
            } else if case .ready(let previous) = phase, !model.closed,
                      model.rooms.membership(in: doc.room) == .joined, model.ownRole(in: live)?.manages == true {
                phase = .saved(SavedGroup.AccessRow.rows(previous))
            } else {
                phase = .failed("No saved permissions. Connect to the internet and try again.")
            }
            return
        }
        if case .ready = phase {} else { phase = .loading }
        let next = await Self.check {
            do { return try await model.docAccessSnapshot(doc, in: live) }
            catch SharedRoomError.notAllowed {
                if !Task.isCancelled, attempt == id { model.forgetAccess(doc, in: live) }
                throw SharedRoomError.notAllowed
            }
        }
        guard !Task.isCancelled, attempt == id else { return }
        if offline {
            phase = model.lastAccess(doc, in: live).map(Phase.saved)
                ?? .failed("No saved permissions. Connect to the internet and try again.")
            return
        }
        phase = next
        if case .ready(let snapshot) = next {
            model.rememberAccess(snapshot, in: live)
            await refreshRequests()
        }
    }

    private func save(_ grants: GroupDocGrants, _ snapshot: GroupDocAccessSnapshot) async -> Bool {
        guard !offline else { return false }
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
        guard !offline else { return }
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
        guard !offline else { return }
        saveFailed = false
        model.notice = nil
        let restored = await model.restoreGroupAccess(doc, in: model.group(group.room) ?? group)
        saveFailed = !restored
        await load()
    }
}

// MARK: - Adding a person

/// Gives someone in the group a personal level.
private struct AddPersonAccessView: View {
    let snapshot: GroupDocAccessSnapshot
    let isWorking: Bool
    let save: (GroupDocGrants) async -> Bool
    @State private var query = ""
    @State private var chosen: GroupMember?
    @State private var level: GroupDocAccess = .view
    @Environment(\.peopleFaces) private var faces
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
                AccessButton("Add \(personName(chosen.username, faces))", warning: snapshot.warning(personName(chosen.username, faces), from: snapshot.roleAccess(for: chosen), to: level), disabled: isWorking) {
                    _ = await save(snapshot.setting(level, for: chosen)); dismiss()
                }
            }
        }
    }
}

// MARK: - Parts

private struct AccessHeader: ViewModifier {
    let isSheet: Bool
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        if isSheet {
            content.sheetHeader("Who can open it", close: "Close", onClose: { dismiss() })
        } else {
            content.pushedHeader("Who can open it")
        }
    }
}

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

private struct AccessLine<Face: View>: View {
    let title: String
    let level: GroupDocAccess
    @ViewBuilder let face: Face
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s1))
            : AnyLayout(HStackLayout(spacing: Space.s3))
        HStack(spacing: Space.s3) {
            face
            layout {
                Text(title).font(Typeface.tileRow.weight(.medium)).foregroundStyle(theme.textPrimary.color)
                if !typeSize.isAccessibilitySize { Spacer(minLength: Space.s2) }
                Text(level.shortLabel).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Space.s3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

extension GroupDocAccess {
    /// The one word a row and its menu use.
    var shortLabel: String {
        switch self {
        case .edit: "Edit"
        case .comment: "Comment"
        case .view: "View"
        case .noAccess: "No access"
        }
    }

    var folderWord: String { self == .noAccess ? "no access" : shortLabel }

    var symbol: String {
        switch self {
        case .edit: "pencil"
        case .comment: "bubble"
        case .view: "eye"
        case .noAccess: "hand.raised"
        }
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

    @Environment(\.peopleFaces) private var faces

    var body: some View {
        let theme = Theme.current
        HStack(spacing: Space.s3) {
            if let person {
                MemberFace(person.username, opens: false)
            }
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(person.map { personName($0.username, faces) } ?? title)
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
