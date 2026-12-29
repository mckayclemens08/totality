#if DEBUG
import Foundation

extension ContactsModel {
    /// Seeds the approved mockup's sample People stack (`LM`, `DW`, `SO`, Leo's birthday Sunday) in memory only.
    public func applyDebugSample() {
        let cal = calendar
        homeSampleDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 41))
        let sunday = cal.date(byAdding: .day, value: 2, to: now) ?? now
        let comps = cal.dateComponents([.month, .day], from: sunday)
        let bday = ContactCard.Birthday(month: comps.month ?? 12, day: comps.day ?? 27, year: nil)
        cards = [
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001201")!,
                givenName: "Leo",
                familyName: "Martin",
                birthday: bday,
                isFavourite: true,
                favouriteOrder: 0
            ),
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001202")!,
                givenName: "Dana",
                familyName: "Whitfield",
                isFavourite: true,
                favouriteOrder: 1
            ),
            ContactCard(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000001203")!,
                givenName: "Sam",
                familyName: "Okafor",
                isFavourite: true,
                favouriteOrder: 2
            ),
        ]
        phase = .ready
    }
}
#endif
