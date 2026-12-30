import Foundation
import Testing
import TotalityCore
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

    @Test("GAP-31 the chosen number is kept in the sealed card and nowhere else")
    @MainActor
    func preferredPhoneRemembered() async throws {
        let suite = "stage4-ppl-phone-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryBlobStore(), key = try ContentRootKey.generate()
        let model = ContactsModel(vault: ContactVault(store: store, rootKey: key), device: nil, defaults: defaults)
        await model.load()
        let card = try #require(await model.save(ContactCard(givenName: "Leo", familyName: "Marsh", phones: [
            .init(label: "Mobile", value: "801 555 0100"),
            .init(label: "Work", value: "801 555 0199"),
        ]), over: nil))
        #expect(model.preferredPhone(for: card) == "801 555 0100")
        await model.rememberPhone("801 555 0199", for: card)

        let relaunched = ContactsModel(vault: ContactVault(store: store, rootKey: key), device: nil, defaults: defaults)
        await relaunched.load()
        var kept = try #require(relaunched.live.first)
        #expect(relaunched.preferredPhone(for: kept) == "801 555 0199")
        let written = defaults.persistentDomain(forName: suite) ?? [:]
        #expect(!written.contains { $0.key.contains(card.id.uuidString) || "\($0.value)".contains("0199") })
        // Taking the number off the card takes the choice too.
        let before = kept
        kept.phones.removeLast()
        kept = try #require(await relaunched.save(kept, over: before))
        #expect(kept.preferredPhone == nil && relaunched.preferredPhone(for: kept) == "801 555 0100")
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

extension Stage4ContactsTests {
    private func file(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).vcf")
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Item 15: what's in the file shows first, and nothing in it is lost.
    @MainActor @Test func aContactFileIsShownBeforeAnythingIsAdded() async throws {
        let (model, _) = try makeModel()
        await model.load()
        let sam = ContactCard(
            givenName: "Sam; J", familyName: "Okafor\\Lee", company: "Wasatch Press, Inc",
            phones: [.init(label: "Mobile", value: "801-555-0188")],
            addresses: [.init(label: "Work", street: "12 Mill St; Unit 4\nBack door", city: "Provo", region: "UT", postcode: "84604", country: "USA")],
            birthday: .init(month: 5, day: 3, year: 1990), notes: "Keys\nare with Dana"
        )
        let ana = "BEGIN:VCARD\r\nVERSION:3.0\r\nN:Ruiz;Ana;;;\r\nFN:Ana Ruiz\r\nitem1.ADR;type=HOME:;;9 Oak Ave;Moab;UT;84532;\r\nBDAY;X-APPLE-OMIT-YEAR=1604:1604-11-20\r\nEND:VCARD\r\n"
        let url = try file(VCard.text(sam, options: .init(notes: true)) + ana)
        defer { try? FileManager.default.removeItem(at: url) }
        model.readFile(url)
        #expect(model.live.isEmpty)
        try #require(model.fileCards.count == 2)
        #expect(model.fileCards[0].fileLines.contains { $0.contains("12 Mill St; Unit 4") })
        #expect(model.fileCards[0].fileLines.contains { $0.hasPrefix("Birthday") && $0.contains("1990") })

        model.dropFileCards()
        #expect(model.live.isEmpty && model.fileCards.isEmpty)

        model.readFile(url)
        await model.addFileCards(Set(model.fileCards.map(\.id)))
        #expect(model.fileCards.isEmpty)
        let saved = try #require(model.live.first { $0.company == "Wasatch Press, Inc" })
        #expect(saved.givenName == "Sam; J" && saved.familyName == "Okafor\\Lee")
        #expect(saved.addresses.first?.street == "12 Mill St; Unit 4\nBack door")
        #expect(saved.addresses.first?.oneLine == sam.addresses[0].oneLine && saved.addresses.first?.label == "Work")
        #expect(saved.birthday == sam.birthday && saved.notes == sam.notes)
        let other = try #require(model.live.first { $0.givenName == "Ana" })
        #expect(other.addresses.first?.city == "Moab" && other.birthday == .init(month: 11, day: 20))
    }

    @Test func birthdaysAreReadInEveryUsualForm() {
        func read(_ value: String) -> ContactCard.Birthday? { VCard.parse(Data("BEGIN:VCARD\nFN:Leo\nBDAY:\(value)\nEND:VCARD\n".utf8)).first?.birthday }
        for value in ["1990-05-03", "19900503", "1990-05-03T00:00:00Z"] { #expect(read(value) == .init(month: 5, day: 3, year: 1990)) }
        for value in ["--05-03", "--0503"] { #expect(read(value) == .init(month: 5, day: 3)) }
        for value in ["May 3", "1990", "1990-15-03"] { #expect(read(value) == nil) }
    }

    @MainActor @Test func deletingOffersUndoForAMomentAndPutsTheFavoriteBack() async throws {
        let (model, _) = try makeModel()
        await model.load()
        let leo = try #require(await model.save(ContactCard(givenName: "Leo", isFavourite: true), over: nil))
        await model.delete(leo)
        #expect(model.live.isEmpty && model.justDeleted?.card.id == leo.id)
        // One message about it, not two.
        #expect(model.notice == nil)
        await model.undoDelete()
        #expect(model.justDeleted == nil && model.live.first?.isFavourite == true)
        await model.delete(try #require(model.live.first))
        for _ in 0..<100 where model.justDeleted != nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(model.justDeleted == nil && model.live.isEmpty && model.deleted.count == 1)
    }
}
