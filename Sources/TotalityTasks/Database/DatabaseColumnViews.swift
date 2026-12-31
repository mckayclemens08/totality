import SwiftUI
import TotalityCore
import TotalityUI

extension DatabaseDocView {
    // MARK: - Cells

    /// Changes one cell of a row as it is now, and sends only that cell as changed.
    func save(cell property: DBProperty, of rowID: UUID, to value: String) async -> Bool {
        guard canEdit, let row = state.rows.first(where: { $0.id == rowID }) else { return false }
        var next = row
        let clipped = String(value.prefix(DBLimits.value))
        next.values[property.id.uuidString] = clipped.isEmpty ? nil : clipped
        return await save(row: .save(next, from: row))
    }

    /// Sends changed cells for rows that still exist, in as few posts as fit.
    func send(cells: [String: [String]], of rows: [DBRow]) async -> Bool {
        guard canEdit, let docID = state.docID else { return false }
        var left = rows[...]
        while !left.isEmpty {
            func post(_ count: Int) -> DatabasePost {
                var post = DatabasePost(kind: .dbRows, docID: docID, rows: Array(left.prefix(count)))
                post.editsOnly = true
                post.changed = cells.filter { entry in post.rows?.contains { $0.id.uuidString == entry.key } == true }
                return post
            }
            var size = min(left.count, 100)
            while size > 1, (try? post(size).encoded()) == nil { size /= 2 }
            guard await send(post(size)) else { return false }
            left = left.dropFirst(size)
        }
        return true
    }

    // MARK: - Columns

    func move(column property: DBProperty, by step: Int) {
        guard let next = DBColumns.moved(properties, property.id, by: step) else { return }
        Task { _ = await saveProperties(next) }
    }

    func rename(column property: DBProperty, to name: String) {
        let clean = String(name.trimmingCharacters(in: .whitespaces).prefix(DBLimits.name))
        guard !clean.isEmpty else { return }
        var next = properties
        guard let index = next.firstIndex(where: { $0.id == property.id }) else { return }
        next[index].name = clean
        Task { _ = await saveProperties(next) }
    }

    /// The column changes first, so nothing is emptied unless it did. Its old values stay if the rows don't go.
    func convert(_ property: DBProperty, to kind: DBProperty.Kind) async -> Bool {
        guard canEdit, let live = properties.first(where: { $0.id == property.id }),
              live.id != titleProperty?.id, live.kind != kind else { return false }
        let change = DBConversion.make(live, to: kind, rows: state.rows, members: state.members)
        var next = properties
        guard let index = next.firstIndex(where: { $0.id == live.id }) else { return false }
        next[index] = change.after
        guard await saveProperties(next) else { return false }
        converted = change
        convertedUntil = Date().addingTimeInterval(5)
        _ = await send(cells: change.cells, of: change.rows)
        return true
    }

    func undoConversion() async {
        guard let change = converted, canEdit else { return }
        var next = properties
        // Someone who has changed the column's type since keeps theirs.
        guard let index = next.firstIndex(where: { $0.id == change.after.id }), next[index].kind == change.after.kind else {
            converted = nil
            return
        }
        next[index].kind = change.before.kind
        next[index].options = change.before.options
        guard await saveProperties(next) else { return }
        let back = change.restoring(state.rows)
        if await send(cells: back.cells, of: back.rows) { converted = nil }
    }

    @ViewBuilder
    func columnMenu(_ property: DBProperty) -> some View {
        let isTitle = property.id == titleProperty?.id
        if canEdit {
            Button("Rename", systemImage: "square.and.pencil") {
                newColumnName = property.name
                renaming = property
            }
            if !isTitle {
                if DBColumns.moved(properties, property.id, by: -1) != nil {
                    Button("Move left", systemImage: "chevron.left") { move(column: property, by: -1) }
                }
                if DBColumns.moved(properties, property.id, by: 1) != nil {
                    Button("Move right", systemImage: "chevron.right") { move(column: property, by: 1) }
                }
                Button("Change type", systemImage: "arrow.triangle.2.circlepath") { retyping = property }
            }
        }
        Button("Sort", systemImage: "arrow.up.arrow.down") { sortBy(property) }
        if [.select, .person, .checkbox, .text].contains(property.kind) {
            Button("Group by this", systemImage: "square.stack") { current.groupBy = property.id }
        }
        // Only your own table: nobody else loses the column.
        if !isTitle {
            Button("Hide", systemImage: "eye.slash") { setHidden(hiddenColumns.union([property.id.uuidString])) }
        }
    }
}

/// Change a column's type, saying first how many cells won't fit.
struct DatabaseTypeSheet: View {
    let property: DBProperty
    let rows: [DBRow]
    let members: [SharedRoomMember]
    /// Only a sample starts on another type, to show what won't fit.
    var startsAt: DBProperty.Kind?
    let onChange: (DBProperty.Kind) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var kind: DBProperty.Kind?
    @State private var isBusy = false
    @State private var failed = false

    var body: some View {
        let theme = Theme.current
        let chosen = kind ?? property.kind
        let change = DBConversion.make(property, to: chosen, rows: rows, members: members)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(spacing: 0) {
                        ForEach(DBProperty.Kind.allCases, id: \.self) { option in
                            if option != DBProperty.Kind.allCases.first { RowLine() }
                            ChoiceMarkRow(option.name, isOn: chosen == option) { kind = option }
                        }
                    }
                    .itemCard()
                    if let warning = change.warning {
                        HStack(spacing: Space.s3) {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.danger.color)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text(warning.title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                                Text(warning.detail).font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                            }
                            Spacer(minLength: 0)
                        }
                        .itemCard()
                        .accessibilityElement(children: .combine)
                    }
                    if failed {
                        Text("Couldn’t change the type. Try again.").font(Typeface.caption).foregroundStyle(theme.danger.color)
                    }
                    HeaderPill(isBusy ? "Changing…" : "Change", isProminent: true, expands: true) {
                        Task {
                            isBusy = true
                            defer { isBusy = false }
                            failed = !(await onChange(chosen))
                            if !failed { dismiss() }
                        }
                    }
                    .disabled(isBusy || chosen == property.kind)
                }
                .padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader("Change \(property.name) to", isCloseDisabled: isBusy, onClose: { dismiss() })
        }
        .interactiveDismissDisabled(isBusy)
        .onAppear { if kind == nil { kind = startsAt } }
    }
}

/// One cell of a table, changed where it is: a tap opens its choices or starts typing.
struct DatabaseCell<Shown: View>: View {
    let property: DBProperty
    let value: String
    let members: [SharedRoomMember]
    /// False when the change didn't go.
    let onChange: (String) async -> Bool
    @ViewBuilder let shown: Shown
    @State private var typing = false
    @State private var picking = false
    @State private var draft = ""
    /// The value when the change began, so leaving a cell untouched never puts back what someone else replaced.
    @State private var started = ""
    @FocusState private var focused: Bool

    var body: some View {
        switch property.kind {
        case .checkbox:
            Button { send(value == "true" ? "" : "true") } label: { label }
                .buttonStyle(SoftPress())
        case .select:
            Menu {
                Button("None") { send("") }
                ForEach(property.options, id: \.self) { option in Button(option) { send(option) } }
            } label: { label }
            .accessibilityLabel(spoken)
        case .person:
            Menu {
                Button("No one") { send("") }
                ForEach(members) { member in Button("@\(member.username)") { send(member.username) } }
            } label: { label }
            .accessibilityLabel(spoken)
        case .date:
            Button {
                draft = value
                started = value
                picking = true
            } label: { label }
            .buttonStyle(SoftPress())
            .accessibilityLabel(spoken)
            .sheet(isPresented: $picking) { dateSheet }
        case .text, .link, .number:
            if typing {
                TextField(property.name, text: $draft)
                    .font(Typeface.callout)
                    .foregroundStyle(Theme.current.textPrimary.color)
                    .focused($focused)
                    #if os(iOS)
                    // Numbers and punctuation has a Return key; the decimal pad has no way to finish.
                    .keyboardType(property.kind == .number ? .numbersAndPunctuation : property.kind == .link ? .URL : .default)
                    .textInputAutocapitalization(property.kind == .text ? .sentences : .never)
                    .submitLabel(.done)
                    #endif
                    .onAppear { focused = true }
                    .onSubmit { finish() }
                    .onChange(of: focused) { _, now in if !now { finish() } }
                    .onDisappear { finish() }
            } else {
                Button {
                    draft = value
                    started = value
                    typing = true
                } label: { label }
                .buttonStyle(SoftPress())
                .accessibilityLabel(spoken)
            }
        }
    }

    private var spoken: String { "\(property.name), \(value.isEmpty ? "empty" : value)" }

    private var label: some View {
        shown.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private var dateSheet: some View {
        NavigationStack {
            ScrollView {
                DBValueField(property: property, value: $draft, members: members).padding(Space.s4)
            }
            .background(Backdrop())
            .sheetHeader(property.name, close: "Cancel", onClose: { picking = false }) {
                HeaderPill("Save", isProminent: true) {
                    picking = false
                    if draft != started { send(draft) }
                }
            }
        }
        .halfSheet()
    }

    private func finish() {
        guard typing else { return }
        typing = false
        guard draft != started, draft != value else { return }
        let typed = draft
        Task {
            // What was typed stays in the field when it didn't go.
            if !(await onChange(typed)) { typing = true }
        }
    }

    private func send(_ next: String) {
        guard next != value else { return }
        Task { _ = await onChange(next) }
    }
}

/// A row's page: a line for each property, its name on the left and its value on the right.
struct DatabaseRowLine: View {
    let property: DBProperty
    @Binding var value: String
    let members: [SharedRoomMember]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let theme = Theme.current
        if property.kind == .checkbox {
            Toggle(property.name, isOn: Binding { value == "true" } set: { value = $0 ? "true" : "" })
                .toggleStyle(GlassToggleStyle())
                .font(Typeface.body)
                .padding(.vertical, Space.s3)
        } else {
            let stacked = typeSize.isAccessibilitySize
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s2))
                : AnyLayout(HStackLayout(spacing: Space.s3))
            layout {
                Text(property.name).font(Typeface.body.weight(.medium)).foregroundStyle(theme.textPrimary.color)
                if !stacked { Spacer(minLength: Space.s3) }
                control(stacked)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, Space.s3)
        }
    }

    @ViewBuilder
    private func control(_ stacked: Bool) -> some View {
        let theme = Theme.current
        switch property.kind {
        case .text, .link, .number:
            TextField(property.name, text: $value, prompt: Text("Empty").foregroundStyle(theme.textTertiary.color), axis: .vertical)
                .font(Typeface.callout)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(stacked ? .leading : .trailing)
                #if os(iOS)
                .keyboardType(property.kind == .number ? .decimalPad : property.kind == .link ? .URL : .default)
                .textInputAutocapitalization(property.kind == .text ? .sentences : .never)
                #endif
        case .select:
            Menu {
                Button("None") { value = "" }
                ForEach(property.options, id: \.self) { option in Button(option) { value = option } }
            } label: {
                if value.isEmpty { empty("None") } else { DatabaseChip(text: value) }
            }
            .accessibilityLabel("\(property.name), \(value.isEmpty ? "None" : value)")
        case .person:
            Menu {
                Button("No one") { value = "" }
                ForEach(members) { member in Button("@\(member.username)") { value = member.username } }
            } label: {
                empty(value.isEmpty ? "No one" : "@\(value)")
            }
            .accessibilityLabel("\(property.name), \(value.isEmpty ? "No one" : value)")
        case .date:
            if let date = DBDay.date(value) {
                HStack(spacing: Space.s2) {
                    DateTimeField(property.name, selection: Binding { date } set: { value = DBDay.text($0) },
                                  displayedComponents: .date)
                    .hidingLabel()
                    .font(Typeface.callout)
                    HeaderButton("Clear \(property.name)", systemImage: "xmark") { value = "" }
                }
            } else {
                HeaderPill("Add date", systemImage: "calendar") { value = DBDay.text(Date()) }
            }
        case .checkbox:
            EmptyView()
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color).contentShape(Rectangle())
    }
}
