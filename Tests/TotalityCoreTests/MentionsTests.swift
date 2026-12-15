import Foundation
import Testing
@testable import TotalityCore

@Suite struct MentionTextTests {
    private let doc = Mention.item(module: .reader, kind: .doc, id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, title: "Launch plan")

    @Test func peopleThingsAndDatesReadBackAsMentions() {
        let text = "Can @priya send " + doc.token + " by " + Mention.date(year: 2026, month: 12, day: 18, label: "Fri Dec 18").token + "?"
        #expect(MentionText.parse(text) == [
            .text("Can "), .mention(.person(handle: "priya")), .text(" send "), .mention(doc), .text(" by "),
            // The words come from the date, not the label in the link.
            .mention(.date(year: 2026, month: 12, day: 18, label: MentionText.dateLabel(year: 2026, month: 12, day: 18))), .text("?"),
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
        let listID = UUID()
        let odd = Mention.item(module: .tasks, kind: .taskList, id: listID, title: "Q1 [draft]\nnotes")
        let parsed = MentionText.parse(odd.token)
        #expect(parsed.count == 1)
        guard case .mention(.item(_, _, let id, let title)) = parsed.first else {
            Issue.record("The token didn't come back as a mention")
            return
        }
        #expect(id == listID)
        #expect(title == "Q1 (draft) notes")
    }

    @Test func tappedDatesKeepALabel() {
        guard case .date(2026, 12, 18, let label)? = Mention(url: URL(string: "totality-mention:date/2026-12-18")!) else {
            Issue.record("The date link didn't come back")
            return
        }
        #expect(!label.isEmpty)
    }

    @Test func aDatesWordsComeFromTheDate() {
        let tricky = "@[Tomorrow](totality:date/2030-01-01)"
        guard case .mention(.date(2030, 1, 1, let label))? = MentionText.parse(tricky).first else {
            Issue.record("The date didn't parse")
            return
        }
        #expect(label != "Tomorrow")
        #expect(label.contains("2030"))
    }

    @Test func leapDayFindsTheNextLeapYear() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Denver")!
        calendar.locale = Locale(identifier: "en_US")
        let now = calendar.date(from: DateComponents(year: 2027, month: 12, day: 1, hour: 12))!
        guard case .date(let year, 2, 29, _)? = MentionText.dates(for: "feb 29", now: now, calendar: calendar).first else {
            Issue.record("No Feb 29")
            return
        }
        #expect(year == 2028)
    }

    @Test func impossibleDatesArentMentions() {
        #expect(Mention(url: URL(string: "totality-mention:date/2026-02-31")!) == nil)
        #expect(Mention(url: URL(string: "totality-mention:date/99999-01-01")!) == nil)
        #expect(Mention(url: URL(string: "totality-mention:date/2026-1-5")!) == nil)
        #expect(Mention(url: URL(string: "totality-mention:date/2028-02-29")!) != nil)
    }

    @Test func longTitlesStillMakeATappableMention() {
        let long = Mention.item(module: .reader, kind: .doc, id: UUID(), title: String(repeating: "Long title ", count: 40))
        guard case .mention(.item)? = MentionText.parse(long.token).first else {
            Issue.record("A long title broke the token")
            return
        }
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
        let (typed, pick) = MentionText.picking(doc, into: "Read @lau")
        #expect(typed == "Read @[Launch plan] ")
        let sent = MentionText.expand(typed, picked: [pick])
        #expect(sent == "Read " + doc.token + " ")
        #expect(MentionText.expand(sent, picked: [pick]) == sent)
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
        func day(_ typed: String) -> [Int]? {
            guard case .date(let year, let month, let day, _) = MentionText.dates(for: typed, now: now, calendar: calendar).first else { return nil }
            return [year, month, day]
        }
        #expect(day("fri") == [2026, 12, 18])
        #expect(day("tue") == [2026, 12, 22])
        #expect(day("jan 2") == [2027, 1, 2])
        #expect(MentionText.dates(for: "t", now: now, calendar: calendar).count == 2)
        #expect(MentionText.dates(for: "zz", now: now, calendar: calendar).isEmpty)
    }

    @Test func webAddressesArentMentions() {
        #expect(MentionText.handles(in: "see https://example.com/@priya and www.site.com/@sam_1").isEmpty)
        #expect(MentionText.handles(in: "https://example.com then @priya") == ["priya"])
    }

    @Test func sameTitledPicksKeepTheirOwnLinks() {
        let first = Mention.item(module: .reader, kind: .doc, id: UUID(), title: "Notes")
        let second = Mention.item(module: .reader, kind: .doc, id: UUID(), title: "Notes")
        let (one, firstPick) = MentionText.picking(first, into: "see @no")
        let (both, secondPick) = MentionText.picking(second, into: one + "and @no", picked: [firstPick])
        #expect(both == "see @[Notes] and @[Notes · 2] ")
        let picks = [firstPick, secondPick]
        #expect(MentionText.expand(both, picked: picks) == "see \(first.token) and \(second.token) ")
        // Either one deleted: the one left keeps its own link.
        #expect(MentionText.expand("see @[Notes] ", picked: picks) == "see \(first.token) ")
        #expect(MentionText.expand("see @[Notes · 2] ", picked: picks) == "see \(second.token) ")
    }

    @Test func savedTextShowsShortAndSavesBackTheSame() {
        let other = Mention.item(module: .reader, kind: .doc, id: UUID(), title: "Launch plan")
        let saved = "See \(doc.token), \(other.token) and \(doc.token) with @priya"
        let (shown, picks) = MentionText.collapse(saved)
        #expect(shown == "See @[Launch plan], @[Launch plan · 2] and @[Launch plan] with @priya")
        #expect(MentionText.expand(shown, picked: picks) == saved)
        // Typing more keeps every link.
        #expect(MentionText.expand(shown + " today", picked: picks) == saved + " today")
    }

    @Test func collapseKeepsADateLabelAsSaved() {
        // Picked last December, so saved without a year; read now, its label would have one.
        let saved = "Due @[Jan 5](totality:date/2026-01-05) ok"
        let (shown, picks) = MentionText.collapse(saved)
        #expect(shown == "Due @[Jan 5] ok")
        #expect(MentionText.expand(shown, picked: picks) == saved)
    }

    @Test func collapseLeavesALinkBeforeABracketWhole() {
        let saved = doc.token + "(draft)"
        let (shown, picks) = MentionText.collapse(saved)
        #expect(MentionText.expand(shown, picked: picks) == saved)
    }

    @Test func unlinkedKeepsPeopleAsTyped() {
        #expect(MentionText.unlinked("Ask @Priya about \(doc.token) · thanks") == "Ask @Priya about Launch plan · thanks")
        #expect(MentionText.unlinked(doc.token + "(draft)") == "Launch plan(draft)")
        #expect(MentionText.unlinked("@[Jan 5](totality:date/2001-01-05)") == MentionText.dateLabel(year: 2001, month: 1, day: 5))
    }

    @Test func collapseHandlesTitlesWithBrackets() {
        let budget = Mention.item(module: .reader, kind: .note, id: UUID(), title: "Budget (2027)")
        let (shown, picks) = MentionText.collapse("See " + budget.token)
        #expect(shown == "See @[Budget (2027)]")
        #expect(MentionText.expand(shown, picked: picks) == "See " + budget.token)
    }

    @Test func collapseKeepsPeopleAndOddTextAsTyped() {
        let saved = "Ask @Priya, see @[not a link] and \(doc.token)"
        let (shown, picks) = MentionText.collapse(saved)
        #expect(shown == "Ask @Priya, see @[not a link] and @[Launch plan]")
        #expect(MentionText.expand(shown, picked: picks) == saved)
    }

    @Test func markdownGetsLinksReadingAtName() {
        let text = "Ask @priya about " + doc.token
        #expect(MentionText.markdownLinked(text) == "Ask [@priya](totality-mention:person/priya) about [@Launch plan](\(doc.url.absoluteString))")
    }

    @Test func mailGetsPlainWords() {
        #expect(MentionText.replacingTyped(in: "Thanks @pri", with: "Priya Shah") == "Thanks Priya Shah ")
    }
}
