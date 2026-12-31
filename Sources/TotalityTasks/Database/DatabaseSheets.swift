import SwiftUI
import TotalityCore
import TotalityUI

/// Edit a row (mockup screen 4): one field per property, in the property's own kind.
struct DatabaseRowEditor: View {
    /// `from` is the row as it was opened, so only what was changed here is sent as changed.
    enum Action { case save(DBRow, from: DBRow?), remove(UUID) }

    @State var row: DBRow
    let title: String
    let original: DBRow
    let properties: [DBProperty]
    let members: [SharedRoomMember]
    let canEdit: Bool
    let isNew: Bool
    let onAction: (Action) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var isBusy = false
    @State private var confirmingRemove = false

    init(row: DBRow, properties: [DBProperty], members: [SharedRoomMember], canEdit: Bool, isNew: Bool,
         onAction: @escaping (Action) async -> Bool) {
        _row = State(initialValue: row)
        original = row
        let name = properties.first { $0.kind == .text }.flatMap { row.value($0) }
        title = isNew ? "New row" : name ?? "Untitled"
        self.properties = properties
        self.members = members
        self.canEdit = canEdit
        self.isNew = isNew
        self.onAction = onAction
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(properties) { property in
                            if property.id != properties.first?.id { RowLine() }
                            DatabaseRowLine(property: property, value: text(property), members: members)
                        }
                    }
                    .itemCard()
                    if canEdit, !isNew {
                        HeaderPill("Delete row", systemImage: "trash") { confirmingRemove = true }
                            .padding(.top, Space.s3)
                    }
                }
                .padding(Space.s4)
                .disabled(!canEdit || isBusy)
            }
            .background(Backdrop())
            .sheetHeader(title, close: canEdit ? "Cancel" : "Done", onClose: { dismiss() }) {
                if canEdit {
                    HeaderPill("Save", isProminent: true) { Task { await run(.save(row, from: isNew ? nil : original)) } }.disabled(isBusy)
                }
            }
            .confirmationDialog("Delete this row?", isPresented: $confirmingRemove, titleVisibility: .visible) {
                Button("Delete row", role: .destructive) { Task { await run(.remove(row.id)) } }
            } message: {
                Text("Everyone with access to this database loses it.")
            }
        }
        .interactiveDismissDisabled(isBusy)
    }

    private func run(_ action: Action) async {
        isBusy = true
        defer { isBusy = false }
        if await onAction(action) { dismiss() }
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
                    section("Filters") {
                        if view.filters.count > 1 {
                            Toggle("Match all filters", isOn: $view.matchAll).toggleStyle(GlassToggleStyle()).font(Typeface.callout)
                        }
                        ForEach($view.filters) { $filter in filterRow($filter) }
                        if view.filters.count < DBLimits.filters, let first = properties.first {
                            HeaderPill("Filter", systemImage: "plus") {
                                view.filters.append(DBFilter(property: first.id, op: DBFilter.Op.choices(for: first.kind)[0]))
                            }
                        }
                    }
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
                        if view.groupBy != nil {
                            Toggle("Hide empty groups", isOn: $view.hideEmptyGroups).toggleStyle(GlassToggleStyle()).font(Typeface.callout)
                        }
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

    private func filterRow(_ filter: Binding<DBFilter>) -> some View {
        let property = properties.first { $0.id == filter.wrappedValue.property }
        let ops = DBFilter.Op.choices(for: property?.kind ?? .text)
        return VStack(alignment: .leading, spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                Menu(property?.name ?? "Property") {
                    ForEach(properties) { p in
                        Button(p.name) { filter.wrappedValue = DBFilter(id: filter.wrappedValue.id, property: p.id, op: DBFilter.Op.choices(for: p.kind)[0]) }
                    }
                }
                Menu(filter.wrappedValue.op.name) {
                    ForEach(ops, id: \.self) { op in Button(op.name) { filter.wrappedValue.op = op } }
                }
                Spacer()
                HeaderButton("Remove filter", systemImage: "minus.circle") {
                    view.filters.removeAll { $0.id == filter.wrappedValue.id }
                }
            }
            .font(Typeface.callout)
            if filter.wrappedValue.op.needsValue {
                if property?.kind == .date {
                    DateTimeField("Date", selection: Binding {
                        DBDay.date(filter.wrappedValue.value) ?? Date()
                    } set: {
                        filter.wrappedValue.value = DBDay.text($0)
                    }, displayedComponents: .date)
                    .font(Typeface.callout)
                    .onAppear { if filter.wrappedValue.value.isEmpty { filter.wrappedValue.value = DBDay.text(Date()) } }
                } else if property?.kind == .select, let property {
                    Menu(filter.wrappedValue.value.isEmpty ? "Choose" : filter.wrappedValue.value) {
                        ForEach(property.options, id: \.self) { option in Button(option) { filter.wrappedValue.value = option } }
                    }
                    .font(Typeface.callout)
                } else {
                    TextField("", text: filter.value, prompt: Text("Value").foregroundStyle(Theme.current.textTertiary.color))
                        .font(Typeface.callout)
                        .raisedField()
                }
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
                    let parts = view.parts(properties)
                    if !parts.isEmpty {
                        VStack(alignment: .leading, spacing: Space.s4) {
                            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                                Label(part.text, systemImage: part.icon).labelStyle(RowLabel()).font(Typeface.callout)
                            }
                        }
                        .itemCard()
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
                    HeaderPill(isBusy ? "Saving…" : "Save view", isProminent: true, expands: true) { save() }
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
