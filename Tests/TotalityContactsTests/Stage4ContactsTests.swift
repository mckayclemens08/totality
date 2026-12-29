import Foundation
import Testing
@testable import TotalityContacts

@Suite("Stage 4 — People")
struct Stage4ContactsTests {

    #if DEBUG
    @MainActor @Test func peopleGroupsFollowLabelSelection() {
        let model = ContactsModel(vault: nil, device: nil, defaults: .standard)
        model.applyDebugSample()
        let groups = model.peopleGroups
        #expect(groups.favorites.map(\.givenName) == ["Dana", "Leo", "Priya"])
        #expect(Set((groups.favorites + groups.everyone).map(\.id)) == Set(model.live.map(\.id)))
        #expect(groups.everyone.allSatisfy { !$0.isFavourite })
        #expect(model.duplicatePairs.count == 1)
        model.label = "Family"
        #expect(model.peopleGroups.favorites.isEmpty)
        #expect(model.peopleGroups.everyone.map(\.givenName) == ["Leo"])
        model.label = nil
        #expect(model.peopleGroups.everyone.count == 4)
    }
    #endif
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

    @MainActor @Test func mergingTheSuggestedPairKeepsBothSetsOfDetails() async throws {
        let (model, _) = try makeModel()
        await model.load()
        let phone = ContactCard.Field(label: "Mobile", value: "801 555 0100")
        let dana = ContactCard(givenName: "Dana", phones: [phone], labels: ["Climbers"], isFavourite: true)
        let work = ContactCard(givenName: "D.", phones: [.init(label: "Work", value: "801-555-0100")],
                               emails: [.init(label: "Work", value: "dana@example.com")])
        _ = try #require(await model.save(dana, over: nil))
        _ = try #require(await model.save(work, over: nil))
        let pair = try #require(model.duplicatePairs.first)
        let merged = try #require(await model.merge(keep: pair.keep, other: pair.other))
        #expect(model.duplicatePairs.isEmpty)
        #expect(merged.emailAddresses == ["dana@example.com"])
        #expect(merged.labels.contains("Climbers"))
        #expect(model.live.count == 1)
        #expect(model.deleted.map(\.id) == [pair.other.id])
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
