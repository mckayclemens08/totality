import Foundation
import Testing
@testable import TotalityContacts

#if DEBUG
@MainActor
@Test func shareCardUsesOnlyChosenFieldsForEveryDestination() throws {
    let model = ContactsModel(vault: nil, device: nil)
    model.applyDebugSample()
    let leo = try #require(model.cards.first { $0.username == "leo_marsh" })
    let sheetCopy = ShareCardSheet.sharingCopy(leo)
    let allFields = Set(sheetCopy.rows.map(\.id))
    #expect(!leo.notes.isEmpty && sheetCopy.card.notes.isEmpty)
    #expect(!sheetCopy.text(selected: allFields).contains(leo.notes))
    #expect(VCard.parse(sheetCopy.vCard(selected: allFields)).first?.notes == "")
    #expect(sheetCopy.mainRows.map { sheetCopy.defaults.contains($0.id) } == [true, true, false, false])
    let share = ContactShare(leo)
    #expect(share.mainRows.map { share.switchTitle($0) } == ["Phone", "Email", "Address", "Birthday"])
    let defaults = share.defaults
    #expect(share.mainRows.map { defaults.contains($0.id) } == [true, true, false, false])
    let draft = share.text(selected: defaults)
    #expect(draft.contains("leo@example.com") && !draft.contains("418 E") && !draft.contains(leo.notes))
    let vcard = try #require(VCard.parse(share.vCard(selected: defaults)).first)
    #expect(vcard.emails.count == 1 && vcard.phones.count == 1)
    #expect(vcard.addresses.isEmpty && vcard.birthday == nil && vcard.notes.isEmpty)
    let selected = Set(share.mainRows.suffix(2).map(\.id))
    let address = try #require(VCard.parse(share.vCard(selected: selected.union([.name]))).first)
    #expect(address.addresses.first?.street == leo.addresses.first?.street && address.birthday == leo.birthday)
    #expect(address.emails.isEmpty && address.phones.isEmpty && address.notes.isEmpty)
    #expect(share.text(selected: selected).contains("418 E"))
    #expect(!share.text(selected: selected).contains("leo@example.com"))
}
#endif
