#if DEBUG
import Foundation
import CoreText
import CoreGraphics

enum MailDebugDestination: String {
    case read, write, settings
}

extension MailModel {
    /// Seeds the approved mockup's sample Inbox (`3` unread, Uinta Ranger District & Harbor Street Books) in memory only.
    public func applyDebugSample() {
        guard !hasDebugMailbox else { return }
        hasDebugMailbox = true
        let cal = Calendar.current
        debugToday = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 9))
        let now = today
        let t1 = cal.date(bySettingHour: 8, minute: 31, second: 0, of: now) ?? now
        let t2 = cal.date(bySettingHour: 7, minute: 4, second: 0, of: now) ?? now
        let t3 = cal.date(bySettingHour: 6, minute: 0, second: 0, of: now) ?? now
        let yest = cal.date(byAdding: .day, value: -1, to: now) ?? now
        let me = MailAddress(name: "Me", address: "me@totality.app")
        let document = Self.permitPDF()
        let event = Data([
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Totality//Mail//EN", "BEGIN:VEVENT",
            "UID:permit@example.invalid", "DTSTAMP:20261201T120000Z", "SUMMARY:Uintas trip",
            "DTSTART;VALUE=DATE:20261226", "DTEND;VALUE=DATE:20261230", "END:VEVENT", "END:VCALENDAR", ""
        ].joined(separator: "\r\n").utf8)
        let invite = MailAttachment(name: "Uintas trip, Dec 26 to 29.ics", mimeType: "text/calendar", size: Int64(event.count))
        sampleFiles[invite.id] = event
        let pdf = MailAttachment(name: "permit.pdf", mimeType: "application/pdf", size: Int64(document.count))
        sampleFiles[pdf.id] = document
        let permit = "Your backcountry permit for December 26 to 29 is approved for 6 people.\n\nPrint it and carry it with you. Rangers may check at the trailhead."
        let html = "<p>" + permit.replacingOccurrences(of: "\n\n", with: "</p><p>") +
            "</p><img src='https://example.invalid/trail.jpg'><img src='https://example.invalid/map.jpg'>"
        let messages = [
            MailMessage(
                conversationID: UUID(uuidString: "00000000-0000-0000-0000-000000000601")!,
                from: MailAddress(name: "Uinta Ranger District", address: "permits@fs.usda.gov"),
                to: [me],
                subject: "Permit approved",
                date: t1,
                body: .html(html, text: "Print this and carry it with you. " + permit),
                attachments: [pdf, invite],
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
                from: MailAddress(name: "Dr. Lee’s office", address: "office@drlee.example"),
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
                date: yest.addingTimeInterval(-1),
                body: .plain("How about the 14th?"),
                route: .betweenAccounts,
                marks: MailMarks(folder: .inbox, isUnread: false)
            ),
            MailMessage(
                conversationID: UUID(), from: MailAddress(name: "Alta Rentals", address: "alta@example.com"),
                to: [me], subject: "Your cabin receipt",
                date: cal.date(from: DateComponents(year: cal.component(.year, from: now), month: 3, day: 3)) ?? now,
                body: .plain("$412"), route: .outside, marks: MailMarks(folder: .archive)
            ),
            MailMessage(
                conversationID: UUID(), from: MailAddress(name: "Dealfinder", address: "deals@example.com"),
                to: [me], subject: "Final hours",
                date: cal.date(from: DateComponents(year: cal.component(.year, from: now), month: 12, day: 20)) ?? now,
                body: .plain("Sale"), route: .outside, marks: MailMarks(folder: .trash, trashedAt: yest)
            ),
        ]
        sampleArticleID = messages[2].conversationID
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

    public func applyDebugListPage(_ page: String?) {
        applyDebugSample()
        guard !openedDebugList, let page else { return }
        switch page {
        case "search":
            searchingMail = true
            query = "cabin"
        case "select":
            beginSelecting()
            for row in conversations.prefix(2) { toggle(row) }
        case "trash": place = .folder(.trash)
        case "read", "write", "settings":
            debugDestination = MailDebugDestination(rawValue: page)
            mailbox.settings.signature = "Sent from the trail"
            mailbox.settings.blockedSenders = ["offers@example.com", "news@example.com"]
            if page != "read" {
                mailbox.address = "me@usetotality.com"
                mailbox.outsideAccounts.append(OutsideAccountLabel(id: UUID(), provider: .icloud, address: "me@icloud.example"))
                mailbox.senders = mailbox.outsideAccounts
            }
            if page == "settings" {
                let me = MailAddress(address: mailbox.address)
                let sent = [
                    MailMessage(conversationID: UUID(), from: me, to: [Self.cabinRecipient],
                                subject: "Cabin dates", date: today, body: .plain("The 14th works."),
                                route: .betweenAccounts, marks: MailMarks(folder: .sent)),
                    MailMessage(conversationID: UUID(), from: me, to: [MailAddress(address: "jo@example.com")],
                                subject: "", date: today.addingTimeInterval(-1), body: .plain("Cabin dates"),
                                route: .outside, delivery: .notSent("no such address"), marks: MailMarks(folder: .sent))
                ]
                mailbox.messages += sent
                lastDelivery = [
                    MailDeliveryRow(subject: sent[0].subject, recipient: .init(address: Self.cabinRecipient, outcome: .delivered)),
                    MailDeliveryRow(message: sent[1])
                ]
            }
        default: return
        }
        openedDebugList = true
    }

    private static var cabinRecipient: MailAddress {
        MailAddress(name: "Priya Nair", address: "priya@usetotality.com")
    }

    func sampleComposer() -> MailComposer {
        let composer = MailComposer.new(in: self)
        composer.draft.to = [Self.cabinRecipient]
        composer.draft.subject = "Cabin dates"
        composer.draft.body = "The 14th works. A few things to sort out:\n\n- **Food** for two dinners\n- Whose car" + composer.draft.body
        return composer
    }

    public func applyDebugMailboxState(_ state: Phase) {
        guard !hasDebugMailbox else { return }
        hasDebugMailbox = true
        mailbox = Mailbox()
        phase = state
    }

    private static func permitPDF() -> Data {
        let bytes = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { return Data() }
        for line in ["Backcountry permit · December 26–29", "Party of six", "Carry this permit at the trailhead", "Uinta Ranger District"] {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 48, y: 720)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line) as CFAttributedString), context)
            context.endPDFPage()
        }
        context.closePDF()
        var pdf = bytes as Data
        // A PDF comment before the final trailer keeps the cross-reference offsets intact.
        if let trailer = pdf.range(of: Data("startxref".utf8), options: .backwards), pdf.count < 211_998 {
            let padding = "%" + String(repeating: " ", count: 211_998 - pdf.count) + "\n"
            pdf.insert(contentsOf: padding.utf8, at: trailer.lowerBound)
        }
        return pdf
    }
}
#endif
