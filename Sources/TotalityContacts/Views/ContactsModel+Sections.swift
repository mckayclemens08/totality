import Foundation

/// The list split under letters, as on the canvas: A, C, D… in the order the cards already have.
public struct ContactSection: Identifiable, Sendable, Equatable {
    public let letter: String
    public let cards: [ContactCard]
    public var id: String { letter }
}

extension ContactsModel {
    public var sections: [ContactSection] { Self.sections(shown) }

    /// Groups cards by the first letter of their sort key. Anything not a letter goes under "#", last.
    public nonisolated static func sections(_ cards: [ContactCard]) -> [ContactSection] {
        var order: [String] = []
        var grouped: [String: [ContactCard]] = [:]
        for card in cards {
            let letter = Self.letter(card.sortKey)
            if grouped[letter] == nil { order.append(letter) }
            grouped[letter, default: []].append(card)
        }
        if let hash = order.firstIndex(of: "#") { order.append(order.remove(at: hash)) }
        return order.map { ContactSection(letter: $0, cards: grouped[$0] ?? []) }
    }

    nonisolated static func letter(_ key: String) -> String {
        guard let first = key.trimmingCharacters(in: .whitespaces).first, first.isLetter else { return "#" }
        return String(first).uppercased()
    }
}
