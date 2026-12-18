import SwiftUI
import TotalityCore
import TotalityUI

/// Rules on this database, kept on this iPhone (mockup screens 14–16).
struct DatabaseAutomationsSheet: View {
    let docID: UUID
    let room: String
    let schema: DBSchema
    let rows: [DBRow]
    @Environment(\.dismiss) private var dismiss
    @State private var editing: RuleDraft?
    @State private var automations = DatabaseAutomations.shared

    struct RuleDraft: Identifiable {
        let id = UUID()
        let rule: DBAutomation?
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    let rules = automations.rules(for: docID)
                    if rules.isEmpty {
                        EmptyCard("No rules yet", systemImage: "bolt")
                    }
                    ForEach(rules) { rule in
                        NavigationLink {
                            DatabaseRuleDetail(rule: rule, onEdit: { editing = RuleDraft(rule: rule) })
                        } label: {
                            HStack(spacing: Space.s3) {
                                VStack(alignment: .leading, spacing: Space.s1) {
                                    Text(rule.name).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                                    let waiting = automations.runs(for: rule.id).filter { $0.status == .waiting }.count
                                    Text(waiting > 0 ? "\(waiting) waiting for approval" : rule.enabled ? "Rule enabled" : "Rule off")
                                        .font(Typeface.caption)
                                        .foregroundStyle(theme.textSecondary.color)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textTertiary.color)
                            }
                            .itemCard()
                        }
                        .buttonStyle(SoftPress())
                    }
                    HeaderPill("New rule", systemImage: "plus", expands: true) { editing = RuleDraft(rule: nil) }
                        .disabled(schema.properties.allSatisfy { $0.kind != .select })
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle("Automations")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { draft in
                DatabaseRuleEditor(docID: docID, room: room, schema: schema, rows: rows, editing: draft.rule)
            }
        }
        .foregroundStyle(theme.textPrimary.color)
    }
}

/// Build a rule (mockup screen 14).
struct DatabaseRuleEditor: View {
    let docID: UUID
    let room: String
    let schema: DBSchema
    let rows: [DBRow]
    @Environment(\.dismiss) private var dismiss
    @State private var rule: DBAutomation
    private let channels: [(room: String, name: String)]

    init(docID: UUID, room: String, schema: DBSchema, rows: [DBRow], editing: DBAutomation?) {
        self.docID = docID
        self.room = room
        self.schema = schema
        self.rows = rows
        let channels = DatabaseAutomationHooks.shared.channels?(room) ?? []
        self.channels = channels
        let select = schema.properties.first { $0.kind == .select }
        let titleName = schema.titleProperty?.name ?? "Title"
        _rule = State(initialValue: editing ?? DBAutomation(
            name: "", docID: docID, property: select?.id ?? UUID(), value: select?.options.last ?? "",
            channelRoom: channels.first?.room ?? "", channelName: channels.first?.name ?? "",
            template: "{\(titleName)} is done."
        ))
    }

    private var selects: [DBProperty] { schema.properties.filter { $0.kind == .select } }
    private var watched: DBProperty? { selects.first { $0.id == rule.property } }
    private var canSave: Bool {
        !rule.name.trimmingCharacters(in: .whitespaces).isEmpty && watched?.options.contains(rule.value) == true
            && !rule.channelRoom.isEmpty && !rule.template.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    section("Name") {
                        TextField("", text: Binding(get: { rule.name }, set: { rule.name = String($0.prefix(DBLimits.name)) }),
                                  prompt: Text("Announce finished work").foregroundStyle(theme.textTertiary.color))
                            .font(Typeface.body)
                            .raisedField()
                    }
                    section("When · Row changes") {
                        Picker("Property", selection: $rule.property) {
                            ForEach(selects) { Text($0.name).tag($0.id) }
                        }
                        Picker("Changes to", selection: $rule.value) {
                            ForEach(watched?.options ?? [], id: \.self) { Text($0).tag($0) }
                        }
                    }
                    section("Then · Draft a post") {
                        if channels.isEmpty {
                            Text("This group has no text channels").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                        } else {
                            Picker("Channel", selection: Binding(get: { rule.channelRoom }, set: { room in
                                rule.channelRoom = room
                                rule.channelName = channels.first { $0.room == room }?.name ?? ""
                            })) {
                                ForEach(channels, id: \.room) { Text("#\($0.name)").tag($0.room) }
                            }
                        }
                        TextField("", text: Binding(get: { rule.template }, set: { rule.template = String($0.prefix(DBAutomation.maxTemplate)) }),
                                  axis: .vertical)
                            .font(Typeface.body)
                            .lineLimit(2...6)
                            .raisedField()
                        Text(schema.properties.map { "{\($0.name)}" }.joined(separator: " "))
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Text("Runs on this iPhone when it sees the change. You approve each post before it goes out.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .navigationTitle(rule.name.isEmpty ? "New rule" : rule.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save rule") {
                        DatabaseAutomations.shared.save(rule, rows: rows)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
            .onChange(of: rule.property) {
                if watched?.options.contains(rule.value) != true { rule.value = watched?.options.last ?? "" }
            }
        }
        .foregroundStyle(theme.textPrimary.color)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(title).font(Typeface.tileLabel).foregroundStyle(Theme.current.textSecondary.color)
            content()
        }
        .font(Typeface.body)
        .itemCard()
    }
}

/// One rule: approve waiting posts, and the run history (mockup screens 15–16).
struct DatabaseRuleDetail: View {
    let rule: DBAutomation
    let onEdit: () -> Void
    @State private var automations = DatabaseAutomations.shared
    @State private var confirmingDelete = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        let current = automations.rules.first { $0.id == rule.id } ?? rule
        let runs = automations.runs(for: rule.id)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Toggle("Rule enabled", isOn: Binding(get: { current.enabled }, set: { on in
                    var next = current
                    next.enabled = on
                    automations.save(next, rows: [])
                }))
                .toggleStyle(GlassToggleStyle())
                .font(Typeface.callout)
                .itemCard()
                ForEach(runs.filter { $0.status == .waiting }) { run in
                    VStack(alignment: .leading, spacing: Space.s3) {
                        Text("Post to #\(current.channelName)?").font(Typeface.headline)
                        Text("Posting as you").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        Text(run.post).font(Typeface.body)
                        Text(run.change).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        HeaderPill(automations.isPosting(run) ? "Posting…" : "Approve and post", isProminent: true, expands: true) {
                            Task { await automations.approve(run) }
                        }
                        .disabled(automations.isPosting(run))
                        HeaderPill("Don’t post", expands: true) { automations.decline(run) }
                            .disabled(automations.isPosting(run))
                    }
                    .itemCard()
                }
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text("Run history").font(Typeface.headline)
                    let past = runs.filter { $0.status != .waiting }
                    if past.isEmpty {
                        Text("No runs yet").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    }
                    ForEach(past) { run in
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text("\(run.date.formatted(date: .omitted, time: .shortened)) · \(label(run.status))")
                                .font(Typeface.callout)
                            Text("\(run.rowTitle) · \(run.note ?? "")").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            if run.status == .failed {
                                HeaderPill("Retry for approval") { automations.retry(run) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                    }
                }
                HeaderPill("Edit rule", expands: true, action: onEdit)
                HeaderPill("Delete rule", systemImage: "trash", expands: true) { confirmingDelete = true }
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .navigationTitle(current.name)
        .foregroundStyle(theme.textPrimary.color)
        .confirmationDialog("Delete this rule?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete rule", role: .destructive) {
                automations.remove(current)
                dismiss()
            }
        } message: {
            Text("Its history on this iPhone goes too. Posts already made stay.")
        }
    }

    private func label(_ status: DBAutomationRun.Status) -> String {
        switch status {
        case .waiting: "Waiting"
        case .posted: "Posted"
        case .declined: "Declined"
        case .failed: "Failed"
        }
    }
}
