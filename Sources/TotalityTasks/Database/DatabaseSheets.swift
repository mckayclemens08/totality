import SwiftUI
import TotalityCore
import TotalityUI

/// Edit a row (mockup screen 4): one field per property, in the property's own kind.
struct DatabaseRowEditor: View {
    /// `from` is the row as it was opened, so only what was changed here is sent as changed.
    enum Action { case save(DBRow, from: DBRow?), remove(UUID) }

    @State var row: DBRow
    let databaseTitle: String
    let nameProperty: DBProperty?
    @State private var renaming = false
    @State private var newName = ""
    private var title: String { nameProperty.flatMap { row.value($0) } ?? "Untitled" }
    @State var original: DBRow
    let buttons: [DBAutomation]
    let onButton: (DBAutomation, UUID) async -> DBRow?
    let properties: [DBProperty]
    let members: [SharedRoomMember]
    let canEdit: Bool
    let isNew: Bool
    let onAction: (Action) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isBusy = false
    @State private var confirmingRemove = false
    @State private var confirmingDiscard = false
    @State private var isGone = false

    /// A row that exists saves itself; only a new one waits to be added.
    private var isDirty: Bool { canEdit && !isNew && !isGone && row.values != original.values }

    init(row: DBRow, databaseTitle: String, properties: [DBProperty], members: [SharedRoomMember], canEdit: Bool, isNew: Bool,
         buttons: [DBAutomation] = [], onButton: @escaping (DBAutomation, UUID) async -> DBRow? = { _, _ in nil },
         onAction: @escaping (Action) async -> Bool) {
        _row = State(initialValue: row)
        _original = State(initialValue: row)
        self.buttons = buttons
        self.onButton = onButton
        self.databaseTitle = databaseTitle
        let name = isNew ? nil : properties.first { $0.kind == .text }
        nameProperty = name
        self.properties = properties.filter { $0.id != name?.id }
        self.members = members
        self.canEdit = canEdit
        self.isNew = isNew
        self.onAction = onAction
    }

    var body: some View {
        NavigationStack {
            rowPage
                .alert("Rename", isPresented: $renaming) {
                    TextField(nameProperty?.name ?? "Name", text: $newName)
                    Button("Save") {
                        if let nameProperty { text(nameProperty).wrappedValue = newName }
                    }
                    Button("Cancel", role: .cancel) {}
                }
                .confirmationDialog("Couldn’t save this row", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                    Button("Discard changes", role: .destructive) { dismiss() }
                    Button("Keep editing", role: .cancel) {}
                }
                .confirmationDialog("Delete this row?", isPresented: $confirmingRemove, titleVisibility: .visible) {
                    Button("Delete row", role: .destructive) { Task { await run(.remove(row.id)) } }
                } message: {
                    Text("Everyone with access to this database loses it.")
                }
        }
        // Held until what was typed is saved, a moment after the typing stops.
        .interactiveDismissDisabled(isBusy || isDirty)
        .task(id: row.values) {
            guard isDirty else { return }
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            // Its own task, so more typing doesn't cancel a save already on its way.
            Task { await save() }
        }
        .fullSheet()
    }

    private var fields: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s3) {
                if !properties.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(properties) { property in
                            if property.id != properties.first?.id { RowLine() }
                            DatabaseRowLine(property: property, value: text(property), members: members)
                        }
                    }
                    .itemCard()
                }
                if canEdit, !isNew {
                    ForEach(buttons.filter { !$0.buttonChanges([original]).isEmpty }) { button in
                        HeaderPill(button.name, systemImage: "bolt", expands: true) { press(button) }
                    }
                }
            }
            .padding(Space.s4)
            .disabled(!canEdit || isBusy)
        }
        .background(Backdrop())
    }

    @ViewBuilder private var rowPage: some View {
        if isNew {
            fields.sheetHeader("New row", close: "Cancel", onClose: close) {
                if canEdit {
                    HeaderPill("Save", isProminent: true) { Task { await run(.save(row, from: nil)) } }.disabled(isBusy)
                }
            }
        } else {
            fields.pageHeader(onBack: swipeBack) { savedRowHeader }
        }
    }

    private var swipeBack: (() -> Void)? {
        guard !isBusy else { return nil }
        return { close() }
    }

    private var savedRowHeader: some View {
        ModuleHeader(title, subtitle: databaseTitle, backTitle: "Back",
                     isBackDisabled: isBusy, onBack: { close() }) {
            if canEdit { rowMenu }
        }
    }

    private var rowMenu: some View {
        HeaderMenu("Row actions", systemImage: "ellipsis") {
            if let nameProperty {
                Button("Rename", systemImage: "pencil") {
                    newName = text(nameProperty).wrappedValue
                    renaming = true
                }
            }
            Button("Delete row", systemImage: "trash", role: .destructive) {
                confirmingRemove = true
            }
        }
        .disabled(isBusy)
    }

    @discardableResult private func save() async -> Bool {
        guard isDirty else { return true }
        let sent = row
        guard await onAction(.save(sent, from: original)) else { return false }
        original = sent
        return true
    }

    private func close() {
        guard isDirty else { return dismiss() }
        Task {
            if await save() { dismiss() } else { confirmingDiscard = true }
        }
    }

    /// Only the cells the button changed move here, so anything being typed stays.
    private func press(_ button: DBAutomation) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            guard let next = await onButton(button, row.id) else { return }
            for key in Set(next.values.keys).union(original.values.keys) where next.values[key] != original.values[key] {
                row.values[key] = next.values[key]
                original.values[key] = next.values[key]
            }
        }
    }

    private func run(_ action: Action) async {
        isBusy = true
        defer { isBusy = false }
        if await onAction(action) {
            isGone = true
            dismiss()
        }
    }

    private func text(_ property: DBProperty) -> Binding<String> {
        Binding {
            row.values[property.id.uuidString] ?? ""
        } set: {
            let clipped = String($0.prefix(DBLimits.value))
            row.values[property.id.uuidString] = clipped.isEmpty ? nil : clipped
        }
    }
}

/// One property's value, typed by its kind. Shared by the row editor and forms.
struct DBValueField: View {
    let property: DBProperty
    @Binding var value: String
    let members: [SharedRoomMember]

    var body: some View {
        let theme = Theme.current
        switch property.kind {
        case .text, .link, .number:
            TextField("", text: $value, prompt: Text(property.name).foregroundStyle(theme.textTertiary.color))
                .font(Typeface.body)
                #if os(iOS)
                .keyboardType(property.kind == .number ? .decimalPad : property.kind == .link ? .URL : .default)
                .textInputAutocapitalization(property.kind == .text ? .sentences : .never)
                #endif
                .raisedField()
        case .select:
            Menu {
                Button("None") { value = "" }
                ForEach(property.options, id: \.self) { option in
                    Button(option) { value = option }
                }
            } label: {
                menuLabel(value.isEmpty ? "None" : value)
            }
        case .person:
            Menu {
                Button("No one") { value = "" }
                ForEach(members) { member in
                    Button("@\(member.username)") { value = member.username }
                }
            } label: {
                menuLabel(value.isEmpty ? "Choose a member" : "@\(value)")
            }
        case .date:
            HStack(spacing: Space.s2) {
                if let date = DBDay.date(value) {
                    DateTimeField(property.name, selection: Binding {
                        date
                    } set: {
                        value = DBDay.text($0)
                    }, displayedComponents: .date)
                    .hidingLabel()
                    .font(Typeface.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // The value is already as tall as a button, so the field adds only its sides.
                    .padding(.vertical, -Space.s3)
                    .raisedField()
                    HeaderButton("Clear \(property.name)", systemImage: "xmark") { value = "" }
                } else {
                    HeaderPill("Add date", systemImage: "calendar") { value = DBDay.text(Date()) }
                    Spacer()
                }
            }
        case .checkbox:
            Toggle(property.name, isOn: Binding {
                value == "true"
            } set: {
                value = $0 ? "true" : ""
            })
            .toggleStyle(GlassToggleStyle())
            .font(Typeface.callout)
            .itemCard()
        }
    }

    private func menuLabel(_ text: String) -> some View {
        HStack(spacing: Space.s2) {
            Text(text).font(Typeface.body).foregroundStyle(Theme.current.textPrimary.color)
            Spacer()
            Image(systemName: "chevron.up.chevron.down").font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
        }
        .raisedField()
    }
}

/// Manage properties (mockup screen 5): rename, change a select's choices, add and remove.
struct DatabasePropertiesSheet: View {
    @State var properties: [DBProperty]
    let canEdit: Bool
    let onSave: ([DBProperty]) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isBusy = false
    @State private var adding = false
    @State private var newName = ""
    @State private var newKind = DBProperty.Kind.text
    /// Choices as typed, read into each select's options only on Save, so spaces and commas can be typed.
    @State private var choices: [UUID: String] = [:]

    init(properties: [DBProperty], canEdit: Bool, onSave: @escaping ([DBProperty]) async -> Bool) {
        _properties = State(initialValue: properties)
        _choices = State(initialValue: Dictionary(uniqueKeysWithValues: properties.map { ($0.id, $0.options.joined(separator: ", ")) }))
        self.canEdit = canEdit
        self.onSave = onSave
    }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    ForEach($properties) { $property in
                        VStack(alignment: .leading, spacing: Space.s2) {
                            HStack(spacing: Space.s2) {
                                TextField("", text: $property.name, prompt: Text("Name").foregroundStyle(theme.textTertiary.color))
                                    .font(Typeface.headline)
                                Text(property.kind.name).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                if properties.count > 1, !(property.kind == .text && properties.filter { $0.kind == .text }.count == 1) {
                                    HeaderButton("Remove \(property.name)", systemImage: "minus.circle") {
                                        properties.removeAll { $0.id == property.id }
                                    }
                                }
                            }
                            if property.kind == .select {
                                TextField("", text: Binding {
                                    choices[property.id] ?? ""
                                } set: {
                                    choices[property.id] = $0
                                }, prompt: Text("Choices, separated by commas").foregroundStyle(theme.textTertiary.color))
                                .font(Typeface.callout)
                            }
                        }
                        .itemCard()
                    }
                    if properties.count < DBLimits.properties {
                        HeaderPill("Property", systemImage: "plus") { adding = true }
                    }
                }
                .padding(Space.s4)
                .disabled(!canEdit || isBusy)
            }
            .background(Backdrop())
            .sheetHeader("Properties", close: "Cancel", onClose: { dismiss() }) {
                HeaderPill("Save", isProminent: true) {
                    Task {
                        isBusy = true
                        defer { isBusy = false }
                        let clean = properties.map { p in
                            var p = p
                            p.name = String(p.name.trimmingCharacters(in: .whitespaces).prefix(DBLimits.name))
                            if p.kind == .select { p.options = DBProperty.options(choices[p.id] ?? "") }
                            return p
                        }
                        if await onSave(clean) { dismiss() }
                    }
                }
                .disabled(isBusy || properties.contains { $0.name.trimmingCharacters(in: .whitespaces).isEmpty })
            }
            .alert("New property", isPresented: $adding) {
                TextField("Name", text: $newName)
                ForEach(DBProperty.Kind.allCases, id: \.self) { kind in
                    Button(kind.name) {
                        let name = newName.trimmingCharacters(in: .whitespaces)
                        let added = DBProperty(name: name.isEmpty ? kind.name : String(name.prefix(DBLimits.name)), kind: kind,
                                               options: kind == .select ? ["Planned", "Done"] : [])
                        properties.append(added)
                        choices[added.id] = added.options.joined(separator: ", ")
                        newName = ""
                    }
                }
                Button("Cancel", role: .cancel) { newName = "" }
            }
        }
        .interactiveDismissDisabled(isBusy)
    }
}

/// Filter, sort and group (mockup screen 6). Changes show at once; Save view keeps them.
struct DatabaseViewSettings: View {
    @Binding var view: DBView
    let properties: [DBProperty]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    section("Sort") {
                        picker("Sort by", selection: Binding { view.sort?.property } set: { id in
                            view.sort = id.map { DBSort(property: $0, ascending: view.sort?.ascending ?? true) }
                        }, none: "Order added")
                        if view.sort != nil {
                            FilterPills([true, false], selection: Binding { view.sort?.ascending ?? true } set: { view.sort?.ascending = $0 }) {
                                $0 ? "Earliest first" : "Latest first"
                            }
                        }
                    }
                    section("Group") {
                        picker("Group by", selection: $view.groupBy, none: "No grouping",
                               only: [.select, .person, .checkbox, .text])
                    }
                    section("Dates") {
                        picker("Calendar date", selection: $view.dateProperty, none: "First date", only: [.date])
                        picker("Timeline start", selection: $view.startProperty, none: "Same as the date", only: [.date])
                    }
                }
                .padding(Space.s4)
                .foregroundStyle(theme.textPrimary.color)
            }
            .background(Backdrop())
            .sheetHeader("View settings", close: "Done", onClose: { dismiss() })
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            SectionLabel(title)
            VStack(alignment: .leading, spacing: Space.s3) { content() }
                .padding(Space.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
    }

    private func picker(_ title: String, selection: Binding<UUID?>, none: String, only kinds: Set<DBProperty.Kind>? = nil) -> some View {
        let choices = properties.filter { kinds?.contains($0.kind) ?? true }
        return Menu {
            Button(none) { selection.wrappedValue = nil }
            ForEach(choices) { property in Button(property.name) { selection.wrappedValue = property.id } }
        } label: {
            HStack(spacing: Space.s2) {
                Text(title).font(Typeface.callout)
                Spacer()
                Text(choices.first { $0.id == selection.wrappedValue }?.name ?? none)
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.textSecondary.color)
            }
        }
    }

}

/// Save a view (mockup screen 7): as a new view or over the one open, for the editors or only you.
struct DatabaseSaveView: View {
    let view: DBView
    let properties: [DBProperty]
    let canShare: Bool
    let updating: DBView?
    /// Whether the view being updated is the editors' already; a view kept only for you stays that way unless you share it.
    let updatingShared: Bool
    /// Whether everyone in the database once received the view being updated.
    let wasForEveryone: Bool
    /// How many people can edit the database, you included.
    let editors: Int
    let problem: String?
    let onSave: (DBView, Bool) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var asNew = true
    @State private var shared = false
    @State private var isBusy = false
    @State private var failed = false

    private var cleanName: String { String(name.trimmingCharacters(in: .whitespaces).prefix(DBLimits.name)) }

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if updating != nil {
                        FilterPills([true, false], selection: $asNew) { $0 ? "New view" : "Update current" }
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        label("Name")
                        TextField("", text: $name, prompt: Text("View name").foregroundStyle(theme.textTertiary.color))
                            .font(Typeface.body)
                            .raisedField()
                    }
                    Text(view.savedSummary(properties))
                        .font(Typeface.callout)
                        .foregroundStyle(theme.textSecondary.color)
                    if canShare {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            label("Who can use it")
                            FilterPills([false, true], selection: $shared) { $0 ? "Editors" : "Only you" }
                        }
                        if shared {
                            Text(Self.privacy(editors: editors, wasForEveryone: wasForEveryone && !asNew))
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(Space.s4)
                .foregroundStyle(theme.textPrimary.color)
                .disabled(isBusy)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if failed, let problem {
                        Text(problem).font(Typeface.caption).foregroundStyle(theme.danger.color)
                    }
                    HeaderPill(isBusy ? "Saving…" : "Save", isProminent: true, expands: true) { save() }
                        .disabled(isBusy || cleanName.isEmpty)
                }
                .padding(Space.s4)
                .background(Backdrop().ignoresSafeArea())
            }
            .background(Backdrop())
            .sheetHeader("Save view", isCloseDisabled: isBusy, onClose: { dismiss() })
        }
        .halfSheet()
        .onAppear {
            name = updating?.name ?? view.name
            asNew = updating == nil
            shared = canShare && !asNew && updatingShared
        }
        .onChange(of: asNew) { _, new in
            name = new ? "" : (updating?.name ?? view.name)
            shared = canShare && !new && updatingShared
        }
    }

    /// Who gets the view. One that was once sent to everyone can't be called back.
    static func privacy(editors: Int, wasForEveryone: Bool) -> String {
        let people = "encrypted for the \(editors == 1 ? "one person" : "\(editors) people") who can edit"
        return wasForEveryone
            ? "Earlier versions stay readable to people who could open this database before. Changes from now on are \(people)."
            : "\(people.prefix(1).uppercased() + people.dropFirst()). People who can only view or comment never receive it."
    }

    private func label(_ text: String) -> some View {
        Text(text).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
    }

    private func save() {
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            var next = view
            next.id = asNew ? UUID() : updating?.id ?? UUID()
            next.name = cleanName
            // A new view was never in the database's own room, whatever it was made from.
            if asNew { next.wasForEveryone = nil }
            failed = false
            if await onSave(next, shared) { dismiss() } else { failed = true }
        }
    }
}

extension DBView {
    /// What the view keeps, a line each: its filters, sorting and grouping.
    func parts(_ properties: [DBProperty]) -> [(text: String, icon: String)] {
        let name = { (id: UUID?) in properties.first { $0.id == id }?.name }
        var parts: [(text: String, icon: String)] = []
        for filter in filters {
            guard let property = name(filter.property) else { continue }
            parts.append(("\(property) \(filter.op.name.lowercased())" + (filter.op.needsValue ? " \(filter.value)" : ""), "line.3.horizontal.decrease"))
        }
        if let sort, let property = properties.first(where: { $0.id == sort.property }) {
            parts.append(("\(property.name), \(property.kind.order(ascending: sort.ascending))", "arrow.up.arrow.down"))
        }
        if let group = name(groupBy) { parts.append(("Grouped by \(group)", "square.grid.3x1.below.line.grid.1x2")) }
        return parts
    }
}

extension DBProperty.Kind {
    /// Which way a sort runs, in words that fit what's sorted.
    func order(ascending: Bool) -> String {
        switch self {
        case .text, .person, .link: ascending ? "A to Z" : "Z to A"
        case .number: ascending ? "low to high" : "high to low"
        case .date: ascending ? "earliest first" : "latest first"
        case .select: ascending ? "first to last" : "last to first"
        case .checkbox: ascending ? "checked first" : "unchecked first"
        }
    }
}
