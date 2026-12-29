#if DEBUG
import Foundation

extension MailModel {
    /// Seeds the approved mockup's sample Inbox (`3` unread, Uinta Ranger District & Harbor Street Books) in memory only.
    public func applyDebugSample() {
        let now = Date()
        let cal = Calendar.current
        let t1 = cal.date(bySettingHour: 8, minute: 31, second: 0, of: now) ?? now
        let t2 = cal.date(bySettingHour: 7, minute: 4, second: 0, of: now) ?? now
        let t3 = cal.date(bySettingHour: 6, minute: 15, second: 0, of: now) ?? now
        let me = MailAddress(name: "Me", address: "me@totality.app")
        let messages = [
            MailMessage(
                conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000601")!,
                from: MailAddress(name: "Uinta Ranger District", address: "permits@fs.usda.gov"),
                to: [me],
                subject: "Permit approved",
                date: t1,
                body: .plain("Your backcountry permit is approved."),
                route: .outside,
                marks: MailMarks(folder: .inbox, isUnread: true)
            ),
            MailMessage(
                conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000602")!,
                from: MailAddress(name: "Harbor Street Books", address: "orders@harborbooks.example"),
                to: [me],
                subject: "Your order is on its way",
                date: t2,
                body: .plain("Your book shipped today."),
                route: .outside,
                marks: MailMarks(folder: .inbox, isUnread: true)
            ),
            MailMessage(
                conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000603")!,
                from: MailAddress(name: "Wasatch Trail Club", address: "hello@trailclub.example"),
                to: [me],
                subject: "Weekend forecast notes",
                date: t3,
                body: .plain("Snow expected by late afternoon."),
                route: .outside,
                marks: MailMarks(folder: .inbox, isUnread: true)
            ),
        ]
        var box = Mailbox()
        box.address = me.address
        box.messages = messages
        mailbox = box
        phase = .ready
    }
}
#endif
