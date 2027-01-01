import Foundation
import Testing
import SwiftUI
import TotalityUI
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

    @Test func peopleRowRoutesSwipesAndHoldToTheirActions() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "Sources/TotalityContacts/Views/ContactsHomeView.swift"), encoding: .utf8)
        let hold = try #require(source.range(of: ".contextMenu { rowMenu(card) }"))
        let leading = try #require(source[hold.upperBound...].range(of: ".swipeActions(edge: .leading"))
        let trailing = try #require(source[leading.upperBound...].range(of: ".swipeActions(edge: .trailing"))
        let menu = try #require(source[trailing.upperBound...].range(of: "private func rowMenu("))
        let right = source[leading.upperBound..<trailing.lowerBound]
        let left = source[trailing.upperBound..<menu.lowerBound]
        #expect(right.contains("model.onMessage") && right.contains("message(handle)"))
        #expect(left.contains("await model.delete(current)"))
        #expect(!right.contains("toggleFavourite") && !left.contains("toggleFavourite"))
        #expect(source[menu.upperBound...].prefix(800).contains("await model.toggleFavourite(card)"))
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

    @MainActor @Test func aSecondDeletionKeepsTheFirstOnesUndo() async throws {
        let (model, _) = try makeModel()
        await model.load()
        let leo = try #require(await model.save(ContactCard(givenName: "Leo"), over: nil))
        let mia = try #require(await model.save(ContactCard(givenName: "Mia"), over: nil))
        await model.delete(leo)
        await model.delete(mia)
        #expect(model.live.isEmpty)
        await model.undoDelete()
        #expect(model.live.count == 2)
    }
}

extension Stage4ContactsTests {
    #if DEBUG
    @MainActor @Test func peopleSampleOpensTheDisplayedPersonAndEditorOnce() throws {
        for page in ["person", "edit"] {
            let (model, _) = try makeModel()
            model.applyPeopleFixture(state: "sample", page: page)
            let leo = try #require(model.listGroups.favorites.first { $0.givenName == "Leo" })
            #expect(model.listGroups.everyone.map(\.shownName) == ["Ana Reyes", "Dr. Lee", "Sam Okafor"])
            #expect(model.duplicatePairs.first?.keep.name == "Dana Whitfield")
            #expect(model.takePeoplePage() == (page == "person" ? .person(leo) : .edit(leo)))
            model.applyPeopleFixture(state: "sample", page: page)
            #expect(model.takePeoplePage() == nil)
            #expect(leo.handle == "@leo_marsh")
            #expect(leo.notes == "Has the roof box. Allergic to walnuts.")
            #expect(leo.birthday == .init(month: 12, day: 27, year: 1995))
            let view = ContactCardView(model: model, id: leo.id) {}
            let rows = view.fieldRows(leo)
            #expect(rows.map(\.key) == ["Mobile", "Home", "Home", "Birthday"])
            #expect(Array(rows.map(\.value).prefix(3)) == ["801 555 0142", "leo@example.com", "418 E 900 S, Salt Lake City"])
            #expect(model.history(for: leo).compactMap(\.duration) == [2460])
            #expect(ContactSearch.filter(model.live, query: "555014 walnuts").map(\.id) == [leo.id])
            #expect(model.upcoming.first?.card.id == leo.id)
            let next = try #require(model.upcoming.first)
            #expect(model.birthdayLine(next).hasSuffix("he’s 31"))
        }
    }

    @MainActor @Test func peopleSettingsIsConsumedOnceAndLeavesSyncAlone() throws {
        let (model, _) = try makeModel()
        model.applyPeopleFixture(state: "sample", page: "settings")
        #expect(model.takeSettingsPage())
        model.applyPeopleFixture(state: "sample", page: "settings")
        #expect(!model.takeSettingsPage())
        #expect(model.settingsSync && model.canConfigureSync && !model.offersManualCheck)
        model.settingsSync = false
        #expect(model.offersManualCheck)
        model.settingsSync = true
        #expect(!model.twoWaySync)
    }

    @MainActor @Test func peopleLaunchStatesStayIsolatedOnLoadAndRetry() async throws {
        for state in ["empty", "loading", "failed", "offline"] {
            let (model, vault) = try makeModel()
            let privateCard = sam()
            try await vault.save(privateCard)
            model.applyPeopleFixture(state: state, page: nil)
            #expect(model.refreshFailed == (state == "failed"))
            let saved = model.live
            await model.load()
            #expect(model.phase == (state == "loading" ? .loading : .ready))
            #expect(model.live == saved)
            #expect(model.live.isEmpty == (state == "empty" || state == "loading"))
            #expect(!model.refreshFailed)
            #expect(model.card(privateCard.id) == nil)
            #expect(try await vault.everything().cards == [privateCard])
        }
    }
    #endif

    @MainActor @Test func personActionsCloseAndOpenOnlyTheChosenDestination() throws {
        let (model, _) = try makeModel()
        let card = sam()
        var events: [String] = []
        model.onMessage = { events.append("message " + $0) }
        model.onProfile = { events.append("profile " + $0) }
        model.onMail = { events.append("mail " + $0.joined()) }
        let view = ContactCardView(model: model, id: card.id) { events.append("close") }
        let handle = try #require(card.username)
        let addresses = ContactCardView.mailAddresses(card)
        let totality = try #require(card.totalityAddress)
        #expect(addresses == [totality] + card.emailAddresses)
        view.openMessage(handle)
        view.openProfile(handle)
        view.sendMail(to: addresses[1])
        #expect(events == ["close", "message samokafor", "close", "profile samokafor", "close", "mail sam.okafor@gmail.com"])
    }

    @MainActor @Test func sameNameNeverAttachesAnUnrelatedCall() async throws {
        let (model, _) = try makeModel()
        let card = sam()
        model.roomsForUsername = { $0 == card.username ? ["linked"] : [] }
        for room in ["linked", "other"] {
            _ = await model.record(CallRecord(id: UUID(), room: room, name: card.name, direction: .incoming,
                                              startedAt: friday, duration: 120))
        }
        #expect(model.history(for: card).map(\.room) == ["linked"])
        var unlinked = card
        unlinked.username = nil
        #expect(model.history(for: unlinked).isEmpty)
    }

    @MainActor @Test func manualEntryRequiresAChoiceForAnExistingNumber() async throws {
        let (model, vault) = try makeModel()
        let existing = sam()
        try await vault.save(existing)
        await model.load()
        let namesake = ContactIdentity(ContactCard(givenName: "SAM", familyName: "Okafor"))
        #expect(!namesake.matches(existing))
        #expect(try await model.possibleMatches(namesake).map(\.id) == [existing.id])
        var draft = ContactCard(phones: [.init(label: "Work", value: "801 555 0142")])
        draft.fullNameInput = "Sam O"
        let matches = try await model.possibleMatches(ContactIdentity(draft))
        #expect(matches.map(\.id) == [existing.id])
        do {
            _ = try await model.saveSuggested(draft, acknowledged: [])
            Issue.record("A matching number saved without Create separate")
        } catch ContactVaultError.possibleDuplicates {}
        #expect(model.live.count == 1)
        let separate = try await model.saveSuggested(draft, acknowledged: [existing.id])
        #expect(try await vault.card(separate.id).fullNameInput == "Sam O")
        #expect(model.live.count == 2)
    }

    @MainActor @Test func compactEditPreservesOtherFieldsAndDoesNotLinkUntilSave() async throws {
        let (model, vault) = try makeModel()
        var original = sam()
        original.username = nil
        original.addresses = [.init(street: "418 E 900 S", city: "Salt Lake City")]
        try await vault.save(original)
        await model.load()
        guard case .linked(var draft) = await model.linkedDraft(original, to: "@SamOkafor") else {
            Issue.record("Unable to select username")
            return
        }
        draft.fullNameInput = "Samuel Okafor"
        draft.phones[0].value = "801 555 0155"
        #expect(try await vault.card(original.id) == original)
        let saved = try #require(await model.save(draft, over: original))
        #expect(saved.fullNameInput == "Samuel Okafor")
        #expect(saved.handle == "@samokafor")
        #expect(saved.addresses == original.addresses && saved.emails == original.emails)
        #expect(saved.notes == original.notes && saved.labels == original.labels)
        #expect(saved.birthday == original.birthday)
        await model.unlink(saved)
        #expect(try await vault.card(original.id).username == nil)
    }
}

extension Stage4ContactsTests {
    @MainActor @Test func holdCallOffersThreeNumbersAndKeepsTheChoice() async throws {
        let (model, _) = try makeModel()
        var contact = sam()
        contact.phones += [.init(label: "Home", value: "+1 801 555 0133"), .init(label: "Work", value: "801 555 0101")]
        let saved = try #require(await model.save(contact, over: nil))
        let view = ContactCardView(model: model, id: saved.id) {}
        let numbers = view.callChoices(saved)
        #expect(numbers == ["(801) 555-0142", "+1 801 555 0133", "801 555 0101"])
        let number = try #require(numbers.last)
        await model.rememberPhone(number, for: saved)
        await model.load()
        let reopened = try #require(model.card(saved.id))
        #expect(model.preferredPhone(for: reopened) == number)
        #expect(ContactCardView.phoneURL("tel", number)?.absoluteString == "tel:8015550101")
        #expect(ContactCardView.phoneURL("sms", "+1 (801) 555-0133")?.absoluteString == "sms:+18015550133")
    }

    @MainActor @Test func settingsAccessThenChosenImportAndQuietSync() async throws {
        let device = FakeDevice([momOnPhone, elenaOnPhone], access: .notAsked)
        let (model, _) = try makeModel(device: device)
        await model.load()
        #expect(model.canOfferImport && !model.canConfigureSync)
        #expect(await model.askForDeviceAccess() == .full)
        #expect(model.canConfigureSync)
        let offered = await model.notYetCopied()
        #expect(offered.count == 2)
        await model.copy(offered.filter { $0.id == elenaOnPhone.id })
        #expect(model.live.map(\.origin?.deviceID) == [elenaOnPhone.id])
        var changed = elenaOnPhone
        changed.company = "Field station"
        device.change(changed)
        model.settingsSync = true
        #expect(model.twoWaySync && !model.offersManualCheck)
        await model.syncWithDevice()
        #expect(model.live.first?.company == "Field station")
        model.settingsSync = false
        #expect(model.offersManualCheck)
    }
}

#if DEBUG
extension Stage4ContactsTests {
    @MainActor @Test func peopleReserveNavigationHeightWithoutSelectingHome() throws {
        let (model, _) = try makeModel()
        model.applyPeopleFixture(state: "sample", page: nil)
        let sam = try #require(model.listGroups.everyone.last)
        let row = ContactRow(card: sam, summary: ("Climbers", false)).frame(width: 360)
        // People has no path of its own now: the shared rule lights nothing, and the shared bar is an inset.
        #expect(MainNavTab.lit(in: .contacts) == nil)
        let bar = MainNavBar(current: MainNavTab.lit(in: .contacts), onHome: {}, onSearch: {})
        let screen = row.safeAreaInset(edge: .bottom, spacing: 0) { bar }
        let rendered = try #require(ImageRenderer(content: screen).cgImage)
        let person = try #require(ImageRenderer(content: row).cgImage)
        let navigation = try #require(ImageRenderer(content: bar).cgImage)
        #expect(rendered.height >= person.height + navigation.height - 1)
    }

    @MainActor @Test func peopleAccessibilityBannersGrowForAllTheirText() throws {
        let (model, _) = try makeModel()
        model.applyPeopleFixture(state: "sample", page: nil)
        let next = try #require(model.upcoming.first)
        let duplicate = try #require(model.duplicatePairs.first)
        @MainActor func height(_ view: some View) throws -> Int {
            let renderer = ImageRenderer(content: view.frame(width: 340)
                .lineLimit(1).dynamicTypeSize(.accessibility5))
            return try #require(renderer.cgImage).height
        }
        let birthday = BirthdayBanner(upcoming: next, detail: model.birthdayLine(next))
        let short = BirthdayBanner(upcoming: next, detail: "Sun")
        let fullHeight = try height(birthday)
        let shortHeight = try height(short)
        #expect(fullHeight >= shortHeight)
        let multiline = BirthdayBanner(upcoming: next, detail: "Sunday,\nhe’s 31")
        let multilineHeight = try height(multiline)
        #expect(multilineHeight > shortHeight)
        let notice = DuplicateBanner(name: duplicate.keep.shownName, merge: {})
        let noticeHeight = try height(notice)
        let buttonHeight = try height(HeaderPill("Merge", action: {}))
        let textHeight = try height(Text("\(duplicate.keep.shownName) is here twice")
            .font(Typeface.callout.weight(.semibold)).lineLimit(nil).fixedSize(horizontal: false, vertical: true))
        #expect(noticeHeight >= buttonHeight + textHeight)
    }

    @MainActor @Test func peopleSettingsStaysOnHomeWhileContactsLoad() throws {
        let (model, _) = try makeModel()
        var presentations = 0
        @MainActor func route(_ page: String, _ contacts: ContactsModel?) -> Bool {
            ContactsModel.routeSampleSettings(page: page, model: contacts) { presentations += 1 }
        }
        #expect(!route("person", nil))
        #expect(!route("edit", nil))
        #expect(route("settings", nil))
        #expect(presentations == 0)
        model.applyPeopleFixture(state: "sample", page: "settings")
        #expect(route("settings", model))
        #expect(route("settings", model))
        #expect(presentations == 1)
        #expect(model.takePeoplePage() == nil)
    }

    @MainActor @Test func peopleSettingsSwitchHasContrastingThumb() throws {
        let (model, _) = try makeModel()
        model.applyPeopleFixture(state: "sample", page: "settings")
        let sheet = ContactsSettingsSheet(model: model, onImport: {}, onDone: {})
        let renderer = ImageRenderer(content: sheet.syncToggle.frame(width: 360)
            .background(Theme.current.bg.color))
        let image = try #require(renderer.cgImage)
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let end = (image.height / 2 + 1) * image.width
        // Sample the track and the center of the on thumb, away from antialiased edges.
        #expect(abs(Int(pixels[end - 40]) - Int(pixels[end - 15])) > 120)
    }
}
#endif
