import CryptoKit
import Foundation

/// One `@` mention: a person, one of your things (a doc, a list, an event), or a date.
///
/// In text they're written so any app can still read them:
/// - a person is just `@handle`. Handles never change (they're the Matrix ID), and the name shown comes
///   from their profile or your card for them, so a new name shows on old mentions.
/// - a thing is `@[Title](totality:item/<module>/<kind>/<uuid>)`: its place, not its words, so it still
///   opens after it's renamed. The title is only what's shown when the thing can't be looked up.
/// - a date is `@[Fri Dec 18](totality:date/2026-12-18)`.
public enum Mention: Hashable, Sendable {
    case person(handle: String)
    case item(module: ModuleID, kind: ContentKind, id: UUID, title: String)
    case date(year: Int, month: Int, day: Int, label: String)

    /// What goes into the text.
    public var token: String {
        switch self {
        case .person(let handle):
            "@\(handle)"
        case .item(let module, let kind, let id, let title):
            "@[\(MentionText.cleanTitle(title))](totality:item/\(module.rawValue)/\(kind.rawValue)/\(id.uuidString.lowercased()))"
        case .date(let year, let month, let day, let label):
            "@[\(MentionText.cleanTitle(label))](totality:date/\(String(format: "%04d-%02d-%02d", year, month, day)))"
        }
    }

    /// The words a person sees: the handle, the title, or the date.
    public var shown: String {
        switch self {
        case .person(let handle): "@\(handle)"
        case .item(_, _, _, let title): title
        case .date(_, _, _, let label): label
        }
    }

    /// A link the app opens when the mention is tapped: `totality-mention:` plus the token's place.
    public var url: URL {
        switch self {
        case .person(let handle): URL(string: "totality-mention:person/\(handle)")!
        case .item(let module, let kind, let id, _): URL(string: "totality-mention:item/\(module.rawValue)/\(kind.rawValue)/\(id.uuidString.lowercased())")!
        case .date(let year, let month, let day, _): URL(string: String(format: "totality-mention:date/%04d-%02d-%02d", year, month, day))!
        }
    }

    /// The mention a tapped link stands for. The title of a thing isn't in the link, so it's empty here.
    public init?(url: URL) {
        guard url.scheme == "totality-mention" else { return nil }
        self.init(place: url.absoluteString.dropFirst("totality-mention:".count), title: "")
    }

    init?(place: Substring, title: String) {
        let parts = place.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch parts.first {
        case "person" where parts.count == 2:
            guard let handle = MentionText.handle(parts[1]) else { return nil }
            self = .person(handle: handle)
        case "item" where parts.count == 4:
            guard let module = ModuleID(rawValue: parts[1]), let kind = ContentKind(rawValue: parts[2]),
                  let id = UUID(uuidString: parts[3]) else { return nil }
            self = .item(module: module, kind: kind, id: id, title: title)
        case "date" where parts.count == 2:
            guard parts[1].wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil else { return nil }
            let numbers = parts[1].split(separator: "-").compactMap { Int($0) }
            guard numbers.count == 3, MentionText.isRealDay(year: numbers[0], month: numbers[1], day: numbers[2]) else { return nil }
            // The words shown come from the date itself, never the sender: "@[Tomorrow](…2030-01-01)" can't mislead.
            self = .date(year: numbers[0], month: numbers[1], day: numbers[2],
                         label: MentionText.dateLabel(year: numbers[0], month: numbers[1], day: numbers[2]))
        default:
            return nil
        }
    }
}

/// Reading, writing and typing mentions. Plain functions, so tests cover them.
public enum MentionText {
    /// Said when a mention leads to something the reader can't open. It never repeats the name.
    public static let cannotOpen = "You can't open that one. Ask whoever sent it to share it with you."

    /// The ID a calendar event is mentioned by. Google's and the phone's events aren't named by a UUID, so
    /// one is made from their name for themselves, the same every time.
    public static func eventID(for itemID: String) -> UUID {
        if let id = UUID(uuidString: itemID) { return id }
        let b = Array(SHA256.hash(data: Data(itemID.utf8)).prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// A piece of text: plain words, or a mention.
    public enum Segment: Hashable, Sendable {
        case text(String)
        case mention(Mention)
    }

    /// A handle as Totality claims them: 3 to 24 of a–z, 0–9 and _. Nil otherwise.
    public static func handle(_ typed: String) -> String? {
        let name = String(typed.drop { $0 == "@" }).lowercased()
        return name.wholeMatch(of: /[a-z0-9_]{3,24}/) != nil ? name : nil
    }

    static let englishMonths = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    static func cleanTitle(_ title: String) -> String {
        let flat = title.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        // Well inside the 200 characters the reader accepts, so a long title still makes a tappable link.
        let short = flat.count > 120 ? String(flat.prefix(119)) + "…" : flat
        return short.isEmpty ? "Untitled" : short
    }

    nonisolated(unsafe) private static let linked = /@\[([^\]\n]{1,200})\]\(totality:([a-z]+\/[A-Za-z0-9_\/\-]{1,120})\)/
    nonisolated(unsafe) private static let person = /@([A-Za-z0-9_]{3,24})/

    /// The text split into words and mentions, in order. A person's `@handle` counts only at the start or
    /// after a space or punctuation, so an email address like `ana@usetotality.com` isn't one.
    public static func parse(_ text: String) -> [Segment] { read(text).segments }

    /// Each mention, and where it is in the text as saved.
    public static func places(in text: String) -> [(mention: Mention, place: Range<String.Index>)] { read(text).places }

    private static func read(_ text: String) -> (segments: [Segment], places: [(mention: Mention, place: Range<String.Index>)]) {
        var segments: [Segment] = []
        var places: [(mention: Mention, place: Range<String.Index>)] = []
        var plain = ""
        var index = text.startIndex
        func flush() { if !plain.isEmpty { segments.append(.text(plain)); plain = "" } }
        // Web addresses are skipped whole, so `https://example.com/@priya` isn't a mention.
        let links = webLinks(in: text)
        while index < text.endIndex {
            if let link = links.first(where: { $0.lowerBound == index }) {
                plain += text[link]
                index = link.upperBound
                continue
            }
            if text[index] == "@" {
                let rest = text[index...]
                let before = index > text.startIndex ? text[text.index(before: index)] : nil
                let startsWord = before.map { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "@" || $0 == ".") } ?? true
                if let match = rest.prefixMatch(of: linked),
                   let mention = Mention(place: match.output.2, title: String(match.output.1)) {
                    flush()
                    segments.append(.mention(mention))
                    places.append((mention, match.range))
                    index = match.range.upperBound
                    continue
                }
                if startsWord, let match = rest.prefixMatch(of: person) {
                    let next = match.range.upperBound < text.endIndex ? text[match.range.upperBound] : nil
                    let endsWord = next.map { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "@") } ?? true
                    if endsWord, let handle = handle(String(match.output.1)) {
                        flush()
                        segments.append(.mention(.person(handle: handle)))
                        places.append((.person(handle: handle), match.range))
                        index = match.range.upperBound
                        continue
                    }
                }
            }
            plain.append(text[index])
            index = text.index(after: index)
        }
        flush()
        return (segments, places)
    }

    nonisolated(unsafe) private static let webLink = /(?i)\b(?:https?:\/\/|www\.)[^\s<>"]+/

    private static func webLinks(in text: String) -> [Range<String.Index>] {
        text.matches(of: webLink).map(\.range)
    }

    /// A day that exists, in a sensible range: no February 31, which Foundation would quietly move to March.
    public static func isRealDay(year: Int, month: Int, day: Int) -> Bool {
        guard (2000...2200).contains(year), (1...12).contains(month), (1...31).contains(day) else { return false }
        let calendar = Calendar(identifier: .gregorian)
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return false }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == year && back.month == month && back.day == day
    }

    /// "Fri, Dec 18" for a date mention, in the phone's language.
    /// The year shows too when it isn't this year.
    public static func dateLabel(year: Int, month: Int, day: Int, now: Date = Date()) -> String {
        let gregorian = Calendar(identifier: .gregorian)
        guard let date = gregorian.date(from: DateComponents(year: year, month: month, day: day)) else { return "\(year)-\(month)-\(day)" }
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        return year == gregorian.component(.year, from: now) ? date.formatted(style) : date.formatted(style.year())
    }

    /// Every person mentioned, by handle.
    public static func handles(in text: String) -> Set<String> {
        Set(parse(text).compactMap { if case .mention(.person(let handle)) = $0 { handle } else { nil } })
    }

    /// Whether this person is mentioned.
    public static func mentions(_ handle: String, in text: String) -> Bool {
        handles(in: text).contains(handle.lowercased())
    }

    /// The text for people who can't see mentions as links: Matrix's plain body, a notification, or mail to
    /// an outside address. A thing or a date becomes its title. A person becomes the name `name(handle)`
    /// gives, or stays `@handle` when it gives none.
    public static func plain(_ text: String, name: (String) -> String? = { _ in nil }) -> String {
        parse(text).map { segment in
            switch segment {
            case .text(let words): words
            case .mention(.person(let handle)): name(handle) ?? "@\(handle)"
            case .mention(let mention): mention.shown
            }
        }.joined()
    }

    // MARK: Typing

    /// What's being typed after an `@` at the end of the text, without the `@`. Nil when the text doesn't end
    /// in one being typed. An `@` inside a word (an email address) doesn't start one.
    public static func typing(_ text: String) -> String? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at > text.startIndex {
            let before = text[text.index(before: at)]
            guard before.isWhitespace || "([{\"'“‘".contains(before) else { return nil }
        }
        let query = text[text.index(after: at)...]
        guard query.count <= 30, !query.hasPrefix("["), !query.contains(where: { $0.isNewline }) else { return nil }
        // A space ends a mention, except inside a date being typed: "dec 18".
        let words = query.split(separator: " ", omittingEmptySubsequences: false)
        if words.count > 1 {
            let months = (Calendar.autoupdatingCurrent.standaloneMonthSymbols + MentionText.englishMonths).map { $0.lowercased() }
            guard words.count == 2, words[0].count >= 3, months.contains(where: { $0.hasPrefix(words[0].lowercased()) }),
                  words[1].allSatisfy(\.isNumber) else { return nil }
        }
        return String(query)
    }

    /// The text with the `@` being typed replaced by the mention and a space after it.
    public static func inserting(_ mention: Mention, into text: String) -> String {
        guard typing(text) != nil, let at = text.lastIndex(of: "@") else { return text + mention.token + " " }
        return String(text[..<at]) + mention.token + " "
    }

    /// Dates for what's typed: "today", "tomorrow", a weekday ("fri" is the next Friday), or a month and day
    /// ("dec 18"). At most three, soonest first.
    public static func dates(for typed: String, now: Date, calendar: Calendar = .autoupdatingCurrent) -> [Mention] {
        let query = typed.lowercased().trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        let today = calendar.startOfDay(for: now)
        var days: [Date] = []
        if "today".hasPrefix(query) { days.append(today) }
        if "tomorrow".hasPrefix(query), let day = calendar.date(byAdding: .day, value: 1, to: today) { days.append(day) }
        let weekdays = calendar.standaloneWeekdaySymbols.map { $0.lowercased() }
        if query.count >= 2 {
            for (offset, name) in weekdays.enumerated() where name.hasPrefix(query) {
                let wanted = offset + 1
                let current = calendar.component(.weekday, from: today)
                let ahead = (wanted - current + 7) % 7
                if let day = calendar.date(byAdding: .day, value: ahead == 0 ? 7 : ahead, to: today) { days.append(day) }
            }
        }
        let parts = query.split(separator: " ")
        if parts.count == 2, parts[0].count >= 3, let dayNumber = Int(parts[1]), (1...31).contains(dayNumber),
           let month = calendar.standaloneMonthSymbols.map({ $0.lowercased() }).firstIndex(where: { $0.hasPrefix(String(parts[0])) }) {
            let thisYear = calendar.component(.year, from: today)
            for year in thisYear...(thisYear + 4) {
                guard let day = calendar.date(from: DateComponents(year: year, month: month + 1, day: dayNumber)),
                      calendar.component(.month, from: day) == month + 1, calendar.component(.day, from: day) == dayNumber,
                      day >= today else { continue }
                days.append(day)
                break
            }
        }
        var seen = Set<Date>()
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return days.filter { seen.insert($0).inserted }.sorted().prefix(3).map { day in
            let parts = gregorian.dateComponents([.year, .month, .day], from: day)
            let label = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            return .date(year: parts.year ?? 0, month: parts.month ?? 1, day: parts.day ?? 1, label: label)
        }
    }
}

extension MentionText {
    /// How a picked mention looks while the text is still being written: `@handle`, or `@[Launch plan]` for a
    /// thing or a date. The full token goes in only when the text is saved or sent (`expand`), so a field never
    /// shows the link's insides.
    public static func typedForm(_ mention: Mention) -> String {
        switch mention {
        case .person: mention.token
        default: "@[\(cleanTitle(mention.shown))]"
        }
    }

    /// The text with the `@` being typed replaced by the picked mention's typed form and a space. A second
    /// thing with the same title shows as `@[Notes · 2]`, so each place in the draft names exactly one pick,
    /// whichever gets deleted later.
    public static func picking(_ mention: Mention, into text: String, picked: [PickedMention] = []) -> (text: String, picked: PickedMention) {
        var shown = typedForm(mention)
        if case .person = mention {} else {
            let base = cleanTitle(mention.shown)
            var number = 1
            while picked.contains(where: { $0.shown == shown && $0.mention != mention }) {
                number += 1
                shown = "@[\(base) · \(number)]"
            }
        }
        let pick = PickedMention(shown: shown, mention: mention)
        guard typing(text) != nil, let at = text.lastIndex(of: "@") else { return (text + shown + " ", pick) }
        return (String(text[..<at]) + shown + " ", pick)
    }

    /// The text ready to save or send: each picked `@[Title]` still in it becomes its full token. One typed
    /// by hand, or whose words were changed, stays as it is. Expanding twice changes nothing.
    public static func expand(_ text: String, picked: [PickedMention]) -> String {
        var result = text
        for pick in picked {
            if case .person = pick.mention { continue }
            var out = ""
            var rest = result[...]
            while let found = rest.range(of: pick.shown) {
                out += rest[..<found.lowerBound]
                out += rest[found.upperBound...].first == "(" ? pick.shown : (pick.saved ?? pick.mention.token)
                rest = rest[found.upperBound...]
            }
            result = out + rest
        }
        return result
    }
}

/// A mention picked from the @ list, and how it shows in the draft until it's sent.
public struct PickedMention: Hashable, Sendable {
    public let shown: String
    public let mention: Mention
    /// The link exactly as it was saved, when it came from saved text, so it goes back unchanged.
    public let saved: String?

    public init(shown: String, mention: Mention, saved: String? = nil) {
        self.shown = shown
        self.mention = mention
        self.saved = saved
    }
}

extension MentionText {
    /// Saved text with full mentions, as it's shown while editing: each doc, list or date becomes its short
    /// typed form (`@[Launch plan]`, `@[Notes · 2]` for a second one with the same title), with the picks
    /// that turn it back. `expand(collapse(t).shown, picked: collapse(t).picks) == t` for saved text.
    public static func collapse(_ text: String) -> (shown: String, picks: [PickedMention]) {
        var shown = ""
        var picks: [PickedMention] = []
        // Only a doc, list or date link is shortened, and it goes back exactly as saved. Everything else,
        // `@Priya` in its own capitals included, stays as typed, so editing nearby changes nothing else.
        var rest = Substring(text)
        while let start = rest.range(of: "@[") {
            shown += rest[..<start.lowerBound]
            rest = rest[start.lowerBound...]
            guard let target = rest.range(of: "](totality:"),
                  !rest[..<target.lowerBound].contains("\n"),
                  let close = rest[target.upperBound...].range(of: ")"),
                  case let raw = String(rest[..<close.upperBound]),
                  case let segments = parse(raw), segments.count == 1,
                  case .mention(let mention) = segments[0],
                  // Shortened, a link right before "(" would read as Markdown's own link and not come back.
                  rest[close.upperBound...].first != "(" else {
                shown += "@["
                rest = rest.dropFirst(2)
                continue
            }
            rest = rest[close.upperBound...]
            do {
                if let earlier = picks.first(where: { $0.saved == raw }) {
                    shown += earlier.shown
                    continue
                }
                // The words as saved: a date picked last December keeps its label without a year.
                let base = cleanTitle(String(raw.dropFirst(2).prefix(upTo: raw.range(of: "](totality:")!.lowerBound)))
                var form = "@[\(base)]"
                var number = 1
                while picks.contains(where: { $0.shown == form }) {
                    number += 1
                    form = "@[\(base) · \(number)]"
                }
                picks.append(PickedMention(shown: form, mention: mention, saved: raw))
                shown += form
            }
        }
        shown += rest
        return (shown, picks)
    }

    /// The `@` being typed replaced by plain words and a space, for text that leaves Totality, like mail.
    public static func replacingTyped(in text: String, with words: String) -> String {
        guard typing(text) != nil, let at = text.lastIndex(of: "@") else { return text + words + " " }
        return String(text[..<at]) + words + " "
    }

    /// Doc, list and date links turned into their words; everything else, `@Priya` included, exactly as typed.
    /// For text going to another service, like Google Calendar.
    public static func unlinked(_ text: String) -> String {
        var out = ""
        var rest = Substring(text)
        while let start = rest.range(of: "@[") {
            out += rest[..<start.lowerBound]
            rest = rest[start.lowerBound...]
            guard let target = rest.range(of: "](totality:"),
                  !rest[..<target.lowerBound].contains("\n"),
                  let close = rest[target.upperBound...].range(of: ")"),
                  case let raw = String(rest[..<close.upperBound]),
                  case let segments = parse(raw), segments.count == 1, case .mention(let mention) = segments[0] else {
                out += "@["
                rest = rest.dropFirst(2)
                continue
            }
            // A date's words come from the date itself, with its year if it isn't this year.
            if case .date = mention { out += mention.shown } else {
                out += rest[rest.index(rest.startIndex, offsetBy: 2)..<target.lowerBound]
            }
            rest = rest[close.upperBound...]
        }
        return out + rest
    }

    /// The text for a Markdown view: each mention becomes a Markdown link reading `@Name`, so it's drawn as a
    /// link and tapping it opens the mention. Everything else is left as written.
    public static func markdownLinked(_ text: String) -> String {
        parse(text).map { segment in
            switch segment {
            case .text(let words): words
            case .mention(.person(let handle)): "[@\(handle)](\(Mention.person(handle: handle).url.absoluteString))"
            case .mention(let mention): "[@\(cleanTitle(mention.shown))](\(mention.url.absoluteString))"
            }
        }.joined()
    }
}
