import Foundation
import TotalityCore

/// A group database (step 6 mockup, Databases screens 1–8): typed properties, rows and saved views, kept as
/// end-to-end encrypted posts in its own doc room. Every value is a string, read by its property's kind.
public struct DBProperty: Codable, Equatable, Identifiable, Sendable, Hashable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case text, number, select, date, person, link, checkbox

        public var name: String {
            switch self {
            case .text: "Text"
            case .number: "Number"
            case .select: "Select"
            case .date: "Date"
            case .person: "Person"
            case .link: "Link"
            case .checkbox: "Checkbox"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    /// A select's choices, in order.
    public var options: [String]

    /// "Planned, In progress, Done" → its choices: trimmed, no blanks or repeats, within the limits.
    public static func options(_ text: String) -> [String] {
        var seen = Set<String>()
        return Array(text.split(separator: ",")
            .map { String($0.trimmingCharacters(in: .whitespaces).prefix(DBLimits.name)) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(DBLimits.options))
    }

    public init(id: UUID = UUID(), name: String, kind: Kind, options: [String] = []) {
        self.id = id
        self.name = name
        self.kind = kind
        self.options = options
    }
}

public struct DBRow: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var order: Double
    /// Values by property ID (its uuidString). Dates are "yyyy-MM-dd", checkboxes "true", people a handle.
    public var values: [String: String]

    public init(id: UUID = UUID(), order: Double, values: [String: String] = [:]) {
        self.id = id
        self.order = order
        self.values = values
    }

    public func value(_ property: DBProperty) -> String? {
        guard let value = values[property.id.uuidString], !value.isEmpty else { return nil }
        return value
    }
}

public struct DBFilter: Codable, Equatable, Identifiable, Sendable {
    public enum Op: String, Codable, CaseIterable, Sendable {
        case `is`, isNot, contains, isEmpty, isNotEmpty, onOrBefore, onOrAfter, greaterThan, lessThan, isChecked, isNotChecked

        public var name: String {
            switch self {
            case .is: "Is"
            case .isNot: "Is not"
            case .contains: "Contains"
            case .isEmpty: "Is empty"
            case .isNotEmpty: "Is not empty"
            case .onOrBefore: "On or before"
            case .onOrAfter: "On or after"
            case .greaterThan: "More than"
            case .lessThan: "Less than"
            case .isChecked: "Is checked"
            case .isNotChecked: "Is not checked"
            }
        }

        public var needsValue: Bool { ![.isEmpty, .isNotEmpty, .isChecked, .isNotChecked].contains(self) }

        public static func choices(for kind: DBProperty.Kind) -> [Op] {
            switch kind {
            case .text, .link: [.is, .isNot, .contains, .isEmpty, .isNotEmpty]
            case .select, .person: [.is, .isNot, .isEmpty, .isNotEmpty]
            case .number: [.is, .greaterThan, .lessThan, .isEmpty, .isNotEmpty]
            case .date: [.is, .onOrBefore, .onOrAfter, .isEmpty, .isNotEmpty]
            case .checkbox: [.isChecked, .isNotChecked]
            }
        }
    }

    public var id: UUID
    public var property: UUID
    public var op: Op
    public var value: String

    public init(id: UUID = UUID(), property: UUID, op: Op, value: String = "") {
        self.id = id
        self.property = property
        self.op = op
        self.value = value
    }
}

public struct DBSort: Codable, Equatable, Sendable {
    public var property: UUID
    public var ascending: Bool

    public init(property: UUID, ascending: Bool = true) {
        self.property = property
        self.ascending = ascending
    }
}

public struct DBView: Codable, Equatable, Identifiable, Sendable {
    public enum Layout: String, Codable, CaseIterable, Sendable {
        case table, board, gallery, calendar, timeline

        /// A layout from a newer version opens as a gallery rather than losing the view it's in.
        public init(from decoder: Decoder) throws {
            self = Layout(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .gallery
        }

        public var name: String {
            switch self {
            case .table: "Table"
            case .board: "Board"
            case .gallery: "Gallery"
            case .calendar: "Calendar"
            case .timeline: "Timeline"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var layout: Layout
    public var filters: [DBFilter]
    public var matchAll: Bool
    public var sort: DBSort?
    public var groupBy: UUID?
    public var hideEmptyGroups: Bool
    /// Calendar places a row on this date; Timeline ends its bar here.
    public var dateProperty: UUID?
    /// Timeline starts its bar here; without it, a bar is one day.
    public var startProperty: UUID?
    /// Set on an editors' view that was once in the database's own room, where everyone in it received it. The
    /// app never says one of these was only for editors.
    public var wasForEveryone: Bool?

    public init(
        id: UUID = UUID(), name: String, layout: Layout = .gallery, filters: [DBFilter] = [], matchAll: Bool = true,
        sort: DBSort? = nil, groupBy: UUID? = nil, hideEmptyGroups: Bool = false,
        dateProperty: UUID? = nil, startProperty: UUID? = nil
    ) {
        self.id = id
        self.name = name
        self.layout = layout
        self.filters = filters
        self.matchAll = matchAll
        self.sort = sort
        self.groupBy = groupBy
        self.hideEmptyGroups = hideEmptyGroups
        self.dateProperty = dateProperty
        self.startProperty = startProperty
    }

    /// "2 filters · Due first · By owner", for Save view.
    public func summary(_ properties: [DBProperty]) -> String {
        let name = { (id: UUID?) in properties.first { $0.id == id }?.name }
        var parts: [String] = []
        if !filters.isEmpty { parts.append(filters.count == 1 ? "1 filter" : "\(filters.count) filters") }
        if let sort, let sortName = name(sort.property) { parts.append("\(sortName) \(sort.ascending ? "first" : "last")") }
        if let group = name(groupBy) { parts.append("By \(group.lowercased())") }
        return parts.isEmpty ? "All rows" : parts.joined(separator: " · ")
    }
}

/// The database's structure: its title, properties and shared views.
public struct DBSchema: Codable, Equatable, Sendable {
    public var title: String
    public var properties: [DBProperty]
    public var views: [DBView]

    public init(title: String, properties: [DBProperty], views: [DBView]) {
        self.title = title
        self.properties = properties
        self.views = views
    }

    /// The first text property names each row.
    public var titleProperty: DBProperty? { properties.first { $0.kind == .text } }

    /// A new tracker: Title, Status, Start, Due and Owner, with a gallery view.
    public static func starter(title: String) -> DBSchema {
        let name = DBProperty(name: "Title", kind: .text)
        let status = DBProperty(name: "Status", kind: .select, options: ["Planned", "In progress", "Done"])
        let start = DBProperty(name: "Start", kind: .date)
        let due = DBProperty(name: "Due", kind: .date)
        let owner = DBProperty(name: "Owner", kind: .person)
        let view = DBView(name: "All rows", sort: DBSort(property: due.id), dateProperty: due.id, startProperty: start.id)
        return DBSchema(title: title, properties: [name, status, start, due, owner], views: [view])
    }
}

public enum DBLimits {
    public static let properties = 40
    public static let options = 50
    public static let views = 30
    public static let rows = 2000
    public static let name = 120
    public static let value = 2000
    /// All of one row's text together, so a row always fits in one post.
    public static let rowText = 12_000
    public static let filters = 10
}

// MARK: - Days

/// A calendar day, "yyyy-MM-dd", read in the person's own calendar with no time zone shift.
public enum DBDay {
    public static func parse(_ text: String?) -> DateComponents? {
        guard let text, text.count == 10 else { return nil }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return DateComponents(year: parts[0], month: parts[1], day: parts[2])
    }

    public static func date(_ text: String?, in calendar: Calendar = .current) -> Date? {
        parse(text).flatMap { calendar.date(from: $0) }
    }

    public static func text(_ date: Date, in calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 1, c.day ?? 1)
    }

    /// "Dec 16", or "Dec 16, 2027" outside this year.
    public static func short(_ text: String?, now: Date = Date(), in calendar: Calendar = .current) -> String? {
        guard let date = date(text, in: calendar) else { return nil }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return sameYear ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
