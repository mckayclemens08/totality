import Foundation
import Testing
@testable import TotalityCore

@Suite struct MentionTextTests {
    private let doc = Mention.item(module: .reader, kind: .doc, id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, title: "Launch plan")

    @Test func peopleThingsAndDatesReadBackAsMentions() {
        let text = "Can @priya send " + doc.token + " by " + Mention.date(year: 2026, month: 12, day: 18, label: "Fri Dec 18").token + "?"
        #expect(MentionText.parse(text) == [
            .text("Can "), .mention(.person(handle: "priya")), .text(" send "), .mention(doc), .text(" by "),
            .mention(.date(year: 2026, month: 12, day: 18, label: "Fri Dec 18")), .text("?"),
        ])
    }

    @Test func emailAddressesAndShortNamesArentMentions() {
        #expect(MentionText.handles(in: "mail ana@usetotality.com or @ab") == [])
        #expect(MentionText.handles(in: "(@Jordan_2), @sam.") == ["jordan_2", "sam"])
    }

    @Test func plainTextUsesNamesTitlesAndDates() {
        let text = "Thanks @priya, see " + doc.token
        #expect(MentionText.plain(text) == "Thanks @priya, see Launch plan")
        #expect(MentionText.plain(text, name: { $0 == "priya" ? "Priya Shah" : nil }) == "Thanks Priya Shah, see Launch plan")
    }

    @Test func titlesCantBreakTheToken() {
        let odd = Mention.item(module: .tasks, kind: .taskList, id: UUID(), title: "Q1 [draft]\nnotes")
        #expect(MentionText.parse(odd.token).count == 1)
    }

    @Test func linksRoundTrip() {
        #expect(Mention(url: Mention.person(handle: "priya").url) == .person(handle: "priya"))
        #expect(Mention(url: doc.url) == .item(module: .reader, kind: .doc, id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, title: ""))
        #expect(Mention(url: URL(string: "https://example.com")!) == nil)
    }

    @Test func typingFindsOnlyAnAtAtTheEnd() {
        #expect(MentionText.typing("Press list goes out Tuesday. @pri") == "pri")
        #expect(MentionText.typing("@") == "")
        #expect(MentionText.typing("ana@usetot") == nil)
        #expect(MentionText.typing("@pri done now ok") == nil)
        #expect(MentionText.inserting(.person(handle: "priya"), into: "Hi @pri") == "Hi @priya ")
        #expect(MentionText.typing("Hi @priya ") == nil)
        #expect(MentionText.typing("lunch @dec 1") == "dec 1")
        #expect(MentionText.typing("see @[Plan] ") == nil)
    }

    @Test func pickedThingsShowShortAndExpandOnce() {
        let typed = MentionText.picking(doc, into: "Read @lau")
        #expect(typed == "Read @[Launch plan] ")
        let sent = MentionText.expand(typed, picked: [doc])
        #expect(sent == "Read " + doc.token + " ")
        #expect(MentionText.expand(sent, picked: [doc]) == sent)
        #expect(MentionText.expand("Read @[Launch plan]", picked: []) == "Read @[Launch plan]")
    }

    @Test func datesFromWhatsTyped() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        calendar.locale = Locale(identifier: "en_US")
        // Tuesday, December 15, 2026, at noon.
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12))!
        let fri = MentionText.dates(for: "fri", now: now, calendar: calendar)
        #expect(fri.count == 1)
        if case .date(let year, let month, let day, _) = fri.first { #expect([year, month, day] as [Int] == [2026, 12, 18]) }
        if case .date(_, _, let day, _) = MentionText.dates(for: "tue", now: now, calendar: calendar).first { #expect(day as Int == 22) }
        if case .date(let year, let month, let day, _) = MentionText.dates(for: "jan 2", now: now, calendar: calendar).first {
            #expect([year, month, day] as [Int] == [2027, 1, 2])
        }
        #expect(MentionText.dates(for: "t", now: now, calendar: calendar).count == 2)
        #expect(MentionText.dates(for: "zz", now: now, calendar: calendar).isEmpty)
    }
}
