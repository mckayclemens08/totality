import SwiftUI
import TotalityCore
import TotalityUI

// Table and Board on the phone (approved mockup X79, 2026-12-22).
extension DatabaseDocView {
    /// Rows a table shows before "Show more": every column of every row is on the screen at once, so it can't be lazy.
    static let tablePage = 100

    // MARK: Table

    @ViewBuilder
    func table(_ rows: [DBRow]) -> some View {
        let page = Array(rows.prefix(tableRows))
        VStack(alignment: .leading, spacing: Space.s3) {
            DatabaseTable(
                rows: page, titleProperty: titleProperty, columns: properties.filter { $0.id != titleProperty?.id && !hiddenColumns.contains($0.id.uuidString) },
                sort: current.sort, title: title, onSort: sortBy, onOpen: { editing = $0 },
                members: state.members,
                onCell: canEdit ? { row, property, value in await save(cell: property, of: row, to: value) } : nil,
                menu: { AnyView(columnMenu($0)) }
            )
            let hidden = properties.filter { $0.id != titleProperty?.id && hiddenColumns.contains($0.id.uuidString) }
            if !hidden.isEmpty {
                HeaderMenu("Hidden columns", systemImage: "eye") {
                    ForEach(hidden) { property in
                        Button("Show \(property.name)") { setHidden(hiddenColumns.subtracting([property.id.uuidString])) }
                    }
                }
            }
            if rows.count > page.count {
                HeaderPill("Show \(min(Self.tablePage, rows.count - page.count)) more", expands: true) { tableRows += Self.tablePage }
            }
        }
    }

    /// A tap on a column's name sorts by it, a second turns the order round, and a third goes back to the order
    /// rows were added in.
    func sortBy(_ property: DBProperty) {
        guard current.sort?.property == property.id else { current.sort = DBSort(property: property.id); return }
        current.sort = current.sort?.ascending == true ? DBSort(property: property.id, ascending: false) : nil
    }

    // MARK: Board

    /// What a board's columns are: the view's grouping, or the first property with set choices.
    var boardProperty: DBProperty? { properties.first { $0.id == current.groupBy } ?? statusProperty }

    @ViewBuilder
    func board(_ rows: [DBRow]) -> some View {
        if let property = boardProperty {
            let columns = DatabaseQuery.board(rows, by: property, hidesEmpty: current.hideEmptyGroups)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Space.s3) {
                    ForEach(columns) { column in
                        boardColumn(column, property: property, columns: columns)
                    }
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
            }
            // Columns run to the screen's edges, past the page's own margins.
            .padding(.horizontal, -Space.s4)
        } else {
            EmptyCard("No Select property", systemImage: "rectangle.split.3x1") {
                if canEdit { HeaderPill("Properties") { showingProperties = true } }
            }
        }
    }

    private func boardColumn(_ column: DatabaseQuery.Group, property: DBProperty, columns: [DatabaseQuery.Group]) -> some View {
        let name = columnName(column.key, property: property)
        return VStack(alignment: .leading, spacing: Space.s3) {
            DatabaseChip(text: "\(name) \(column.rows.count)", tint: column.key.flatMap { property.tint($0) })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(column.rows.count == 1 ? "\(name), 1 row" : "\(name), \(column.rows.count) rows")
            .accessibilityAddTraits(.isHeader)
            LazyVStack(spacing: Space.s2) {
                ForEach(column.rows) { row in boardCard(row, in: column, property: property, columns: columns) }
            }
            if canEdit, state.rows.count < DBLimits.rows {
                HeaderPill("Add row", systemImage: "plus", expands: true) {
                    editing = DBRow(order: state.nextOrder, values: column.key.map { [property.id.uuidString: $0] } ?? [:])
                }
            }
        }
        .frame(width: Space.s8 * 4, alignment: .leading)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { ids, _ in
            guard canEdit, !isBusy, let id = ids.first.flatMap(UUID.init), let row = state.rows.first(where: { $0.id == id }) else { return false }
            move(row, to: column.key, property: property)
            return true
        }
    }

    @ViewBuilder
    private func boardCard(_ row: DBRow, in column: DatabaseQuery.Group, property: DBProperty, columns: [DatabaseQuery.Group]) -> some View {
        let theme = Theme.current
        let detail = cardDetail(row, skipping: property.id)
        let card = Button { editing = row } label: {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title(row))
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .multilineTextAlignment(.leading)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                if !detail.isEmpty {
                    Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
        if canEdit {
            card
                .draggable(row.id.uuidString)
                .contextMenu {
                    ForEach(columns.filter { $0.key != column.key }) { other in
                        Button("Move to \(columnName(other.key, property: property))") { move(row, to: other.key, property: property) }
                            .disabled(isBusy)
                    }
                }
        } else {
            card
        }
    }

    func cardDetail(_ row: DBRow, skipping: UUID? = nil) -> String {
        DatabaseQuery.cardDetail(row, properties: properties, view: current, hidden: hiddenColumns, skipping: skipping)
    }

    private func columnName(_ key: String?, property: DBProperty) -> String {
        guard let key else { return "No \(property.name.lowercased())" }
        switch property.kind {
        case .person: return "@\(key)"
        case .checkbox: return key == "true" ? property.name : "Not \(property.name.lowercased())"
        case .date: return DBDay.short(key) ?? key
        default: return key
        }
    }

    private func move(_ row: DBRow, to key: String?, property: DBProperty) {
        guard canEdit, row.value(property) != key else { return }
        var moved = row
        moved.values[property.id.uuidString] = key
        Task { _ = await save(row: .save(moved, from: row)) }
    }
}

extension DatabaseQuery {
    /// What a card says under its name: the database's other text column (the bed, in a garden), and whatever
    /// the view is sorted by. A database with no other text column says who and when. `skipping` is the property
    /// the card already stands under.
    static func cardDetail(_ row: DBRow, properties: [DBProperty], view: DBView, hidden: Set<String>, skipping: UUID? = nil) -> String {
        let title = properties.first { $0.kind == .text }?.id
        let open = properties.filter { $0.id != title && $0.id != skipping && !hidden.contains($0.id.uuidString) }
        var shown: [DBProperty] = []
        if let extra = open.first(where: { $0.kind == .text }) {
            shown = [extra]
            if let sorted = open.first(where: { $0.id == view.sort?.property }), sorted.id != extra.id,
               [.person, .date, .number].contains(sorted.kind) {
                shown.append(sorted)
            }
        } else {
            shown = [open.first { $0.kind == .person },
                     open.first { $0.id == view.dateProperty } ?? open.first { $0.kind == .date }].compactMap { $0 }
        }
        return shown.compactMap { property in
            row.value(property).map { value in
                switch property.kind {
                case .person: "@\(value)"
                case .date: DBDay.short(value) ?? value
                default: value
                }
            }
        }.joined(separator: " · ")
    }

    /// A board's columns. A Select's every choice gets one, in its own order, so there's somewhere to put a row.
    static func board(_ rows: [DBRow], by property: DBProperty, hidesEmpty: Bool) -> [Group] {
        groups(rows, view: DBView(name: "", groupBy: property.id, hideEmptyGroups: hidesEmpty), properties: [property])
    }
}

/// A value from a set of choices, or a count.
struct DatabaseChip: View {
    let text: String
    /// A choice's own color.
    var tint: Color?

    var body: some View {
        Text(text)
            .font(Typeface.caption.weight(.medium))
            .foregroundStyle(tint ?? Theme.current.textSecondary.color)
            .lineLimit(1)
            .padding(.horizontal, Space.s2)
            .padding(.vertical, Space.s1)
            .background(Theme.current.highlight.color, in: Capsule())
    }
}

/// Rows and columns. The row's name stays put while the other columns scroll sideways under their headings.
private struct DatabaseTable: View {
    let rows: [DBRow]
    let titleProperty: DBProperty?
    let columns: [DBProperty]
    let sort: DBSort?
    let title: (DBRow) -> String
    let onSort: (DBProperty) -> Void
    let onOpen: (DBRow) -> Void
    let members: [SharedRoomMember]
    /// Nil for someone who can't edit: a tap on a cell then opens the row.
    let onCell: ((UUID, DBProperty, String) async -> Bool)?
    let menu: (DBProperty) -> AnyView
    /// One height for every row, so the two halves line up at any text size.
    @ScaledMetric(relativeTo: .body) private var height = Space.s7
    /// Columns grow with the text, so larger words still fit their column.
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                heading(titleProperty, fallback: "Title", width: Space.s8 * 2)
                ForEach(rows) { row in
                    Button { onOpen(row) } label: {
                        Text(title(row))
                            .font(Typeface.callout.weight(.medium))
                            .foregroundStyle(Theme.current.textPrimary.color)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, Space.s3)
                            .frame(width: Space.s8 * 2, height: height, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(SoftPress())
                    .overlay(alignment: .top) { line }
                    .accessibilityLabel(spoken(row))
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) { ForEach(columns) { heading($0, fallback: "", width: width($0)) } }
                    ForEach(rows) { row in
                        HStack(spacing: 0) {
                            ForEach(columns) { property in
                                // An empty cell still holds its place, or the next value slides under its heading.
                                Color.clear
                                    .frame(width: width(property), height: height)
                                    .overlay(alignment: .leading) { editable(row, property).padding(.horizontal, Space.s3) }
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { onOpen(row) }
                        .overlay(alignment: .top) { line }
                    }
                }
            }
            // The name's button reads the whole row aloud.
            .accessibilityElement(children: .contain)
        }
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private var line: some View { Rectangle().fill(Theme.current.highlight.color).frame(height: Space.hairline) }

    private func width(_ property: DBProperty) -> CGFloat {
        // A column of short words is narrow, so more of the table is on the screen.
        let isShort = property.kind == .text && rows.allSatisfy { ($0.value(property)?.count ?? 0) <= 8 }
        let width = switch property.kind {
        case .checkbox, .number, .date, .select: Space.s8 + Space.s7
        case .person: Space.s8 + Space.s4
        case .text: isShort ? Space.s8 + Space.s4 : Space.s8 * 3
        case .link: Space.s8 * 3
        }
        return width * max(1, scale)
    }

    @ViewBuilder
    private func heading(_ property: DBProperty?, fallback: String, width: CGFloat) -> some View {
        let theme = Theme.current
        let sorted = property.flatMap { sort?.property == $0.id ? sort : nil }
        // A tap sorts; holding the name opens the column's menu.
        Menu {
            if let property { menu(property) }
        } label: {
            HStack(spacing: Space.s1) {
                Text(property?.name ?? fallback).lineLimit(1)
                if let sorted { Image(systemName: sorted.ascending ? "arrow.up" : "arrow.down").font(Typeface.micro) }
            }
            .font(Typeface.caption.weight(.medium))
            .foregroundStyle((sorted == nil ? theme.textSecondary : theme.textPrimary).color)
            .padding(.horizontal, Space.s3)
            .frame(width: width, height: height, alignment: .leading)
            .contentShape(Rectangle())
        } primaryAction: {
            if let property { onSort(property) }
        }
        .accessibilityLabel(property?.name ?? fallback)
        .accessibilityValue(sorted.map { $0.ascending ? "Sorted, first to last" : "Sorted, last to first" } ?? "Not sorted")
    }

    @ViewBuilder
    private func editable(_ row: DBRow, _ property: DBProperty) -> some View {
        if let onCell {
            DatabaseCell(property: property, value: row.value(property) ?? "", members: members,
                         onChange: { await onCell(row.id, property, $0) }) { cell(row, property) }
        } else {
            cell(row, property)
        }
    }

    @ViewBuilder
    private func cell(_ row: DBRow, _ property: DBProperty) -> some View {
        let theme = Theme.current
        if property.kind == .checkbox {
            let on = row.value(property) == "true"
            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                .foregroundStyle((on ? theme.textPrimary : theme.textTertiary).color)
                .accessibilityLabel(on ? "\(property.name), checked" : "\(property.name), not checked")
        } else if let value = row.value(property) {
            if property.kind == .select {
                DatabaseChip(text: value, tint: property.tint(value))
            } else {
                Text(Self.shown(value, property))
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    static func shown(_ value: String, _ property: DBProperty) -> String {
        switch property.kind {
        case .person: "@\(value)"
        case .date: DBDay.short(value) ?? value
        default: value
        }
    }

    private func spoken(_ row: DBRow) -> String {
        ([title(row)] + columns.compactMap { property in
            row.value(property).map { "\(property.name), \(property.kind == .checkbox ? ($0 == "true" ? "checked" : "not checked") : Self.shown($0, property))" }
        }).joined(separator: ". ")
    }
}

extension DBProperty {
    /// A choice keeps one of five colors by its place in the list. Nil for a value that isn't a choice.
    func tintIndex(_ value: String) -> Int? {
        kind == .select ? options.firstIndex(of: value).map { $0 % 5 } : nil
    }

    func tint(_ value: String) -> Color? {
        let theme = Theme.current
        return tintIndex(value).map { [theme.clay, theme.pine, theme.gold, theme.teal, theme.blue][$0].color }
    }
}
