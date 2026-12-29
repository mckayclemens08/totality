#if DEBUG
import Foundation

extension MailModel {
    /// Seeds the approved mockup's sample Inbox (`3` unread, Uinta Ranger District & Harbor Street Books) in memory only.
    public func applyDebugSample() {
        let now = Date()
        let cal = Calendar.current
        let t1 = cal.date(bySettingHour: 8, minute: 31, second: 0, of: now) ?? now
        let t2 = cal.date(bySettingHour: 7, minute: 4, second: 0, of: now) ?? now
        let t3 = cal.date(bySettingHour: 6, minute: 0, second: 0, of: now) ?? now
        let yest = cal.date(byAdding: .day, value: -1, to: now) ?? now
        let me = MailAddress(name: "Me", address: "me@totality.app")
        let messages = [
            MailMessage(
                conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000601")!,
                from: MailAddress(name: "Uinta Ranger District", address: "permits@fs.usda.gov"),
                to: [me],
                subject: "Permit approved",
                date: t1,
                body: .plain("Print this and carry it with you."),
                route: .outside,
                marks: MailMarks(folder: .inbox, isUnread: true)
            ),
            MailMessage(
                conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000602")!,
                from: MailAddress(name: "Harbor Street Books", address: "orders@harborbooks.example"),
                to: [me],
                subject: "On its way",
                date: t2,
                body: .plain("Arrives Tuesday"),
                route: .outside,
                marks: MailMarks(folder: .inbox, isUnread: true)
            ),
            MailMessage(
                conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000603")!,
                from: MailAddress(name: "Trail Crew", address: "trailcrew@usetotality.com"),
                to: [me],
                subject: "Winter on the Wasatch front",
                date: t3,
                body: .plain("Article"),
                route: .betweenAccounts,
                marks: MailMarks(folder: .inbox, isUnread: true)
            ),
            MailMessage(
                conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000604")!,
                from: MailAddress(name: "Dr. Lee's office", address: "office@drlee.example"),
                to: [me],
                subject: "See you at 10",
                date: yest,
                body: .plain("Holladay"),
                route: .outside,
                marks: MailMarks(folder: .inbox, isUnread: false)
            ),
            MailMessage(
                conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000605")!,
                from: MailAddress(name: "Priya Nair", address: "priya@usetotality.com"),
                to: [me],
                subject: "Cabin dates",
                date: yest,
                body: .plain("How about the 14th?"),
                route: .betweenAccounts,
                marks: MailMarks(folder: .inbox, isUnread: false)
            ),
        ]
        var box = Mailbox()
        box.address = me.address
        let gmail = OutsideAccountLabel(id: UUID(), provider: .gmail, address: "studio@example.com")
        sampleRepair = gmail
        box.outsideAccounts = [gmail]
        box.messages = messages.map { message in
            var row = message
            if row.route == .outside { row.outsideAccount = gmail }
            return row
        }
        mailbox = box
        phase = .ready
    }
}
#endif
