import SwiftUI
import TotalityCore
import TotalityUI

/// Build a form, then choose who can respond (mockup screens 9–10).
struct DatabaseFormBuilder: View {
    let schema: DBSchema
    let members: [SharedRoomMember]
    let service: (any PublishingService)?
    let onPublic: (DBForm) -> Void
    let editing: DBForm?
    let onSave: (DBForm) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var form: DBForm
    @State private var sharing = false
    @State private var previewing = false
    @State private var linkState = "Checking…"
    @State private var isBusy = false

    init(schema: DBSchema, members: [SharedRoomMember], editing: DBForm?,
         service: (any PublishingService)?, onPublic: @escaping (DBForm) -> Void,
         onSave: @escaping (DBForm) async -> Bool) {
        self.schema = schema
        self.members = members
        self.editing = editing
        self.service = service
        self.onPublic = onPublic
        self.onSave = onSave
        let title = schema.titleProperty
        _form = State(initialValue: editing ?? DBForm(
            title: "Submit to \(schema.title)",
            fields: title.map { [DBForm.Field(property: $0.id, required: true)] } ?? []
        ))
    }

    private var shownIDs: Set<UUID> { Set(form.fields.map(\.property)) }
    private var hidden: [DBProperty] { schema.properties.filter { !shownIDs.contains($0.id) } }
    private var canSave: Bool { !form.title.trimmingCharacters(in: .whitespaces).isEmpty && !form.fields.isEmpty }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if sharing { sharingCard } else { builder }
                }
                .padding(Space.s4)
                .disabled(isBusy)
            }
            .background(Backdrop())
            .navigationTitle(sharing ? form.title : "Form builder")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sharing ? "Back" : "Cancel") { if sharing { sharing = false } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sharing {
                        Button("Save") { Task { await save() } }.disabled(isBusy || !canSave)
                    } else {
                        Button("Preview") { previewing = true }.disabled(!canSave)
                    }
                }
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .interactiveDismissDisabled(isBusy)
        .sheet(isPresented: $previewing) {
            DatabaseFormResponder(form: form, schema: schema, groupName: schema.title, members: members,
                                  onSubmit: { _, _ in nil }, onViewRow: {}, isPreview: true)
        }
    }

    @ViewBuilder private var builder: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Form title").font(Typeface.tileLabel).foregroundStyle(theme.textSecondary.color)
            TextField("", text: Binding(get: { form.title }, set: { form.title = String($0.prefix(DBLimits.name)) }))
                .font(Typeface.headline)
                .raisedField()
        }
        VStack(alignment: .leading, spacing: Space.s2) {
            Text("Fields in order").font(Typeface.tileLabel).foregroundStyle(theme.textSecondary.color)
            ForEach(form.fields, id: \.property) { field in
                if let property = schema.properties.first(where: { $0.id == field.property }) {
                    HStack(spacing: Space.s3) {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(property.name).font(Typeface.callout)
                            Text("\(property.kind.name) · \(field.required ? "Required" : "Optional")")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer()
                        Menu {
                            Button(field.required ? "Make optional" : "Make required") { toggleRequired(field.property) }
                            Button("Move up") { move(field.property, by: -1) }
                            Button("Move down") { move(field.property, by: 1) }
                            Button("Remove from form", role: .destructive) { removeField(field.property) }
                        } label: {
                            Text("Edit").font(Typeface.callout)
                        }
                    }
                    .itemCard()
                }
            }
            if !hidden.isEmpty {
                Menu {
                    ForEach(hidden) { property in
                        Button(property.name) {
                            form.defaults[property.id.uuidString] = nil
                            form.fields.append(DBForm.Field(property: property.id, required: false))
                        }
                    }
                } label: {
                    Label("Add property", systemImage: "plus").font(Typeface.callout)
                }
            }
        }
        if !hidden.isEmpty {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("Hidden from respondents").font(Typeface.tileLabel).foregroundStyle(theme.textSecondary.color)
                ForEach(hidden) { property in
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text("\(property.name) · Default").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        DBValueField(property: property, value: Binding(
                            get: { form.defaults[property.id.uuidString] ?? "" },
                            set: { form.defaults[property.id.uuidString] = $0.isEmpty ? nil : String($0.prefix(DBLimits.value)) }
                        ), members: members)
                    }
                }
            }
        }
        HeaderPill("Continue to sharing", isProminent: true, expands: true) { sharing = true }
            .disabled(!canSave)
    }

    private var sharingCard: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s3) {
            Toggle("Accept responses", isOn: $form.accepting)
                .toggleStyle(GlassToggleStyle())
                .font(Typeface.callout)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("Who can respond").font(Typeface.tileLabel).foregroundStyle(theme.textSecondary.color)
                Text("Members · In the app").font(Typeface.callout)
            }
            if let service {
                Text("Public link · \(linkState)").font(Typeface.callout)
                    .task {
                        do {
                            if let status = try await service.form(form.id) {
                                linkState = status.accepting ? "Taking answers" : "Paused"
                            } else {
                                linkState = "Off"
                            }
                        } catch {
                            linkState = "Status unavailable"
                        }
                    }
                Text("Public content is not encrypted.").font(Typeface.callout)
                HeaderPill(editing == form ? "Public link" : "Save and manage public link", systemImage: "globe",
                           expands: true) {
                    Task { await save(manageLink: true) }
                }
                .disabled(!canSave)
            }
        }
        .itemCard()
    }

    private func toggleRequired(_ id: UUID) {
        guard let index = form.fields.firstIndex(where: { $0.property == id }) else { return }
        form.fields[index].required.toggle()
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = form.fields.firstIndex(where: { $0.property == id }),
              form.fields.indices.contains(index + offset) else { return }
        form.fields.swapAt(index, index + offset)
    }

    private func removeField(_ id: UUID) {
        form.fields.removeAll { $0.property == id }
    }

    private func save(manageLink: Bool = false) async {
        isBusy = true
        defer { isBusy = false }
        // Defaults only for properties that stay hidden.
        let shown = Set(form.fields.map { $0.property.uuidString })
        form.defaults = form.defaults.filter { !shown.contains($0.key) }
        if editing != form {
            guard await onSave(form) else { return }
        }
        dismiss()
        if manageLink { onPublic(form) }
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
            .navigationTitle(form.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(sent ? "Done" : "Cancel") { dismiss() } }
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .interactiveDismissDisabled(isBusy || (!sent && !values.isEmpty))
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

/// Forms on this database, and their responses (mockup screen 13).
struct DatabaseFormsSheet: View {
    let state: DatabaseState
    let canEdit: Bool
    let canRespond: Bool
    let onNew: () -> Void
    let onEdit: (DBForm) -> Void
    let onRespond: (DBForm) -> Void
    var onPublic: ((DBForm) -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if state.forms.isEmpty {
                        EmptyCard("No forms yet", systemImage: "list.bullet.rectangle")
                    }
                    ForEach(state.forms) { form in
                        let count = state.responseCount(form)
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(form.title).font(Typeface.headline)
                            Text(form.accepting ? (count == 0 ? "No responses yet" : "\(count) response\(count == 1 ? "" : "s")") : "Closed")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                            HStack(spacing: Space.s2) {
                                if canRespond, form.accepting {
                                    HeaderPill("Respond", isProminent: true) { dismiss(); onRespond(form) }
                                }
                                if canEdit {
                                    HeaderPill("Edit") { dismiss(); onEdit(form) }
                                    if let onPublic {
                                        HeaderPill("Public link", systemImage: "globe") { dismiss(); onPublic(form) }
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                    }
                    if canEdit, state.forms.count < DBForm.maxForms {
                        HeaderPill("Build a form", systemImage: "plus", expands: true) { dismiss(); onNew() }
                    }
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle("Forms")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .foregroundStyle(theme.textPrimary.color)
    }
}
