import SwiftUI
import TotalityCore
import TotalityUI

extension DBSchedule {
    /// "Weekly · Mon 8:00 AM", or "Daily · 8:00 AM".
    var summary: String {
        guard let weekday, (1...7).contains(weekday) else { return "Daily · \(time)" }
        return "Weekly · \(Calendar.current.shortStandaloneWeekdaySymbols[weekday - 1]) \(time)"
    }

    private var time: String { (timeOfDay ?? Date()).formatted(date: .omitted, time: .shortened) }

    var timeOfDay: Date? { Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) }
}

extension DBAutomationRun {
    /// One line of "What ran": what happened, and what let it happen.
    func ranLine(channel: String) -> (title: String, detail: String) {
        let time = date.formatted(date: .abbreviated, time: .shortened)
        return switch status {
        case .posted: ("Posted to #\(channel): \(post)", "You approved · \(time)")
        case .declined: ("Not posted: \(post)", "You skipped it · \(time)")
        case .failed: ("Couldn’t post: \(post)", note ?? time)
        case .waiting: (post, "Waiting for you")
        }
    }
}

/// Rules on this database (mockup rules).
struct DatabaseAutomationsSheet: View {
    let docID: UUID
    let room: String
    let schema: DBSchema
    let rows: [DBRow]
    /// Runs a button's change on the shared database. False when it didn't go.
    let run: (DBAutomation) async -> Bool
    /// Made-up rules for a picture.
    var sample: (rules: [DBAutomation], runs: [DBAutomationRun])?
    @Environment(\.dismiss) private var dismiss
    @State private var editing: RuleDraft?
    @State private var automations = DatabaseAutomations.shared

    struct RuleDraft: Identifiable {
        let id = UUID()
        let rule: DBAutomation?
    }

    private var rules: [DBAutomation] { sample?.rules ?? automations.rules(for: docID) }
    private func runs(_ rule: DBAutomation) -> [DBAutomationRun] {
        sample.map { $0.runs.filter { $0.rule == rule.id } } ?? automations.runs(for: rule.id)
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if rules.isEmpty {
                        EmptyCard("No rules yet", systemImage: "bolt")
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(rules) { rule in
                                if rule.id != rules.first?.id { RowLine() }
                                row(rule)
                            }
                        }
                        .itemCard()
                    }
                    ran
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .edgeSwipeBack { dismiss() }
            .sheetHeader("Rules and buttons", close: "Back", onClose: { dismiss() }) {
                if schema.properties.contains(where: { $0.kind == .select }) {
                    HeaderButton("New rule", systemImage: "plus") { editing = RuleDraft(rule: nil) }
                }
            }
            .sheet(item: $editing) { draft in
                DatabaseRuleEditor(docID: docID, room: room, schema: schema, rows: rows, editing: draft.rule)
            }
        }
        .foregroundStyle(theme.textPrimary.color)
    }

    private func row(_ rule: DBAutomation) -> some View {
        let theme = Theme.current
        let owns = sample != nil || automations.runsOnThisDevice(rule)
        return VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s3) {
                switch rule.trigger {
                case .rowChange: TileIconSquare("bolt", color: theme.gold.color)
                case .schedule: TileIconSquare("clock", color: theme.blue.color)
                case .button: DatabaseRunButton(rule: rule, rows: rows, run: run, isSquare: true)
                }
                NavigationLink {
                    DatabaseRuleDetail(rule: rule, rows: rows, run: run, onEdit: { editing = RuleDraft(rule: rule) })
                } label: {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(rule.trigger == .button ? "Button: \(rule.name)" : rule.name)
                            .font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                        if rule.trigger != .button {
                            Text(detail(rule, owns: owns))
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: Space.s7, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SoftPress())
                if rule.trigger != .button {
                    Toggle(rule.name, isOn: Binding(get: { rule.enabled }, set: { if sample == nil { automations.setEnabled(rule, $0) } }))
                        .toggleStyle(GlassToggleStyle(showsLabel: false))
                }
            }
            if rule.trigger != .button, !owns {
                HeaderPill("Run on this device", expands: true) { automations.transferToThisDevice(rule, rows: rows) }
            }
        }
        .padding(.vertical, Space.s2)
    }

    /// Never claims more than it knows: which device runs it, and what waits for the person.
    private func detail(_ rule: DBAutomation, owns: Bool) -> String {
        let waiting = runs(rule).filter { $0.status == .waiting }.count
        var parts = [waiting > 0 ? "\(waiting) waiting for approval" : "Asks you before posting to #\(rule.channelName)"]
        parts.append(owns ? "runs on this device" : "runs on \(automations.otherDeviceName(rule))")
        if rule.trigger == .schedule, let schedule = rule.schedule {
            parts.append(schedule.summary)
            if rule.enabled, let next = schedule.next(after: Date()) {
                parts.append("next \(next.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))")
            }
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var ran: some View {
        let theme = Theme.current
        let past = rules.flatMap { rule in runs(rule).filter { $0.status != .waiting }.map { (run: $0, channel: rule.channelName) } }
            .sorted { $0.run.date > $1.run.date }
            .prefix(10)
        if !past.isEmpty {
            SectionLabel("What ran")
            LazyVStack(spacing: 0) {
                ForEach(past, id: \.run.id) { item in
                    if item.run.id != past.first?.run.id { RowLine() }
                    let line = item.run.ranLine(channel: item.channel)
                    HStack(spacing: Space.s3) {
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(line.title).font(Typeface.headline)
                            Text(line.detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: item.run.status == .posted ? "checkmark" : item.run.status == .failed ? "exclamationmark.triangle" : "minus")
                            .foregroundStyle((item.run.status == .posted ? theme.teal : item.run.status == .failed ? theme.danger : theme.textTertiary).color)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, Space.s2)
                    .accessibilityElement(children: .combine)
                }
            }
            .itemCard()
        }
    }
}

/// A button rule. It changes rows everyone in the group sees, so it says how many before it does.
struct DatabaseRunButton: View {
    let rule: DBAutomation
    let rows: [DBRow]
    let run: (DBAutomation) async -> Bool
    /// In the list, the button's play square runs it.
    var isSquare = false
    @State private var confirming = false
    @State private var isRunning = false
    @State private var failed = false

    var body: some View {
        let count = rule.buttonChanges(rows).count
        VStack(alignment: .leading, spacing: Space.s2) {
            if isSquare {
                Button { confirming = true } label: {
                    TileIconSquare(failed ? "exclamationmark.triangle" : "play.fill", color: Theme.current.teal.color)
                        .opacity(isRunning || count == 0 ? 0.4 : 1)
                }
                .buttonStyle(SoftPress())
                .disabled(isRunning || count == 0)
                .accessibilityLabel(failed ? "Couldn’t change the rows. Run \(rule.name) again" : "Run \(rule.name)")
            } else {
                HeaderPill(isRunning ? "Running…" : "Run “\(rule.name)”", expands: true) { confirming = true }
                    .disabled(isRunning || count == 0)
            }
            if failed, !isSquare {
                Text("Couldn’t change the rows. Try again.").font(Typeface.caption).foregroundStyle(Theme.current.danger.color)
            }
        }
        .confirmationDialog("Change \(count) \(count == 1 ? "row" : "rows")?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Change to \(rule.changeTo ?? "")") {
                Task {
                    isRunning = true
                    failed = await !run(rule)
                    isRunning = false
                }
            }
        } message: {
            Text("\(rule.value) becomes \(rule.changeTo ?? "") for everyone in this database.")
        }
    }
}

/// A scheduled run to approve or skip, on time or missed (approved mockup X34).
struct DatabaseScheduledRunSheet: View {
    let run: DBAutomationRun
    let rule: DBAutomation
    @State private var automations = DatabaseAutomations.shared
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        // The draft follows the rows as they are now; what's posted is what's shown.
        let current = automations.runs.first { $0.id == run.id } ?? run
        let posting = automations.isPosting(current)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text(current.missed == nil ? "Scheduled run" : "Missed scheduled run").font(Typeface.title)
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(rule.name).font(Typeface.headline)
                    if let missed = current.missed {
                        Text("Missed \(missed.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    Text(current.post).font(Typeface.body)
                    Text("Posting as you to #\(rule.channelName)").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
                .itemCard()
                if failed {
                    Text("Couldn’t post. Nothing went to #\(rule.channelName).").font(Typeface.caption).foregroundStyle(theme.danger.color)
                }
                Label("Nothing is posted until you approve this run.", systemImage: "lock")
                    .labelStyle(.snug)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                HStack(spacing: Space.s3) {
                    HeaderPill("Skip", expands: true) {
                        automations.decline(current)
                        dismiss()
                    }
                    HeaderPill(posting ? "Posting…" : current.missed == nil ? "Approve and post" : "Run once now", isProminent: true, expands: true) {
                        Task {
                            await automations.approve(current)
                            if automations.runs.first(where: { $0.id == run.id })?.status == .posted { dismiss() } else { failed = true }
                        }
                    }
                }
                .disabled(posting)
            }
            .padding(Space.s4)
            .padding(.top, Space.s4)
        }
        .foregroundStyle(theme.textPrimary.color)
        .background(Backdrop())
        .halfSheet()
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
        guard !rule.name.trimmingCharacters(in: .whitespaces).isEmpty, let options = watched?.options else { return false }
        let posts = !rule.channelRoom.isEmpty && !rule.template.trimmingCharacters(in: .whitespaces).isEmpty
        switch rule.trigger {
        case .rowChange: return options.contains(rule.value) && posts
        case .schedule: return rule.schedule != nil && posts
        case .button: return options.contains(rule.value) && rule.changeTo.map { options.contains($0) && $0 != rule.value } == true
        }
    }

    private var schedule: DBSchedule { rule.schedule ?? DBSchedule() }

    private var time: Binding<Date> {
        Binding(get: { schedule.timeOfDay ?? Date() }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            var next = schedule
            next.hour = parts.hour ?? 8
            next.minute = parts.minute ?? 0
            rule.schedule = next
        })
    }

    /// The words a new rule of this kind starts with, unless the person has already changed them.
    private func start(_ trigger: DBAutomation.Trigger) {
        let title = "{\(schema.titleProperty?.name ?? "Title")} is done."
        switch trigger {
        case .rowChange:
            if rule.template == DBAutomation.summaryToken { rule.template = title }
        case .schedule:
            if rule.template == title { rule.template = DBAutomation.summaryToken }
            if rule.schedule == nil { rule.schedule = DBSchedule() }
        case .button:
            if rule.changeTo == nil { rule.changeTo = watched?.options.first { $0 != rule.value } }
        }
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
                    FilterPills(DBAutomation.Trigger.allCases, selection: $rule.trigger, title: \.name)
                    switch rule.trigger {
                    case .rowChange:
                        section("When · Row changes") {
                            propertyRow
                            choice($rule.value, named: "Changes to")
                        }
                        postSection("Then · Draft a post", placeholders: schema.properties.map { "{\($0.name)}" })
                    case .schedule:
                        section("When · Schedule") {
                            PickerRow("Repeats", selection: Binding(get: { schedule.weekday ?? 0 }, set: { day in
                                var next = schedule
                                next.weekday = day == 0 ? nil : day
                                rule.schedule = next
                            })) {
                                Text("Every day").tag(0)
                                ForEach(1...7, id: \.self) { Text(Calendar.current.standaloneWeekdaySymbols[$0 - 1]).tag($0) }
                            }
                            DateTimeField("Time", selection: time, displayedComponents: .hourAndMinute)
                        }
                        section("Counts") { propertyRow }
                        postSection("Then · Draft a post", placeholders: [DBAutomation.summaryToken])
                    case .button:
                        section("Changes rows") {
                            propertyRow
                            choice($rule.value, named: "From")
                            choice(Binding(get: { rule.changeTo ?? "" }, set: { rule.changeTo = $0 }), named: "To")
                        }
                    }
                    Text(rule.trigger == .button ? "Rule definitions sync sealed across your devices. This button's changes go to everyone in this database."
                         : rule.trigger == .schedule ? "Rule definitions sync sealed across your devices. Runs on \(DatabaseAutomations.shared.runsOnThisDevice(rule) ? "this device" : DatabaseAutomations.shared.otherDeviceName(rule)) when you open the database. You approve each post before it goes out."
                         : "Rule definitions sync sealed across your devices. Runs on \(DatabaseAutomations.shared.runsOnThisDevice(rule) ? "this device" : DatabaseAutomations.shared.otherDeviceName(rule)) when it sees the change. You approve each post before it goes out.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(rule.name.isEmpty ? "New rule" : rule.name, close: "Cancel", onClose: { dismiss() }) {
                HeaderPill("Save rule", isProminent: true) {
                    DatabaseAutomations.shared.save(rule, rows: rows)
                    dismiss()
                }
                .disabled(!canSave)
            }
            .onChange(of: rule.property) {
                if watched?.options.contains(rule.value) != true { rule.value = watched?.options.last ?? "" }
                if let to = rule.changeTo, watched?.options.contains(to) != true {
                    rule.changeTo = watched?.options.first { $0 != rule.value }
                }
            }
            .onChange(of: rule.trigger) { start(rule.trigger) }
        }
        .foregroundStyle(theme.textPrimary.color)
        .fullSheet()
    }

    private var propertyRow: some View {
        PickerRow("Property", selection: $rule.property) { ForEach(selects) { Text($0.name).tag($0.id) } }
    }

    private func choice(_ selection: Binding<String>, named name: String) -> some View {
        PickerRow(name, selection: selection) {
            // A choice that was removed from the property shows as none picked, not as another one.
            if watched?.options.contains(selection.wrappedValue) != true { Text("Choose").tag(selection.wrappedValue) }
            ForEach(watched?.options ?? [], id: \.self) { Text($0).tag($0) }
        }
    }

    private func postSection(_ title: String, placeholders: [String]) -> some View {
        let theme = Theme.current
        return section(title) {
            if channels.isEmpty {
                Text("This group has no text channels").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
            } else {
                PickerRow("Channel", selection: Binding(get: { rule.channelRoom }, set: { room in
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
                .accessibilityLabel("Post")
            Text(placeholders.joined(separator: " "))
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            SectionLabel(title)
            content()
        }
        .font(Typeface.body)
        .itemCard()
    }
}

/// One rule: approve waiting posts, and the run history (mockup screens 15–16).
struct DatabaseRuleDetail: View {
    let rule: DBAutomation
    let rows: [DBRow]
    let run: (DBAutomation) async -> Bool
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
                if current.trigger != .button {
                    Toggle("Rule enabled", isOn: Binding(get: { current.enabled }, set: { on in
                        automations.setEnabled(current, on)
                    }))
                    .toggleStyle(GlassToggleStyle())
                    .font(Typeface.callout)
                    .itemCard()
                }
                ForEach(runs.filter { $0.status == .waiting }) { run in
                    VStack(alignment: .leading, spacing: Space.s3) {
                        Text("Post to #\(current.channelName)?").font(Typeface.headline)
                        Text("Posting as you").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        Text(run.post).font(Typeface.body)
                        if !run.change.isEmpty {
                            Text(run.change).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        }
                        if let missed = run.missed {
                            Text("Missed \(missed.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                        HeaderPill(automations.isPosting(run) ? "Posting…" : "Approve and post", isProminent: true, expands: true) {
                            Task { await automations.approve(run) }
                        }
                        .disabled(automations.isPosting(run))
                        HeaderPill("Don’t post", expands: true) { automations.decline(run) }
                            .disabled(automations.isPosting(run))
                    }
                    .itemCard()
                }
                if current.trigger != .button {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        SectionLabel("Run history")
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
                                    HeaderPill("Try again, with approval") { automations.retry(run) }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .itemCard()
                        }
                    }
                }
                if current.trigger == .button { DatabaseRunButton(rule: current, rows: rows, run: run) }
                HeaderPill("Edit rule", expands: true, action: onEdit)
                HeaderPill("Delete rule", systemImage: "trash", expands: true) { confirmingDelete = true }
            }
            .padding(Space.s4)
        }
        .background(Backdrop())
        .foregroundStyle(theme.textPrimary.color)
        .pushedHeader(current.name)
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
