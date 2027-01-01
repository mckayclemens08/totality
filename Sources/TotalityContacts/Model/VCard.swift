import Foundation

/// A card as a vCard 3.0 file, for sharing through the share sheet (issue 205, section 2). A shared vCard is
/// a plain file that whoever gets it can read, so the person's own notes, labels and photo stay out unless
/// they choose to include them.
public enum VCard {
    public struct Options: Hashable, Sendable {
        public var notes: Bool
        public var labels: Bool
        public var photo: Bool

        public init(notes: Bool = false, labels: Bool = false, photo: Bool = false) {
            self.notes = notes
            self.labels = labels
            self.photo = photo
        }
    }

    public static func text(_ card: ContactCard, options: Options = Options()) -> String {
        text(card, options: options, includeName: true)
    }

    static func text(_ card: ContactCard, options: Options, includeName: Bool) -> String {
        var lines = ["BEGIN:VCARD", "VERSION:3.0"]
        lines.append("N:\(escape(card.familyName));\(escape(card.givenName));;;")
        lines.append("FN:" + (includeName ? escape(card.name) : ""))
        if !card.nickname.isEmpty { lines.append("NICKNAME:\(escape(card.nickname))") }
        if !card.company.isEmpty { lines.append("ORG:\(escape(card.company))") }
        for phone in card.phones where !phone.isEmpty {
            lines.append("TEL;TYPE=\(type(phone.label)):\(escape(phone.value))")
        }
        for email in card.emails where !email.isEmpty {
            lines.append("EMAIL;TYPE=INTERNET,\(type(email.label)):\(escape(email.value))")
        }
        if let address = card.totalityAddress, !card.emailAddresses.contains(where: { $0.lowercased() == address }) {
            lines.append("EMAIL;TYPE=INTERNET:\(escape(address))")
        }
        for place in card.addresses where !place.isEmpty {
            let parts = ["", "", place.street, place.city, place.region, place.postcode, place.country].map(escape)
            lines.append("ADR;TYPE=\(type(place.label)):\(parts.joined(separator: ";"))")
        }
        if let birthday = card.birthday, birthday.isValid {
            let month = String(format: "%02d", birthday.month), day = String(format: "%02d", birthday.day)
            lines.append(birthday.year.map { "BDAY:\(String(format: "%04d", $0))-\(month)-\(day)" } ?? "BDAY:--\(month)-\(day)")
        }
        if let handle = card.username {
            lines.append("URL:https://usetotality.com/@\(handle)")
        }
        if options.labels, !card.labels.isEmpty {
            lines.append("CATEGORIES:\(card.labels.map(escape).joined(separator: ","))")
        }
        if options.notes, !card.notes.isEmpty { lines.append("NOTE:\(escape(card.notes))") }
        if options.photo, let photo = card.photo {
            lines.append("PHOTO;ENCODING=b;TYPE=JPEG:\(photo.base64EncodedString())")
        }
        lines.append("END:VCARD")
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    /// A file name for the shared card, such as "Sam Okafor.vcf", with nothing a file system would refuse.
    public static func fileName(_ card: ContactCard) -> String {
        let refused = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        let safe = String(card.name.unicodeScalars.map { refused.contains($0) ? Character("-") : Character($0) })
        return String(safe.trimmingCharacters(in: .whitespaces).prefix(60)) + ".vcf"
    }

    static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: ";", with: "\\;")
    }

    static func type(_ label: String) -> String {
        switch label.lowercased() {
        case "mobile", "cell", "iphone": "CELL"
        case "home": "HOME"
        case "work": "WORK"
        default: "OTHER"
        }
    }

    /// Lines longer than 75 bytes continue on the next line after a space, never splitting a character.
    static func fold(_ line: String) -> String {
        guard line.utf8.count > 75 else { return line }
        var out = "", count = 0
        for character in line {
            let size = String(character).utf8.count
            if count + size > 75 {
                out += "\r\n "
                count = 1
            }
            out.append(character)
            count += size
        }
        return out
    }

    /// Parses one or more vCard 3.0/4.0 records from `.vcf` data into draft `ContactCard` values (IOS-07).
    public static func parse(_ data: Data) -> [ContactCard] {
        guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return []
        }
        // Unfold RFC 6350 continuation lines (CRLF or LF followed by space/tab).
        let unfolded = raw
            .replacingOccurrences(of: "\r\n ", with: "")
            .replacingOccurrences(of: "\r\n\t", with: "")
            .replacingOccurrences(of: "\n ", with: "")
            .replacingOccurrences(of: "\n\t", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")

        var cards: [ContactCard] = []
        var inCard = false
        var fn = ""
        var given = ""
        var family = ""
        var nickname = ""
        var org = ""
        var notes = ""
        var phones: [ContactCard.Field] = []
        var emails: [ContactCard.Field] = []
        var addresses: [ContactCard.Address] = []
        var birthday: ContactCard.Birthday?

        func flush() {
            let fullName = fn.isEmpty ? [given, family].filter { !$0.isEmpty }.joined(separator: " ") : fn
            guard !fullName.isEmpty || !phones.isEmpty || !emails.isEmpty else { return }
            let splitParts = fullName.split(separator: " ", maxSplits: 1).map(String.init)
            let resolvedGiven = !given.isEmpty ? given : (splitParts.first ?? "")
            let resolvedFamily = !family.isEmpty ? family : (splitParts.count > 1 ? splitParts[1] : "")
            cards.append(ContactCard(
                givenName: resolvedGiven,
                familyName: resolvedFamily,
                nickname: nickname,
                company: org,
                phones: phones,
                emails: emails,
                addresses: addresses,
                birthday: birthday,
                notes: notes
            ))
        }

        /// The parts between semicolons, each with its escapes taken out. An escaped semicolon is part of the words.
        func split(_ value: String) -> [String] {
            var found = [""], escaped = false
            for character in value {
                if escaped {
                    found[found.count - 1].append(character == "n" || character == "N" ? "\n" : character)
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == ";" {
                    found.append("")
                } else {
                    found[found.count - 1].append(character)
                }
            }
            return found.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }

        /// 1990-05-03, 19900503, --05-03 or --0503. iPhone Contacts writes the year 1604 for a birthday without one.
        func readBirthday(_ value: String) -> ContactCard.Birthday? {
            let digits = value.prefix { $0 != "T" }.filter(\.isNumber)
            let known = digits.count == 8 && !value.hasPrefix("--")
            guard known || digits.count == 4 && value.hasPrefix("--"), let day = Int(digits.suffix(2)),
                  let month = Int(digits.suffix(4).prefix(2)) else { return nil }
            let year = known ? Int(digits.prefix(4)) : nil
            let found = ContactCard.Birthday(month: month, day: day, year: year == 1604 ? nil : year)
            return found.isValid ? found : nil
        }

        func labelFromParams(_ key: String) -> String {
            let upper = key.uppercased()
            if upper.contains("CELL") || upper.contains("IPHONE") || upper.contains("MOBILE") { return "Mobile" }
            if upper.contains("WORK") { return "Work" }
            if upper.contains("HOME") { return "Home" }
            return "Other"
        }

        for line in unfolded.split(separator: "\n", omittingEmptySubsequences: true) {
            let upper = line.uppercased()
            if upper == "BEGIN:VCARD" {
                inCard = true
                fn = ""; given = ""; family = ""; nickname = ""; org = ""; notes = ""
                phones = []; emails = []; addresses = []; birthday = nil
                continue
            }
            if upper == "END:VCARD" {
                if inCard { flush() }
                inCard = false
                continue
            }
            guard inCard, let colon = line.firstIndex(of: ":") else { continue }
            let keyPart = String(line[..<colon])
            let parts = split(String(line[line.index(after: colon)...]))
            let value = parts.joined(separator: ";")
            guard parts.contains(where: { !$0.isEmpty }) else { continue }
            // iPhone Contacts groups some lines, as in "item1.ADR".
            let baseKey = keyPart.split(separator: ";").first?.split(separator: ".").last.map { $0.uppercased() } ?? ""
            switch baseKey {
            case "FN": fn = value
            case "N":
                family = parts[0]
                if parts.count > 1 { given = parts[1] }
            case "NICKNAME": nickname = value
            case "ORG": org = parts[0]
            case "TEL": phones.append(ContactCard.Field(label: labelFromParams(keyPart), value: value))
            case "EMAIL": emails.append(ContactCard.Field(label: labelFromParams(keyPart), value: value))
            case "NOTE": notes = value
            case "ADR":
                func part(_ index: Int) -> String { index < parts.count ? parts[index] : "" }
                // A box or flat number goes with the street, so nothing in the file is dropped.
                addresses.append(ContactCard.Address(
                    label: labelFromParams(keyPart), street: [part(0), part(1), part(2)].filter { !$0.isEmpty }.joined(separator: "\n"),
                    city: part(3), region: part(4), postcode: part(5), country: part(6)
                ))
            case "BDAY": birthday = readBirthday(value)
            default: break
            }
        }
        return cards
    }
}
