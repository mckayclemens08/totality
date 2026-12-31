import Foundation
import TotalityCore

// Moving a column, changing its type and finding rows: the rules, apart from their screens.

extension DBRow {
    /// The properties whose values differ from an earlier copy of this row.
    func cells(changedFrom other: DBRow) -> [String] {
        Set(values.keys).union(other.values.keys).filter { values[$0] != other.values[$0] }.sorted()
    }
}

/// Columns other than the one that names each row, which stays first and stays text.
enum DBColumns {
    static func others(_ properties: [DBProperty]) -> [DBProperty] {
        let title = properties.first { $0.kind == .text }?.id
        return properties.filter { $0.id != title }
    }

    /// The properties with one column a place to the left (-1) or right (1). Nil when it can't go there.
    static func moved(_ properties: [DBProperty], _ id: UUID, by step: Int) -> [DBProperty]? {
        var rest = others(properties)
        guard let index = rest.firstIndex(where: { $0.id == id }), rest.indices.contains(index + step) else { return nil }
        rest.swapAt(index, index + step)
        return properties.filter { $0.kind == .text }.prefix(1) + rest
    }
}

/// A column becoming another type: what the new column is, the cells that change and the ones that won't fit.
struct DBConversion: Equatable {
    let before: DBProperty
    let after: DBProperty
    /// Rows whose value changes, as they'll be.
    var rows: [DBRow] = []
    /// What each of those rows held, by row ID.
    var was: [UUID: String] = [:]
    /// The values that won't fit, one per row that ends up empty.
    var lost: [String] = []

    var cells: [String: [String]] { Self.cells(rows, after.id) }

    private static func cells(_ rows: [DBRow], _ property: UUID) -> [String: [String]] {
        Dictionary(rows.map { ($0.id.uuidString, [property.uuidString]) }, uniquingKeysWith: { first, _ in first })
    }

    static func make(_ property: DBProperty, to kind: DBProperty.Kind, rows: [DBRow], members: [SharedRoomMember]) -> DBConversion {
        var after = property
        after.kind = kind
        after.options = []
        var choices: [String] = []
        let key = property.id.uuidString
        var changed: [DBRow] = []
        var was: [UUID: String] = [:]
        var lost: [String] = []
        for row in rows {
            guard let value = row.value(property) else { continue }
            var next = convert(value, from: property.kind, to: kind, members: members)
            if kind == .select, let choice = next, !choices.contains(choice) {
                if choices.count < DBLimits.options { choices.append(choice) } else { next = nil }
            }
            if next == nil { lost.append(value) }
            guard next != value else { continue }
            var row = row
            row.values[key] = next?.isEmpty == false ? next : nil
            was[row.id] = value
            changed.append(row)
        }
        after.options = choices
        return DBConversion(before: property, after: after, rows: changed, was: was, lost: lost)
    }

    /// A value as the new type holds it. Nil when it doesn't fit; empty for an unticked box, which loses nothing.
    static func convert(_ value: String, from: DBProperty.Kind, to: DBProperty.Kind, members: [SharedRoomMember]) -> String? {
        guard from != to else { return value }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let plain = from == .checkbox ? (value == "true" ? "Yes" : "") : text
        switch to {
        case .text: return plain
        case .select: return plain.count <= DBLimits.name ? plain : nil
        case .number:
            let digits = plain.replacingOccurrences(of: ",", with: "")
            guard let number = Double(digits), number.isFinite else { return nil }
            return digits
        case .date: return day(plain)
        case .person:
            let name = (plain.hasPrefix("@") ? String(plain.dropFirst()) : plain).lowercased()
            return members.first { $0.username.lowercased() == name }?.username
        case .link:
            return plain.contains(".") && !plain.contains(where: \.isWhitespace) ? plain : nil
        case .checkbox:
            switch plain.lowercased() {
            case "true", "yes", "checked", "x", "1": return "true"
            case "false", "no", "unchecked", "0", "": return ""
            default: return nil
            }
        }
    }

    private static func day(_ text: String) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = .gmt
        format.isLenient = false
        for pattern in ["yyyy-MM-dd", "M/d/yyyy", "MMM d, yyyy", "MMMM d, yyyy"] {
            format.dateFormat = pattern
            if let date = format.date(from: text) {
                let day = DBDay.text(date, in: calendar)
                if day.count == 10 { return day }
            }
        }
        return nil
    }

    /// What putting the column back changes: only cells nobody has changed since, in rows still there.
    func restoring(_ current: [DBRow]) -> (rows: [DBRow], cells: [String: [String]]) {
        let key = after.id.uuidString
        let converted = Dictionary(rows.map { ($0.id, $0.values[key]) }, uniquingKeysWith: { first, _ in first })
        let back: [DBRow] = current.compactMap { row in
            guard let became = converted[row.id], let old = was[row.id], row.values[key] == became else { return nil }
            var row = row
            row.values[key] = old
            return row
        }
        return (back, Self.cells(back, after.id))
    }

    /// What the sheet says about the first value that won't fit.
    var warning: (title: String, detail: String)? {
        guard let first = lost.first else { return nil }
        let count = lost.count
        let reason = switch after.kind {
        case .number: "isn’t a number"
        case .date: "isn’t a date"
        case .person: "isn’t a member"
        case .link: "isn’t a link"
        case .checkbox: "isn’t yes or no"
        case .select: "can’t be a choice"
        case .text: "doesn’t fit"
        }
        let shown = first.count > 40 ? first.prefix(40) + "…" : Substring(first)
        return (count == 1 ? "1 row won’t fit" : "\(count) rows won’t fit",
                "“\(shown)” \(reason). \(count == 1 ? "It’ll" : "They’ll") be empty.")
    }
}

extension DatabaseQuery {
    /// Rows with these words in any of their cells, within the rows the view already shows.
    static func search(_ rows: [DBRow], _ words: String, properties: [DBProperty]) -> [DBRow] {
        let words = words.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return rows }
        return rows.filter { row in
            properties.contains { property in
                guard property.kind != .checkbox, let value = row.value(property) else { return false }
                let shown = switch property.kind {
                case .person: "@\(value)"
                case .date: DBDay.short(value) ?? value
                default: value
                }
                return shown.localizedStandardContains(words)
            }
        }
    }
}
