#if DEBUG
import Foundation

extension ContactsModel {
    /// Seeds the approved mockup's sample People screen (birthday, duplicate banner, labels, Favorites, Everyone) in memory only.
    public func applyDebugSample() {
        let cal = calendar
        homeSampleDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 41))
        let sunday = cal.date(byAdding: .day, value: 2, to: now) ?? now
        let comps = cal.dateComponents([.month, .day], from: sunday)
        let bday = ContactCard.Birthday(month: comps.month ?? 12, day: comps.day ?? 27, year: 1995)
        cards = [
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001201")!,
                givenName: "Leo", familyName: "Marsh",
                phones: [.init(label: "Mobile", value: "801 555 0142")],
                emails: [.init(label: "Home", value: "leo@example.com")],
                addresses: [.init(street: "418 E 900 S", city: "Salt Lake City")],
                birthday: bday,
                notes: "Has the roof box. Allergic to walnuts.",
                labels: ["Climbers", "Family"],
                isFavourite: true, favouriteOrder: 0, username: "leo_marsh"
            ),
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001202")!,
                givenName: "Dana", familyName: "Whitfield",
                phones: [.init(label: "Mobile", value: "801 555 0120")],
                labels: ["Climbers"],
                isFavourite: true, favouriteOrder: 1
            ),
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001204")!,
                givenName: "Dana", familyName: "Whitfield",
                phones: [.init(label: "Work", value: "801 555 0120")],
                labels: ["Climbers"]
            ),
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001205")!,
                givenName: "Priya", familyName: "Nair",
                labels: ["Work"],
                isFavourite: true, favouriteOrder: 2
            ),
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001206")!,
                givenName: "Ana", familyName: "Reyes",
                username: "ana_reyes"
            ),
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001207")!,
                givenName: "Dr.", familyName: "Lee",
                company: "Dentist"
            ),
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001203")!,
                givenName: "Sam", familyName: "Okafor",
                labels: ["Climbers"]
            ),
        ]
        phase = .ready
    }
}
#endif
