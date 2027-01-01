import Foundation
import Testing
@testable import TotalityContacts

@Suite("The one Name box")
struct ContactNameFieldTests {
    private func card(_ given: String, _ family: String) -> ContactCard {
        ContactCard(givenName: given, familyName: family, createdAt: Date())
    }

    @Test func aTwoWordFirstNameGetsBothBoxesAndIsNeverResplit() {
        var saved = card("Mary Ann", "Jones")
        #expect(!saved.fitsOneNameField)
        // The box reporting what it shows, as on focus, changes nothing.
        let told1 = saved.setFullName("Mary Ann Jones", over: card("Mary Ann", "Jones"))
        #expect(told1)
        #expect(saved.givenName == "Mary Ann" && saved.familyName == "Jones")
        #expect(card("Mary", "Jones").fitsOneNameField)
        #expect(card("Mary", "Van Dyke").fitsOneNameField)
    }

    @Test func anEditKeepsTheSplitWhileTheTextStillFitsIt() {
        let original = card("Mary", "Jones")
        var edited = original
        let told2 = edited.setFullName("Mary Ann Jones", over: original)
        #expect(told2)
        #expect(edited.givenName == "Mary Ann" && edited.familyName == "Jones")
        let told3 = edited.setFullName("Mary Jone", over: original)
        #expect(told3)
        #expect(edited.givenName == "Mary" && edited.familyName == "Jone")
        let told4 = edited.setFullName("Mary Jones", over: original)
        #expect(told4)
        #expect(edited == original)
    }

    @Test func textThatCannotBeToldAsksForBothBoxes() {
        var edited = card("Mary", "Jones")
        let told5 = edited.setFullName("Anna Lee Smith", over: card("Mary", "Jones"))
        #expect(!told5)
    }
}
