import SwiftUI
import TotalityCore
import TotalityUI

/// Forms on this database (mockup forms). Editors open a form's page; people who can comment answer it.
struct DatabaseFormsSheet: View {
    let state: DatabaseState
    let canEdit: Bool
    let canRespond: Bool
    let service: (any PublishingService)?
    let onSave: (DBForm) async -> Bool
    let onRespond: (DBForm) -> Void
    let onPublic: (DBForm) -> Void
    let onOpenRow: (DBRow) -> Void
    /// The form a picture asked for.
    var opening: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var path: [UUID] = []
    @State private var draft: DBForm?
    @State private var links: [UUID: PublicFormStatus] = [:]

    var body: some View {
        let theme = Theme.current
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if state.forms.isEmpty {
                        EmptyCard("No forms yet", systemImage: "list.bullet.rectangle")
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(state.forms) { form in
                                if form.id != state.forms.first?.id { RowLine() }
                                row(form)
                            }
                        }
                        .itemCard()
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .edgeSwipeBack { dismiss() }
            .sheetHeader("Forms", close: "Back", onClose: { dismiss() }) {
                if canEdit, state.forms.count < DBForm.maxForms, let schema = state.schema {
                    HeaderButton("New form", systemImage: "plus") {
                        let form = DBForm.starter(schema)
                        draft = form
                        path = [form.id]
                    }
                }
            }
            .navigationDestination(for: UUID.self) { id in page(id) }
        }
        .foregroundStyle(theme.textPrimary.color)
        .task(id: state.forms.map(\.id)) {
            if let opening, path.isEmpty, state.forms.contains(where: { $0.id == opening }) { path = [opening] }
            guard let service else { return }
            for form in state.forms {
                if let status = try? await service.form(form.id) { links[form.id] = status }
            }
        }
    }

    @ViewBuilder private func row(_ form: DBForm) -> some View {
        let theme = Theme.current
        let questions = state.schema.map { form.shownFields(in: $0).count } ?? 0
        let line = form.listLine(questions: questions, linkAccepting: links[form.id]?.accepting, answers: state.responseCount(form))
        let label = HStack(spacing: Space.s3) {
            TileIconSquare("list.bullet", color: questions == 0 ? theme.gold.color : theme.teal.color)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(form.title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text(line).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.vertical, Space.s2)
        .contentShape(Rectangle())
        HStack(spacing: Space.s2) {
            if canEdit {
                NavigationLink(value: form.id) {
                    HStack(spacing: Space.s2) {
                        label
                        Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textTertiary.color)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                .standardRowActions(menuExtras: Self.answerActions(for: form, canRespond: canRespond) {
                    dismiss()
                    onRespond(form)
                })
            } else {
                Button { dismiss(); onRespond(form) } label: { label }
                    .buttonStyle(SoftPress())
                    .disabled(!canRespond || !form.accepting)
            }
        }
    }

    static func answerActions(for form: DBForm, canRespond: Bool, answer: @escaping () -> Void) -> [RowAction] {
        guard canRespond, form.accepting else { return [] }
        return [RowAction("Answer \(form.title)", systemImage: "square.and.pencil", action: answer)]
    }

    @ViewBuilder private func page(_ id: UUID) -> some View {
        if let schema = state.schema, let form = state.forms.first(where: { $0.id == id }) ?? draft.flatMap({ $0.id == id ? $0 : nil }) {
            DatabaseFormPage(given: form, isUnsaved: !state.forms.contains { $0.id == id }, schema: schema, state: state,
                             canRespond: canRespond, service: service,
                             onChange: onSave,
                             onCreate: onSave,
                             onRespond: { form in dismiss(); onRespond(form) },
                             onPublic: { form in dismiss(); onPublic(form) },
                             onOpenRow: { row in dismiss(); onOpenRow(row) })
        }
    }
}

/// One form (mockup form): its questions, its public link, its answers. Each change is saved as it's made;
/// a new form is saved when it's created.
struct DatabaseFormPage: View {
    /// The form as the database has it.
    let given: DBForm
    let isUnsaved: Bool
    let schema: DBSchema
    let state: DatabaseState
    let canRespond: Bool
    let service: (any PublishingService)?
    let onChange: (DBForm) async -> Bool
    let onCreate: (DBForm) async -> Bool
    let onRespond: (DBForm) -> Void
    let onPublic: (DBForm) -> Void
    let onOpenRow: (DBRow) -> Void
    @State private var previewing = false
    @State private var renaming = false
    @State private var name = ""
    @State private var link: PublicFormStatus?
    @State private var linkKnown = false
    @Environment(\.docSamplePage) private var samplePage
    @State private var isBusy = false
    @State private var problem: String?
    @State private var copied = false
    /// The page's own latest, so a change shows at once even while the pushed page holds older data.
    @State private var edited: DBForm?
    @State private var created = false

    private var form: DBForm { edited ?? given }
    private var isNew: Bool { isUnsaved && !created }
    private var fields: [(DBForm.Field, DBProperty)] { form.shownFields(in: schema) }
    private var hidden: [DBProperty] { schema.properties.filter { property in !form.fields.contains { $0.property == property.id } } }
    private var answers: Int { state.responseCount(form) }

    var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                if let problem {
                    Text(problem).font(Typeface.caption).foregroundStyle(theme.danger.color)
                }
                questions
                if isNew {
                    HeaderPill("Create form", isProminent: true, expands: true) {
                        Task {
                            isBusy = true
                            created = await onCreate(form)
                            isBusy = false
                            if !created { problem = "Couldn’t save the form. Check your connection and try again." }
                        }
                    }
                        .disabled(fields.isEmpty)
                } else {
                    sharing
                    HeaderPill(form.accepting ? "Close the form" : "Open the form", expands: true) {
                        var next = form
                        next.accepting.toggle()
                        change(next)
                    }
                }
            }
            .padding(Space.s4)
            .disabled(isBusy)
        }
        .background(Backdrop())
        .foregroundStyle(theme.textPrimary.color)
        .pushedHeader(form.title) {
            HeaderButton("Preview", systemImage: "eye") { previewing = true }
        }
        .sheet(isPresented: $previewing) {
            DatabaseFormResponder(form: form, schema: schema, groupName: schema.title, members: state.members,
                                  onSubmit: { _, _ in nil }, onViewRow: {}, isPreview: true)
        }
        .alert("Rename", isPresented: $renaming) {
            TextField("Form title", text: $name)
            Button("Save") {
                var next = form
                let clean = name.trimmingCharacters(in: .whitespaces)
                guard !clean.isEmpty else { return }
                next.title = String(clean.prefix(DBLimits.name))
                change(next)
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: given) { edited = nil }
        .task { await loadLink() }
    }

    private var questions: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(fields, id: \.0.property) { field, property in
                Menu {
                    Button(field.required ? "Make optional" : "Make required") { change { $0.toggleRequired(property.id) } }
                    Button("Move up") { change { $0.move(property.id, by: -1) } }
                    Button("Move down") { change { $0.move(property.id, by: 1) } }
                    if fields.count > 1 {
                        Button("Remove from form", role: .destructive) { change { $0.remove(property.id) } }
                    }
                } label: {
                    line(property.name, systemImage: "arrow.up.arrow.down", value: field.required ? "Required" : property.kind.name)
                }
                .buttonStyle(SoftPress())
                RowLine()
            }
            if !hidden.isEmpty {
                Menu {
                    ForEach(hidden) { property in
                        Button(property.name) { change { $0.add(property.id) } }
                    }
                } label: {
                    line("Add a question", systemImage: "plus")
                }
                .buttonStyle(SoftPress())
                RowLine()
                NavigationLink {
                    DatabaseFormDefaults(form: form, properties: hidden, members: state.members) { next in
                        if isNew { edited = next; return true }
                        guard await onChange(next) else { return false }
                        edited = next
                        return true
                    }
                } label: {
                    line("Filled in for them", systemImage: "eye.slash", value: form.defaults.isEmpty ? "" : "\(form.defaults.count)")
                }
                .buttonStyle(SoftPress())
                RowLine()
            }
            Button { name = form.title; renaming = true } label: { line("Rename", systemImage: "pencil") }
                .buttonStyle(SoftPress())
        }
        .foregroundStyle(theme.textPrimary.color)
        .itemCard()
    }

    private var sharing: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: 0) {
            if service != nil || samplePage != nil {
                HStack(spacing: Space.s3) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text("Anyone with the link").font(Typeface.headline)
                        Text("Public, not encrypted. They check they’re a person first")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    // Turning it on never publishes from here: the link sheet says what goes public first.
                    Toggle("Anyone with the link", isOn: Binding(get: { link?.accepting == true }, set: { on in
                        if on { onPublic(form) } else { Task { await pause() } }
                    }))
                    .toggleStyle(GlassToggleStyle(showsLabel: false))
                    .disabled(!linkKnown || link?.mine == false)
                }
                .padding(.vertical, Space.s2)
                RowLine()
                if let link {
                    Button { copied = Clipboard.copy(link.url) } label: { line(copied ? "Copied" : "Copy link") }
                        .buttonStyle(SoftPress())
                    RowLine()
                }
                if link != nil || !linkKnown {
                    Button { onPublic(form) } label: { line("Link settings", value: link?.waiting.flatMap { $0 > 0 ? "\($0) waiting" : nil } ?? "") }
                        .buttonStyle(SoftPress())
                    RowLine()
                }
            }
            if canRespond, form.accepting {
                Button { onRespond(form) } label: { line("Answer it") }
                    .buttonStyle(SoftPress())
                RowLine()
            }
            NavigationLink {
                DatabaseFormAnswers(form: form, state: state, onOpenRow: onOpenRow)
            } label: {
                line("Answers", value: "\(answers)")
            }
            .buttonStyle(SoftPress())
        }
        .itemCard()
    }

    private func line(_ title: String, systemImage: String? = nil, value: String = "") -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            if let systemImage {
                Image(systemName: systemImage).foregroundStyle(theme.textSecondary.color).accessibilityHidden(true)
            }
            Text(title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color).multilineTextAlignment(.leading)
            Spacer(minLength: Space.s2)
            Text(value).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
        }
        .frame(minHeight: Space.s7)
        .contentShape(Rectangle())
    }

    private func change(_ edit: (inout DBForm) -> Void) {
        var next = form
        edit(&next)
        change(next)
    }

    private func change(_ next: DBForm) {
        guard next != form else { return }
        let before = edited
        edited = next
        // A new form is kept here until it's created.
        if isNew { return }
        Task {
            if await onChange(next) {
                problem = nil
            } else {
                edited = before
                problem = "Couldn’t save the form. Check your connection and try again."
            }
        }
    }

    private func loadLink() async {
        #if DEBUG
        // The sample has no server, so it shows a link that's on.
        if samplePage != nil {
            link = PublicFormStatus(slug: "sample", accepting: true, mine: true, waiting: 0)
            linkKnown = true
            return
        }
        #endif
        guard let service, !isNew else { return }
        do {
            link = try await service.form(form.id)
            linkKnown = true
        } catch {
            problem = PublicFormSheet.message(error)
        }
    }

    private func pause() async {
        guard let service else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            try await service.pauseForm(form.id)
            link = try await service.form(form.id)
            problem = nil
        } catch {
            problem = PublicFormSheet.message(error)
        }
    }
}

/// Values every answer gets for the properties people aren't asked about.
struct DatabaseFormDefaults: View {
    @State private var form: DBForm
    let properties: [DBProperty]
    let members: [SharedRoomMember]
    let onSave: (DBForm) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    init(form: DBForm, properties: [DBProperty], members: [SharedRoomMember], onSave: @escaping (DBForm) async -> Bool) {
        _form = State(initialValue: form)
        self.properties = properties
        self.members = members
        self.onSave = onSave
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Space.s3) {
                ForEach(properties) { property in
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(property.name).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                        DBValueField(property: property, value: Binding(
                            get: { form.defaults[property.id.uuidString] ?? "" },
                            set: { form.defaults[property.id.uuidString] = $0.isEmpty ? nil : String($0.prefix(DBLimits.value)) }
                        ), members: members)
                    }
                }
                if failed {
                    Text("Couldn’t save the form. Check your connection and try again.")
                        .font(Typeface.caption).foregroundStyle(Theme.current.danger.color)
                }
                HeaderPill("Save", isProminent: true, expands: true) {
                    Task {
                        if await onSave(form) { dismiss() } else { failed = true }
                    }
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .foregroundStyle(Theme.current.textPrimary.color)
        .pushedHeader("Filled in for them")
    }
}

/// The rows a form made, and who sent each (from the room, never from the post).
struct DatabaseFormAnswers: View {
    let form: DBForm
    let state: DatabaseState
    let onOpenRow: (DBRow) -> Void

    var body: some View {
        let theme = Theme.current
        let rows = state.rows.filter { state.responders[$0.id]?.form == form.id }
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                if rows.isEmpty {
                    EmptyCard("No answers yet", systemImage: "tray")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            if row.id != rows.first?.id { RowLine() }
                            Button { onOpenRow(row) } label: {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(state.schema?.titleProperty.flatMap { row.value($0) } ?? "Untitled")
                                        .font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                                    if let by = state.responders[row.id]?.by {
                                        Text("Submitted by @\(by)").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: Space.s7, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SoftPress())
                        }
                    }
                    .itemCard()
                }
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .foregroundStyle(theme.textPrimary.color)
        .pushedHeader("Answers")
    }
}

/// Answer a form (mockup screens 11–12).
struct DatabaseFormResponder: View {
    let form: DBForm
    let schema: DBSchema
    let groupName: String
    let members: [SharedRoomMember]
    let onSubmit: (DBForm, [String: String]) async -> String?
    let onViewRow: () -> Void
    var isPreview = false
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var showMissing = false
    @State private var isBusy = false
    @State private var sent = false
    @State private var problem: String?

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text(groupName).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    if !form.accepting {
                        EmptyCard("This form is closed", systemImage: "lock",
                                  detail: "\(groupName) is no longer accepting responses.")
                    } else if sent {
                        sentCard
                    } else {
                        fields
                    }
                }
                .padding(Space.s4)
                .disabled(isBusy)
            }
            .background(Backdrop())
            .sheetHeader(form.title, close: sent ? "Done" : "Cancel", onClose: { dismiss() })
        }
        .foregroundStyle(theme.textPrimary.color)
        .interactiveDismissDisabled(isBusy || (!sent && !values.isEmpty))
        .fullSheet()
    }

    @ViewBuilder private var fields: some View {
        let theme = Theme.current
        let missing = Set(showMissing ? form.missing(values, schema: schema) : [])
        if let problem {
            ProblemCard("Couldn’t submit", systemImage: "wifi.exclamationmark", detail: problem)
        }
        ForEach(form.shownFields(in: schema), id: \.0.property) { field, property in
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("\(property.name)\(field.required ? " · Required" : "")")
                    .font(Typeface.tileLabel)
                    .foregroundStyle(missing.contains(property.name) ? theme.danger.color : theme.textSecondary.color)
                DBValueField(property: property, value: Binding(
                    get: { values[property.id.uuidString] ?? "" },
                    set: { values[property.id.uuidString] = $0.isEmpty ? nil : String($0.prefix(DBLimits.value)) }
                ), members: members)
                if missing.contains(property.name) {
                    Text("Add \(property.name.lowercased()) to submit.").font(Typeface.caption).foregroundStyle(theme.danger.color)
                }
            }
        }
        HeaderPill(isBusy ? "Submitting…" : "Submit", isProminent: true, expands: true) { Task { await submit() } }
            .disabled(isPreview)
        Text("Your answers will be visible to people with access to \(schema.title).")
            .font(Typeface.caption)
            .foregroundStyle(theme.textSecondary.color)
    }

    private var sentCard: some View {
        let theme = Theme.current
        let title = schema.titleProperty.flatMap { values[$0.id.uuidString] } ?? "Your response"
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text("Response sent").font(Typeface.headline)
            Text("\(title) was added to \(schema.title).").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
            HeaderPill("View row", expands: true) { dismiss(); onViewRow() }
        }
        .itemCard()
    }

    private func submit() async {
        guard form.missing(values, schema: schema).isEmpty else {
            showMissing = true
            return
        }
        isBusy = true
        defer { isBusy = false }
        problem = await onSubmit(form, values)
        sent = problem == nil
    }
}
