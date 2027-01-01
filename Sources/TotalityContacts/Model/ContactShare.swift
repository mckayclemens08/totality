import Foundation

enum ContactShareField: Hashable {
    case name, phone(UUID), email(UUID), address(UUID), birthday, labels, notes
}

struct ContactShare {
    struct Row: Identifiable {
        let id: ContactShareField
        let label: String
        let value: String
        let startsSelected: Bool
    }

    let rows: [Row]
    let card: ContactCard

    init(_ card: ContactCard) {
        self.card = card.tidied()
        let name = [card.givenName, card.familyName].map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        var rows: [Row] = []
        if !name.isEmpty { rows.append(.init(id: .name, label: "Name", value: name, startsSelected: true)) }
        rows += card.phones.filter { !$0.isEmpty }.map { .init(id: .phone($0.id), label: $0.label, value: $0.value, startsSelected: true) }
        rows += card.emails.filter { !$0.isEmpty }.map { .init(id: .email($0.id), label: $0.label, value: $0.value, startsSelected: true) }
        rows += card.addresses.filter { !$0.isEmpty }.map { .init(id: .address($0.id), label: "Address", value: $0.oneLine, startsSelected: false) }
        if let date = card.birthday, date.isValid {
            let value = (date.year.map { "\($0)-" } ?? "") + String(format: "%02d-%02d", date.month, date.day)
            rows.append(.init(id: .birthday, label: "Birthday", value: value, startsSelected: false))
        }
        rows.append(.init(id: .labels, label: "Labels", value: card.labels.joined(separator: ", "), startsSelected: false))
        rows.append(.init(id: .notes, label: "Notes", value: card.notes, startsSelected: false))
        self.rows = rows
    }

    var mainRows: [Row] { rows.filter { $0.id != .name && $0.id != .labels && $0.id != .notes } }

    func switchTitle(_ row: Row) -> String {
        switch row.id {
        case .phone: card.phones.count == 1 ? "Phone" : "Phone · " + row.value
        case .email: card.emails.count == 1 ? "Email" : "Email · " + row.value
        case .address: card.addresses.count == 1 ? "Address" : "Address · " + row.value
        default: row.label
        }
    }

    var defaults: Set<ContactShareField> { Set(rows.filter(\.startsSelected).map(\.id)) }

    func text(selected: Set<ContactShareField>) -> String {
        rows.filter { selected.contains($0.id) && !$0.value.isEmpty }
            .map { $0.id == .name ? $0.value : "\($0.label): \($0.value)" }.joined(separator: "\n")
    }

    func title(selected: Set<ContactShareField>) -> String {
        if selected.contains(.name), let name = rows.first(where: { $0.id == .name }) { return name.value }
        return "Contact details"
    }

    func filename(selected: Set<ContactShareField>) -> String {
        VCard.fileName(ContactCard(givenName: title(selected: selected)))
    }

    func vCard(selected: Set<ContactShareField>) -> Data {
        let copy = ContactCard(
            givenName: selected.contains(.name) ? card.givenName : "",
            familyName: selected.contains(.name) ? card.familyName : "",
            phones: card.phones.filter { selected.contains(.phone($0.id)) },
            emails: card.emails.filter { selected.contains(.email($0.id)) },
            addresses: card.addresses.filter { selected.contains(.address($0.id)) },
            birthday: selected.contains(.birthday) ? card.birthday : nil,
            notes: selected.contains(.notes) ? card.notes : "",
            labels: selected.contains(.labels) ? card.labels : []
        )
        return Data(VCard.text(copy, options: .init(notes: true, labels: true), includeName: selected.contains(.name)).utf8)
    }
}
