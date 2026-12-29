import Foundation
import Testing
@testable import TotalityContacts

@Suite("Stage 4 — People")
struct Stage4ContactsTests {
    @Test("PPL-07 detects likely duplicate cards by shared phone, email, or name")
    @MainActor
    func duplicateDetection() {
        let suite = "stage4-ppl-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ContactsModel(vault: nil, device: nil, defaults: defaults)

        let dana1 = ContactCard(givenName: "Dana", familyName: "Whitfield", phones: [.init(label: "Mobile", value: "801-555-0142")])
        let dana2 = ContactCard(givenName: "D.", familyName: "Whitfield", phones: [.init(label: "Work", value: "(801) 555-0142")])
        let leo = ContactCard(givenName: "Leo", familyName: "Marsh", emails: [.init(label: "Home", value: "leo@example.com")])
        model.cards = [dana1, dana2, leo]

        let pairs = model.duplicatePairs
        #expect(pairs.count == 1)
        #expect(Set([pairs[0].keep.id, pairs[0].other.id]) == Set([dana1.id, dana2.id]))
    }

    @Test("GAP-31 remembers chosen phone number per contact")
    @MainActor
    func preferredPhoneRemembered() {
        let suite = "stage4-ppl-phone-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ContactsModel(vault: nil, device: nil, defaults: defaults)

        let card = ContactCard(
            givenName: "Leo",
            familyName: "Marsh",
            phones: [
                .init(label: "Mobile", value: "801 555 0100"),
                .init(label: "Work", value: "801 555 0199"),
            ]
        )
        #expect(model.preferredPhone(for: card) == "801 555 0100")
        model.rememberPhone("801 555 0199", for: card)
        #expect(model.preferredPhone(for: card) == "801 555 0199")
    }

    @Test("IOS-07 vCard export round-trips cleanly through VCard.parse")
    func vCardParseRoundTrip() {
        let original = ContactCard(
            givenName: "Sam",
            familyName: "Okafor",
            company: "Wasatch Press",
            phones: [.init(label: "Mobile", value: "801-555-0188")],
            emails: [.init(label: "Work", value: "sam@example.com")]
        )
        let data = Data(VCard.text(original).utf8)
        let parsed = VCard.parse(data)
        #expect(parsed.count == 1)
        #expect(parsed[0].name == "Sam Okafor")
        #expect(parsed[0].company == "Wasatch Press")
        #expect(parsed[0].phones.first?.value == "801-555-0188")
        #expect(parsed[0].emails.first?.value == "sam@example.com")
    }
}

extension Stage4ContactsTests {
    @MainActor @Test func manualCheckTracksTwoWaySync() throws {
        let suite = "sync-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ContactsModel(vault: nil, device: nil, defaults: defaults)
        #expect(model.offersManualCheck)
        model.twoWaySync = true
        #expect(!model.offersManualCheck)
        model.twoWaySync = false
        #expect(model.offersManualCheck)
    }
}
