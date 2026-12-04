import Foundation
import Testing
@testable import TotalityContacts

@Suite struct ContactSectionTests {
    @Test func groupsUnderFamilyNameLetters() {
        let cards = [ContactCard(givenName: "Elena", familyName: "Alvarez"), ContactCard(nickname: "Aunt Rachel"),
                     ContactCard(givenName: "Carter", familyName: "Nielson"), ContactCard(givenName: "Sam", familyName: "Okafor")]
        let sections = ContactsModel.sections(cards)
        #expect(sections.map(\.letter) == ["A", "N", "O"])
        #expect(sections[0].cards.count == 2)
    }

    @Test func nonLettersGoLastUnderHash() {
        let cards = [ContactCard(nickname: "911"), ContactCard(givenName: "Dad"), ContactCard(nickname: "élan")]
        #expect(ContactsModel.sections(cards).map(\.letter) == ["D", "E", "#"])
    }

    @Test func emptyListHasNoSections() {
        #expect(ContactsModel.sections([]).isEmpty)
    }
}
