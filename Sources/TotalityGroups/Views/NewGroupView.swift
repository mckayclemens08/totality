import SwiftUI
import TotalityCore
import TotalityUI

struct NewGroupView: View {
    let model: GroupsModel
    let onDone: (String?) -> Void
    @State private var draftName = ""
    @State private var draftTemplate: GroupTemplate = .workplace
    private var pending: GroupsModel.Setup? { created == nil ? model.pendingSetup : nil }
    var name: String { pending?.name ?? draftName }
    var template: GroupTemplate { pending?.template ?? draftTemplate }
    var retrying: Bool { failed || pending != nil }
    var canSubmit: Bool { !model.isWorking && (pending != nil || GroupNames.group(name) != nil) }
    @State private var created: String?
    @State private var inviting = false
    @State private var failed = false

    func dismissSheet() { onDone(nil) }

    init(model: GroupsModel, name: String = "", onDone: @escaping (String?) -> Void) {
        self.model = model
        self.onDone = onDone
        _draftName = State(initialValue: name)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let progress = model.creationProgress {
                        checklist(progress.steps)
                        Text("Lost signal? It picks up here.")
                            .font(Typeface.caption)
                            .foregroundStyle(Theme.current.textSecondary.color)
                            .frame(maxWidth: .infinity)
                    } else if let created {
                        EmptyCard(model.group(created)?.name ?? name, systemImage: "checkmark.circle")
                        HeaderPill("Invite people now", isProminent: true, expands: true) { inviting = true }
                            .disabled(model.group(created) == nil)
                        HeaderPill("Open group", expands: true) { onDone(created) }
                    } else {
                        form
                    }
                }
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { bottomButton }
            .sheetHeader(title, close: created != nil || pending != nil ? "Done" : "Cancel",
                         isCloseDisabled: model.isWorking, onClose: dismissSheet)
            .sheet(isPresented: $inviting) {
                if let created, let group = model.group(created) {
                    GroupInviteSheet(model: model, group: group) { inviting = false }
                }
            }
        }
        .interactiveDismissDisabled(model.isWorking)
        .groupSheet(.create, expanded: model.notice != nil || failed)
    }

    private var title: String {
        if model.creationProgress != nil { return "Making \(name)" }
        return created != nil ? "Group created" : "New group"
    }

    @ViewBuilder private var bottomButton: some View {
        if let progress = model.creationProgress {
            // The rest goes on being made after the group is open.
            HeaderPill("Open it now", isProminent: true, expands: true) { onDone(progress.room) }
                .disabled(progress.room == nil)
                .padding(Space.s4)
        } else if created == nil {
            HeaderPill(retrying ? "Try again" : "Create", isProminent: true, expands: true) { submit() }
                .disabled(!canSubmit)
                .padding(Space.s4)
        }
    }

    private func checklist(_ steps: [GroupsModel.CreationStep]) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            ForEach(steps) { step in
                if step != steps.first { RowLine() }
                HStack(spacing: Space.s3) {
                    TickMark(isDone: step.isDone)
                    Text(step.title).font(Typeface.body)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(step.title), \(step.isDone ? "done" : "not done yet")")
            }
        }
        .itemCard()
    }

    @ViewBuilder private var form: some View {
        SwiftUI.Group {
            SectionLabel("Name")
            TextField("", text: Binding(get: { name }, set: { draftName = $0 }), prompt: placeholder("Group name"))
                .font(Typeface.body)
                .raisedField()
                .accessibilityLabel("Group name")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: Space.s3)], spacing: Space.s3) {
                ForEach(GroupTemplate.allCases) { option in templateCard(option) }
            }
        }
        .disabled(pending != nil || model.isWorking)
        Label("The group’s name, its channels’ names and every message are end-to-end encrypted. The server sees who’s in it and when things are sent.", systemImage: "lock")
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
        if retrying {
            StateBanner(model.notice ?? "Couldn’t create the group.", systemImage: "exclamationmark.circle")
        }
    }

    private func templateCard(_ option: GroupTemplate) -> some View {
        let theme = Theme.current
        let (icon, color): (String, Color) = switch option {
        case .workplace: ("rectangle.stack", theme.blue.color)
        case .family: ("house", theme.clay.color)
        case .club: ("person.3", theme.plum.color)
        case .empty: ("plus", theme.textSecondary.color)
        }
        let isOn = template == option
        return Button { draftTemplate = option } label: {
            VStack(alignment: .leading, spacing: Space.s4) {
                HStack(alignment: .top) {
                    TileIconSquare(icon, color: color)
                    Spacer(minLength: 0)
                    if isOn { TickMark(isDone: true) }
                }
                Text(option.name).font(Typeface.tileRow.weight(.medium)).foregroundStyle(theme.textPrimary.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .itemCard()
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel("\(option.name), starts with \(option.summary)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func submit() {
        Task {
            let room: String?
            draftName = name
            draftTemplate = template
            if let id = pending?.room {
                room = await model.retryCreation(in: id)
            } else {
                room = await model.create(name: name, template: template, showStatus: false)
            }
            failed = room.map { model.setups[$0] != nil } ?? true
            if !failed { created = room }
        }
    }
}

/// Renaming a group. Admins and the owner only.
struct GroupSettingsView: View {
    let model: GroupsModel
    let group: Group
    /// Export, handing over and deleting are sheets the group's page owns.
    let open: (Page) -> Void
    @State private var name: String
    @State private var summary: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var adminTags: Bool
    @State private var docDefault: GroupDocAccess
    @State private var confirmingDefault = false
    @State private var defaultFailed = false
    @State private var showingRules = false
    @State private var showingRoles = false

    enum Page { case export, handOver, delete }

    init(model: GroupsModel, group: Group, open: @escaping (Page) -> Void) {
        self.model = model
        self.group = group
        self.open = open
        _summary = State(initialValue: group.summary)
        _name = State(initialValue: group.name)
        _adminTags = State(initialValue: group.adminTags)
        _docDefault = State(initialValue: group.docDefault)
    }

    /// The group as it is now; `group` is how it was when Settings opened.
    private var live: Group { model.group(group.room) ?? group }

    /// The Member level for docs that follow the group (approved mockup X18).
    @ViewBuilder
    private var docDefaultCard: some View {
        let theme = Theme.current
        let docs = model.listedDocs(of: live)
        let inherited = docs.filter { !$0.restricted }.count
        let count = "\(inherited) \(inherited == 1 ? "doc" : "docs")"
        let own = docs.count - inherited
        VStack(alignment: .leading, spacing: Space.s3) {
            SectionLabel("What members can do in docs")
            FilterPills([GroupDocAccess.view, .comment, .edit], selection: $docDefault, wraps: true, title: Self.short)
            if inherited > 0 { fact("Docs this covers", "\(inherited)") }
            if own > 0 { fact("Docs with their own access", "\(own)") }
            if defaultFailed {
                Text(model.notice ?? "Couldn’t save").font(Typeface.caption).foregroundStyle(theme.danger.color)
            }
            HeaderPill(model.isWorking ? "Applying…" : defaultFailed ? "Try again" : inherited == 0 ? "Save" : "Apply to \(count)",
                       isProminent: true, expands: true) {
                if inherited == 0 { applyDefault() } else { confirmingDefault = true }
            }
            .disabled(model.isWorking || (docDefault == live.docDefault && !defaultFailed))
        }
        .itemCard()
        .confirmationDialog("Change \(count)?", isPresented: $confirmingDefault, titleVisibility: .visible) {
            Button("Apply change") { applyDefault() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Members will move from \(Self.short(live.docDefault)) to \(Self.short(docDefault)) on \(count)."
                + (own > 0 ? " \(own) \(own == 1 ? "doc" : "docs") with their own access won’t change." : "")
                + " Lowering access doesn’t erase copies people already have.")
        }
    }

    private static func short(_ access: GroupDocAccess) -> String {
        switch access {
        case .noAccess: "No access"
        case .view: "View"
        case .comment: "Comment"
        case .edit: "Edit"
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(spacing: Space.s2) {
            Text(name).font(Typeface.callout)
            Spacer(minLength: Space.s2)
            Text(value).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
        }
        .accessibilityElement(children: .combine)
    }

    private func applyDefault() {
        Task {
            model.notice = nil
            defaultFailed = !(await model.setDocDefault(docDefault, in: live))
        }
    }

    var body: some View {
        let theme = Theme.current
        let manages = model.ownRole(in: live)?.manages == true
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let notice = model.notice, !defaultFailed {
                    StateBanner(notice, systemImage: "exclamationmark.circle")
                }
                VStack(spacing: 0) {
                    if manages {
                        NavigationLink { naming } label: { row("Name and description", live.name) }
                        Divider()
                    }
                    NavigationLink {
                        GroupMembersView(model: model, group: live)
                    } label: { row("People and roles", "\(live.members.filter { !$0.isInvited }.count)") }
                    if manages {
                        Divider()
                        NavigationLink {
                            GroupInviteLinksView(model: model, group: live)
                        } label: { row("Invite links") }
                        if model.groupPages != nil || model.articlePages[group.room]?.phase == .on {
                            Divider()
                            NavigationLink {
                                GroupArticlesView(model: model, group: live)
                            } label: { row("Articles", model.articlesValue(for: live)) }
                        }
                    }
                }
                .buttonStyle(SoftPress())
                .itemCard()
                if manages { GroupPublicSection(model: model, group: live) }
                if model.canExport(live) || model.canHandOver(live) {
                    VStack(spacing: 0) {
                        if model.canExport(live) {
                            Button { open(.export) } label: { row("Export the group") }
                            if model.canHandOver(live) { Divider() }
                        }
                        if model.canHandOver(live) {
                            Button { open(.handOver) } label: { row("Hand over the group") }
                        }
                    }
                    .buttonStyle(SoftPress())
                    .itemCard()
                }
                if model.ownRole(in: live) == .owner {
                    Button(role: .destructive) { open(.delete) } label: {
                        Text("Delete \(live.name)")
                            .font(Typeface.body.weight(.semibold))
                            .foregroundStyle(theme.danger.color)
                            .frame(maxWidth: .infinity, minHeight: Space.s6)
                            .itemCard()
                    }
                    .buttonStyle(SoftPress())
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader("Settings") {
            if manages {
                HeaderMenu("More for settings", systemImage: "ellipsis") {
                    Button("Rules", systemImage: "checklist") { showingRules = true }
                    Button("Roles", systemImage: "person.2.badge.gearshape") { showingRoles = true }
                }
            }
        }
        .navigationDestination(isPresented: $showingRules) { rules }
        .navigationDestination(isPresented: $showingRoles) { GroupRolesView(model: model, group: live) }
        .task { if model.groupPages != nil, model.articlePages[group.room] == nil { await model.loadArticles(in: live) } }
    }

    private func row(_ title: String, _ value: String? = nil) -> some View {
        let theme = Theme.current
        // At large text the value goes under the title, so neither is broken or cut off.
        let line = typeSize.isAccessibilitySize && value != nil
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s1)) : AnyLayout(HStackLayout(spacing: Space.s2))
        return line {
            Text(title).font(Typeface.body).foregroundStyle(theme.textPrimary.color)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let value {
                Text(value).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
            } else {
                Chevron()
            }
        }
        .padding(.vertical, Space.s3)
        .contentShape(Rectangle())
    }

    private var naming: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let notice = model.notice { StateBanner(notice, systemImage: "exclamationmark.circle") }
                TextField("Group name", text: $name, prompt: placeholder("Group name"))
                    .font(Typeface.headline)
                    .raisedField()
                TextField("Description", text: $summary, prompt: placeholder("Description"), axis: .vertical)
                    .font(Typeface.body)
                    .raisedField()
                HeaderPill("Save", isProminent: true, expands: true) {
                    Task {
                        model.notice = nil
                        _ = await model.update(live, name: name, showStatus: live.showStatus, summary: summary)
                    }
                }
                .disabled(model.isWorking || GroupNames.group(name) == nil
                          || (name == live.name && summary == live.summary))
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader("Name and description")
    }

    /// Who makes tags, and what members can do in docs.
    private var rules: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Toggle("Only admins make tags", isOn: Binding(
                    get: { adminTags },
                    set: { on in
                        adminTags = on
                        Task {
                            if await !model.update(live, name: live.name, showStatus: live.showStatus, adminTags: on) {
                                adminTags = live.adminTags
                            }
                        }
                    }
                ))
                .font(Typeface.body)
                .disabled(model.isWorking)
                .itemCard()
                docDefaultCard
                if let notice = model.notice, !defaultFailed {
                    StateBanner(notice, systemImage: "exclamationmark.circle")
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop().ignoresSafeArea())
        .pushedHeader("Rules")
    }
}

enum GroupSheet {
    case create, invite, join

    func detents(expanded: Bool) -> Set<PresentationDetent> {
        if expanded { return [.large] }
        return [.fraction(self == .join ? 0.42 : 0.60), .large]
    }
}

private struct GroupSheetSize: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    let sheet: GroupSheet
    let expanded: Bool

    func body(content: Content) -> some View {
        content.presentationDetents(sheet.detents(expanded: expanded || size >= .xxLarge))
            .presentationDragIndicator(.visible)
    }
}

extension View {
    func groupSheet(_ sheet: GroupSheet, expanded: Bool) -> some View {
        modifier(GroupSheetSize(sheet: sheet, expanded: expanded))
    }
}
