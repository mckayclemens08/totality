import Foundation
import TotalityCore

/// A members-only form on a database (step 6 mockup, Databases screens 9–13). Each response becomes a row,
/// end-to-end encrypted like the rest of the database. Anyone who can comment on the database can respond;
/// only editors make or change forms.
public struct DBForm: Codable, Equatable, Identifiable, Sendable {
    public struct Field: Codable, Equatable, Sendable, Hashable {
        public var property: UUID
        public var required: Bool

        public init(property: UUID, required: Bool) {
            self.property = property
            self.required = required
        }
    }

    public var id: UUID
    public var title: String
    /// Shown to respondents, in order.
    public var fields: [Field]
    /// Values every response gets for properties respondents don't see, by property ID.
    public var defaults: [String: String]
    public var accepting: Bool

    public static let maxForms = 10

    public init(id: UUID = UUID(), title: String, fields: [Field], defaults: [String: String] = [:], accepting: Bool = true) {
        self.id = id
        self.title = title
        self.fields = fields
        self.defaults = defaults
        self.accepting = accepting
    }

    /// The fields that still exist in the schema, in the form's order.
    public func shownFields(in schema: DBSchema) -> [(Field, DBProperty)] {
        fields.compactMap { field in schema.properties.first { $0.id == field.property }.map { (field, $0) } }
    }

    func isValid(in schema: DBSchema?) -> Bool {
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty, title.count <= DBLimits.name,
              !fields.isEmpty, fields.count <= DBLimits.properties,
              Set(fields.map(\.property)).count == fields.count,
              defaults.count <= DBLimits.properties,
              defaults.allSatisfy({ UUID(uuidString: $0.key) != nil && $0.value.count <= DBLimits.value }) else { return false }
        // Hidden defaults are for properties respondents don't fill in.
        let shown = Set(fields.map { $0.property.uuidString })
        return defaults.keys.allSatisfy { !shown.contains($0) }
    }

    /// The row a response makes: only this form's fields, plus its defaults. Nil when a required field is
    /// missing or a value doesn't fit its property.
    public func row(from values: [String: String], id: UUID, order: Double, schema: DBSchema) -> DBRow? {
        var kept: [String: String] = [:]
        for (field, property) in shownFields(in: schema) {
            let value = values[property.id.uuidString]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if value.isEmpty {
                if field.required { return nil }
                continue
            }
            guard value.count <= DBLimits.value, Self.fits(value, property) else { return nil }
            kept[property.id.uuidString] = value
        }
        for (key, value) in defaults where schema.properties.contains(where: { $0.id.uuidString == key }) {
            kept[key] = value
        }
        let row = DBRow(id: id, order: order, values: kept)
        return DatabasePost.valid(row) ? row : nil
    }

    /// Never discard a public answer just because its question was removed or hidden.
    func publicRow(_ answer: PublicFormAnswer, order: Double, schema: DBSchema) -> DBRow? {
        let shown = Set(shownFields(in: schema).map { $0.1.id })
        guard answer.answers.keys.allSatisfy(shown.contains) else { return nil }
        let values = Dictionary(uniqueKeysWithValues: answer.answers.map { ($0.key.uuidString, $0.value) })
        return row(from: values, id: answer.id, order: order, schema: schema)
    }

    /// Fields a response left out that the form requires, by name.
    public func missing(_ values: [String: String], schema: DBSchema) -> [String] {
        shownFields(in: schema).compactMap { field, property in
            let value = values[property.id.uuidString]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return field.required && value.isEmpty ? property.name : nil
        }
    }

    static func fits(_ value: String, _ property: DBProperty) -> Bool {
        switch property.kind {
        case .select: property.options.contains(value)
        case .number: Double(value) != nil
        case .checkbox: value == "true"
        case .date: DBDay.parse(value) != nil
        case .text, .person, .link: true
        }
    }
}

extension DBForm {
    /// A new form asks for the row's name and nothing else.
    static func starter(_ schema: DBSchema) -> DBForm {
        DBForm(title: String("Submit to \(schema.title)".prefix(DBLimits.name)),
               fields: schema.titleProperty.map { [Field(property: $0.id, required: true)] } ?? [])
    }

    mutating func toggleRequired(_ property: UUID) {
        guard let index = fields.firstIndex(where: { $0.property == property }) else { return }
        fields[index].required.toggle()
    }

    mutating func move(_ property: UUID, by offset: Int) {
        guard let index = fields.firstIndex(where: { $0.property == property }),
              fields.indices.contains(index + offset) else { return }
        fields.swapAt(index, index + offset)
    }

    /// The last question stays: a form with none can't be saved.
    mutating func remove(_ property: UUID) {
        guard fields.count > 1 else { return }
        fields.removeAll { $0.property == property }
    }

    /// An asked question has no filled-in value.
    mutating func add(_ property: UUID) {
        guard !fields.contains(where: { $0.property == property }) else { return }
        defaults[property.uuidString] = nil
        fields.append(Field(property: property, required: false))
    }

    /// The line under a form's name. `linkAccepting` is nil when there's no public link, or it isn't known.
    func listLine(questions: Int, linkAccepting: Bool?, answers: Int) -> String {
        if questions == 0 { return "Paused, no questions yet" }
        let count = answers == 0 ? "No answers yet" : "\(answers) answer\(answers == 1 ? "" : "s")"
        if !accepting { return "Closed · \(count)" }
        guard let linkAccepting else { return count }
        return "\(linkAccepting ? "Link on" : "Link paused") · \(count)"
    }
}
