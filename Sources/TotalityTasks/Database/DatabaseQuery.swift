import Foundation

/// What a view shows: rows filtered, sorted and grouped, then placed by date for Calendar and Timeline.
public enum DatabaseQuery {
    public static func matches(_ row: DBRow, _ filter: DBFilter, properties: [DBProperty]) -> Bool {
        guard let property = properties.first(where: { $0.id == filter.property }) else { return true }
        let value = row.value(property)
        let wanted = filter.value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch filter.op {
        case .isEmpty: return value == nil
        case .isNotEmpty: return value != nil
        case .isChecked: return value == "true"
        case .isNotChecked: return value != "true"
        default: break
        }
        guard filter.op.needsValue else { return true }
        // A filter with nothing typed yet hides nothing.
        if wanted.isEmpty { return true }
        switch filter.op {
        case .is:
            if property.kind == .number { return number(value) == number(wanted) }
            return value?.caseInsensitiveCompare(wanted) == .orderedSame
        case .isNot:
            return value?.caseInsensitiveCompare(wanted) != .orderedSame
        case .contains:
            return value?.localizedCaseInsensitiveContains(wanted) ?? false
        case .onOrBefore:
            guard let value, DBDay.parse(value) != nil, DBDay.parse(wanted) != nil else { return false }
            return value <= wanted
        case .onOrAfter:
            guard let value, DBDay.parse(value) != nil, DBDay.parse(wanted) != nil else { return false }
            return value >= wanted
        case .greaterThan:
            guard let a = number(value), let b = number(wanted) else { return false }
            return a > b
        case .lessThan:
            guard let a = number(value), let b = number(wanted) else { return false }
            return a < b
        default:
            return true
        }
    }

    /// The rows a view shows, in its order. Without a sort, rows keep the order they were added.
    public static func rows(_ rows: [DBRow], view: DBView, properties: [DBProperty]) -> [DBRow] {
        let kept = rows.filter { row in
            guard !view.filters.isEmpty else { return true }
            let results = view.filters.map { matches(row, $0, properties: properties) }
            return view.matchAll ? results.allSatisfy { $0 } : results.contains(true)
        }
        let byOrder = kept.sorted { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
        guard let sort = view.sort, let property = properties.first(where: { $0.id == sort.property }) else { return byOrder }
        // A stable sort: empty values always go last, whichever way it runs.
        return byOrder.enumerated().sorted { a, b in
            let order = compare(a.element.value(property), b.element.value(property), property)
            if order == .orderedSame { return a.offset < b.offset }
            if a.element.value(property) == nil { return false }
            if b.element.value(property) == nil { return true }
            return sort.ascending ? order == .orderedAscending : order == .orderedDescending
        }.map(\.element)
    }

    public struct Group: Identifiable, Equatable, Sendable {
        /// The value, or nil for rows without one.
        public let key: String?
        public let rows: [DBRow]
        public var id: String { key ?? "" }
    }

    /// Rows split by the view's group property, in the property's own order (a select's options) and then by
    /// value. Rows without a value come last, under "No <property>".
    public static func groups(_ rows: [DBRow], view: DBView, properties: [DBProperty]) -> [Group] {
        guard let id = view.groupBy, let property = properties.first(where: { $0.id == id }) else {
            return [Group(key: nil, rows: rows)]
        }
        var keys: [String] = property.kind == .select ? property.options : []
        var byKey: [String: [DBRow]] = [:]
        var none: [DBRow] = []
        for row in rows {
            guard let value = row.value(property) else { none.append(row); continue }
            if !keys.contains(value) { keys.append(value) }
            byKey[value, default: []].append(row)
        }
        let extra = keys.dropFirst(property.kind == .select ? property.options.count : 0).sorted {
            compare($0, $1, property) == .orderedAscending
        }
        let ordered = (property.kind == .select ? property.options : []) + extra
        var groups = ordered.map { Group(key: $0, rows: byKey[$0] ?? []) }
        groups.append(Group(key: nil, rows: none))
        return groups.filter { !$0.rows.isEmpty || (!view.hideEmptyGroups && $0.key != nil) }
    }

    /// Rows on each day of a month, for Calendar.
    public static func byDay(_ rows: [DBRow], property: DBProperty?) -> [String: [DBRow]] {
        guard let property else { return [:] }
        var out: [String: [DBRow]] = [:]
        for row in rows {
            if let day = row.value(property), DBDay.parse(day) != nil { out[day, default: []].append(row) }
        }
        return out
    }

    /// The rows none of these dates places, so Calendar and Timeline can list them instead.
    public static func undated(_ rows: [DBRow], by properties: [DBProperty?]) -> [DBRow] {
        rows.filter { row in
            !properties.compactMap { $0 }.contains { property in row.value(property).flatMap { DBDay.parse($0) } != nil }
        }
    }

    public struct Span: Identifiable, Equatable, Sendable {
        public let row: DBRow
        public let start: String
        public let end: String
        public var id: UUID { row.id }
    }

    /// A bar per row from its start to its end date, for Timeline. A row with only one of them is one day long;
    /// one with neither isn't shown. An end before the start is drawn from the end.
    public static func spans(_ rows: [DBRow], start: DBProperty?, end: DBProperty?) -> [Span] {
        rows.compactMap { row in
            let s = start.flatMap { row.value($0) }.flatMap { DBDay.parse($0) != nil ? $0 : nil }
            let e = end.flatMap { row.value($0) }.flatMap { DBDay.parse($0) != nil ? $0 : nil }
            guard let first = s ?? e, let last = e ?? s else { return nil }
            return Span(row: row, start: min(first, last), end: max(first, last))
        }
    }

    static func number(_ text: String?) -> Double? {
        text.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }

    static func compare(_ a: String?, _ b: String?, _ property: DBProperty) -> ComparisonResult {
        switch (a, b) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (a?, b?):
            switch property.kind {
            case .number:
                let x = number(a) ?? .infinity, y = number(b) ?? .infinity
                return x == y ? .orderedSame : (x < y ? .orderedAscending : .orderedDescending)
            case .select:
                let x = property.options.firstIndex(of: a) ?? Int.max, y = property.options.firstIndex(of: b) ?? Int.max
                if x != y { return x < y ? .orderedAscending : .orderedDescending }
                return a.localizedStandardCompare(b)
            case .checkbox:
                return a == b ? .orderedSame : (a == "true" ? .orderedAscending : .orderedDescending)
            default:
                return a.localizedStandardCompare(b)
            }
        }
    }
}
