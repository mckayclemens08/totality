import SwiftUI
import TotalityCore
import TotalityUI

// Gallery, Calendar and Timeline (step 6 mockup, Databases screens 1–3).
extension DatabaseDocView {
    var titleProperty: DBProperty? { state.schema?.titleProperty }
    var statusProperty: DBProperty? { properties.first { $0.kind == .select } }
    var personProperty: DBProperty? { properties.first { $0.kind == .person } }
    var dateProperty: DBProperty? { properties.first { $0.id == current.dateProperty } ?? properties.first { $0.kind == .date } }

    func title(_ row: DBRow) -> String { titleProperty.flatMap { row.value($0) } ?? "Untitled" }

    // MARK: Gallery

    @ViewBuilder
    func gallery(_ rows: [DBRow]) -> some View {
        let groups = DatabaseQuery.groups(rows, view: current, properties: properties)
        let grouped = current.groupBy != nil
        VStack(alignment: .leading, spacing: Space.s4) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: Space.s2) {
                    if grouped {
                        let name = properties.first { $0.id == current.groupBy }?.name ?? ""
                        Text(group.key.map { personName($0, grouped: true) } ?? "No \(name.lowercased())")
                            .font(Typeface.tileLabel)
                            .foregroundStyle(Theme.current.textSecondary.color)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Space.s8 * 2), spacing: Space.s3)], spacing: Space.s3) {
                        ForEach(group.rows) { row in card(row) }
                    }
                }
            }
        }
    }

    /// A drawn landscape in the row's color, then its name. The status is said in words too.
    func card(_ row: DBRow) -> some View {
        let theme = Theme.current
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        let status = statusProperty.flatMap { property in row.value(property).map { (property, $0) } }
        let detail = cardDetail(row, skipping: status?.0.id)
        return Button { editing = row } label: {
            VStack(alignment: .leading, spacing: 0) {
                SceneArt(scene(for: row))
                    .frame(maxWidth: .infinity)
                    .frame(height: Space.s8 + Space.s7)
                    .clipped()
                VStack(alignment: .leading, spacing: Space.s2) {
                    // Room for two lines on every card, so the ones side by side are the same height.
                    Text(title(row))
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .multilineTextAlignment(.leading)
                    if let (property, value) = status {
                        DatabaseChip(text: value, tint: property.tint(value))
                    }
                    if !detail.isEmpty {
                        Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            .multilineTextAlignment(.leading)
                    }
                }
                .padding(Space.s3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(shape)
            .neumorphic(.raised, in: shape)
        }
        .buttonStyle(SoftPress())
        .accessibilityElement(children: .combine)
        .accessibilityHint(canEdit ? "Edits this row" : "Opens this row")
    }

    /// The landscape goes with the status color, so rows of one color look alike.
    private func scene(for row: DBRow) -> String {
        let index = statusProperty.flatMap { property in row.value(property).flatMap { property.tintIndex($0) } }
        return index.map { ["dawn1", "pine1", "dusk1", "pine4", "lake1"][$0] } ?? SceneArt.scene(for: row.id.uuidString)
    }

    func initials(_ handle: String) -> some View {
        let letters = handle.split(whereSeparator: { "._-".contains($0) }).prefix(2).compactMap(\.first).map(String.init).joined()
        return Text((letters.isEmpty ? String(handle.prefix(2)) : letters).uppercased())
            .font(Typeface.micro)
            .foregroundStyle(Theme.current.accentOn.color)
            .frame(width: Space.s5, height: Space.s5)
            .background(Theme.current.accent.color, in: Circle())
            .accessibilityLabel("@\(handle)")
    }

    func personName(_ value: String, grouped: Bool) -> String {
        guard grouped, let id = current.groupBy, properties.first(where: { $0.id == id })?.kind == .person else { return value }
        return "@\(value)"
    }

    // MARK: Calendar

    @ViewBuilder
    func calendar(_ rows: [DBRow]) -> some View {
        let theme = Theme.current
        let cal = Calendar.current
        let byDay = DatabaseQuery.byDay(rows, property: dateProperty)
        let start = cal.date(from: cal.dateComponents([.year, .month], from: month)) ?? month
        let days = cal.range(of: .day, in: .month, for: start)?.count ?? 30
        let lead = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                Text(start.formatted(.dateTime.month(.wide).year()))
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
                HeaderButton("Previous month", systemImage: "chevron.left") { month = cal.date(byAdding: .month, value: -1, to: start) ?? month }
                HeaderPill("Today") { month = Date(); selectedDay = DBDay.text(Date()) }
                HeaderButton("Next month", systemImage: "chevron.right") { month = cal.date(byAdding: .month, value: 1, to: start) ?? month }
            }
            if dateProperty == nil {
                EmptyCard("No date property", systemImage: "calendar")
            } else {
                let symbols = cal.veryShortStandaloneWeekdaySymbols
                let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s1), count: 7), spacing: Space.s1) {
                    ForEach(MonthCell.cells(headings: ordered.count, blanks: lead, days: days), id: \.self) { cell in
                        switch cell {
                        case .heading(let index):
                            Text(ordered[index]).font(Typeface.micro).foregroundStyle(theme.textTertiary.color)
                        case .blank:
                            Color.clear.frame(height: Space.s6)
                        case .day(let day):
                            let key = DBDay.text(cal.date(byAdding: .day, value: day - 1, to: start) ?? start)
                            dayCell(day: day, key: key, count: byDay[key]?.count ?? 0)
                        }
                    }
                }
                .padding(Space.s2)
                .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                if let selectedDay, let date = DBDay.date(selectedDay) {
                    Text(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                        .font(Typeface.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    ForEach(byDay[selectedDay] ?? []) { row in
                        listRow(row)
                    }
                    if canEdit {
                        HeaderPill("Row on \(date.formatted(.dateTime.month(.abbreviated).day()))", systemImage: "plus") {
                            editing = DBRow(order: state.nextOrder, values: newRowValues())
                        }
                    }
                }
                undated(DatabaseQuery.undated(rows, by: [dateProperty]))
            }
        }
    }

    /// Rows with no date sit under the calendar or timeline, never left out.
    @ViewBuilder
    func undated(_ rows: [DBRow]) -> some View {
        if !rows.isEmpty {
            Text("No date")
                .font(Typeface.headline)
                .foregroundStyle(Theme.current.textPrimary.color)
            LazyVStack(spacing: Space.s2) {
                ForEach(rows) { row in listRow(row) }
            }
        }
    }

    func dayCell(day: Int, key: String, count: Int) -> some View {
        let theme = Theme.current
        let isSelected = selectedDay == key
        let isToday = key == DBDay.text(Date())
        return Button { selectedDay = key } label: {
            VStack(spacing: Space.s1 / 2) {
                Text("\(day)")
                    .font(Typeface.caption.weight(isToday ? .semibold : .regular))
                    .foregroundStyle(isSelected ? theme.accentOn.color : theme.textPrimary.color)
                Circle()
                    .fill(count > 0 ? (isSelected ? theme.accentOn.color : theme.textPrimary.color) : .clear)
                    .frame(width: Space.s1, height: Space.s1)
            }
            .frame(maxWidth: .infinity, minHeight: Space.s6)
            .background(isSelected ? theme.accent.color : .clear, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(DBDay.date(key)?.formatted(.dateTime.month(.wide).day()) ?? key)
        .accessibilityValue(count == 0 ? "" : (count == 1 ? "1 row" : "\(count) rows"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    func listRow(_ row: DBRow) -> some View {
        let theme = Theme.current
        return Button { editing = row } label: {
            HStack(spacing: Space.s3) {
                if let person = personProperty.flatMap({ row.value($0) }) { initials(person) }
                VStack(alignment: .leading, spacing: Space.s1 / 2) {
                    Text(title(row)).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                    let detail = [statusProperty.flatMap { row.value($0) }, personProperty.flatMap { row.value($0) }.map { "@\($0)" }]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !detail.isEmpty {
                        Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                }
                Spacer(minLength: 0)
            }
            .itemCard()
        }
        .buttonStyle(SoftPress())
    }

    // MARK: Timeline

    /// Names stay put; the days and their bars scroll sideways under the day numbers.
    @ViewBuilder
    func timeline(_ rows: [DBRow]) -> some View {
        let theme = Theme.current
        let start = properties.first { $0.id == current.startProperty }
        let spans = DatabaseQuery.spans(rows, start: start, end: dateProperty)
        if spans.isEmpty {
            EmptyCard("No dated rows", systemImage: "calendar.day.timeline.left")
        } else {
            let first = DBDay.date(spans.map(\.start).min()) ?? Date()
            let last = DBDay.date(spans.map(\.end).max()) ?? first
            let cal = Calendar.current
            let dayCount = min(max(1, (cal.dateComponents([.day], from: first, to: last).day ?? 0) + 1), 366)
            // A short span fills the card, so every day and its number is on screen; a long one scrolls.
            let width = dayCount > 14 ? timelineDay * 4 / 3 : max(timelineDay, timelineWidth / CGFloat(dayCount))
            VStack(alignment: .leading, spacing: Space.s2) {
                Text("\(first.formatted(.dateTime.month(.abbreviated).day()))–\(last.formatted(.dateTime.month(.abbreviated).day().year()))")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
                HStack(alignment: .top, spacing: Space.s3) {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(height: Space.s6)
                        ForEach(spans) { span in
                            RowLine()
                            Text(title(span.row))
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                                .frame(height: timelineRow, alignment: .leading)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(width: Space.s8 * 2)
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            LazyHStack(spacing: 0) {
                                ForEach(0..<dayCount, id: \.self) { offset in
                                    let date = cal.date(byAdding: .day, value: offset, to: first) ?? first
                                    Text("\(cal.component(.day, from: date))")
                                        .font(Typeface.micro)
                                        .foregroundStyle(theme.textTertiary.color)
                                        .frame(width: width)
                                }
                            }
                            .frame(width: width * CGFloat(dayCount), height: Space.s6)
                            ForEach(spans) { span in
                                let from = cal.dateComponents([.day], from: first, to: DBDay.date(span.start) ?? first).day ?? 0
                                let length = (cal.dateComponents([.day], from: DBDay.date(span.start) ?? first, to: DBDay.date(span.end) ?? first).day ?? 0) + 1
                                let person = personProperty.flatMap { span.row.value($0) }
                                let tint = statusProperty.flatMap { property in span.row.value(property).flatMap { property.tint($0) } }
                                RowLine()
                                Button { editing = span.row } label: {
                                    Capsule()
                                        .fill(tint ?? theme.accent.color)
                                        .frame(width: width * CGFloat(max(1, min(length, dayCount))), height: Space.s4)
                                        .padding(.leading, width * CGFloat(min(max(0, from), dayCount - 1)))
                                        .frame(width: width * CGFloat(dayCount), alignment: .leading)
                                        .frame(height: timelineRow)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(SoftPress())
                                .accessibilityLabel("\(title(span.row)), \(DBDay.short(span.start) ?? "") to \(DBDay.short(span.end) ?? "")\(person.map { ", @\($0)" } ?? "")")
                            }
                        }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { timelineWidth = $0 }
                }
                .itemCard()
            }
        }
        undated(DatabaseQuery.undated(rows, by: [start, dateProperty]))
    }
}

/// A month's grid as one list. Weekday letters, blanks and days numbered separately shared ids, and the grid
/// dropped the first days of the month (2026-12-23).
enum MonthCell: Hashable {
    case heading(Int), blank(Int), day(Int)

    static func cells(headings: Int, blanks: Int, days: Int) -> [MonthCell] {
        (0..<headings).map(MonthCell.heading) + (0..<blanks).map(MonthCell.blank) + (1...max(1, days)).map(MonthCell.day)
    }
}
