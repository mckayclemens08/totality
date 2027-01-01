import Foundation
import TotalityCore
import UniformTypeIdentifiers

/// Writes UTF-8 plain text and optional HTML as quoted-printable MIME parts, with any attachments
/// alongside as base64. Lines end in CRLF, every header line stays under 998 bytes, and no value the
/// person typed can end a header early or start a new one.
public enum MailWriter {
    /// Count MIME bytes without loading or base64-encoding the attachment bodies.
    static func attachmentBudget(
        in draft: MailDraft, fromAddress: String, name: String, mimeType: String, limit: Int = MailDraft.maxBytes
    ) -> Int {
        var headersOnly = draft
        let lengths = draft.attachments.map { $0.data.count }
        headersOnly.attachments = draft.attachments.map { .init(name: $0.name, mimeType: $0.mimeType, data: Data()) }
        headersOnly.attachments.append(.init(name: name, mimeType: mimeType, data: Data()))
        let overhead = write(headersOnly, fromAddress: fromAddress, message: UUID(), date: Date(), keepingBcc: true).count
        let existing = lengths.reduce(0) { $0 + base64Size($1) }
        let available = limit - overhead - existing
        guard available >= 0 else { return -1 }
        // Each group of three bytes is four characters, with CRLF between wrapped lines.
        let fullLines = available / 78
        let groups = fullLines * 19 + (available % 78) / 4
        return groups * 3
    }

    private static func base64Size(_ bytes: Int) -> Int {
        let characters = ((bytes + 2) / 3) * 4
        return characters + 2 * (max(0, characters - 1) / 76)
    }

    /// `message` names the message in its `Message-ID`, so a reply can point back at it. Bcc is written
    /// only into your own Sent copy (`keepingBcc`), never into what's delivered.
    public static func write(
        _ draft: MailDraft, from username: String, message: UUID, date: Date, keepingBcc: Bool = false, timeZone: TimeZone = .current
    ) -> Data {
        write(draft, fromAddress: MailDomain.address(for: username), message: message, date: date, keepingBcc: keepingBcc, timeZone: timeZone)
    }

    /// From an outside account's own address, to go through its provider.
    public static func write(
        _ draft: MailDraft, fromAddress: String, message: UUID, date: Date, keepingBcc: Bool = false, timeZone: TimeZone = .current
    ) -> Data {
        var headers: [String] = []
        headers.append("From: " + address(MailAddress(address: fromAddress)))
        if !draft.to.isEmpty { headers.append(addressField("To", draft.to)) }
        if !draft.cc.isEmpty { headers.append(addressField("Cc", draft.cc)) }
        if keepingBcc, !draft.bcc.isEmpty { headers.append(addressField("Bcc", draft.bcc)) }
        headers.append("Subject: " + encoded(oneLine(draft.subject)))
        headers.append("Date: " + rfc5322Date(date, timeZone: timeZone))
        headers.append("Message-ID: " + messageID(message))
        if let origin = draft.origin, origin.kind == .reply, let answered = origin.messageID.flatMap(cleanID) {
            headers.append("In-Reply-To: <\(answered)>")
            let thread = (origin.references.compactMap(cleanID) + [answered]).reduce(into: [String]()) { list, id in
                if !list.contains(id) { list.append(id) }
            }
            headers.append("References: " + thread.map { "<\($0)>" }.joined(separator: "\r\n "))
        }
        headers.append("MIME-Version: 1.0")

        let plain = "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
            + quotedPrintable(draft.body, protectMarkup: true) + "\r\n"
        var others: [String] = []
        if let html = MailHTMLWriter.render(draft.body) {
            others.append("Content-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
                + quotedPrintable(html) + "\r\n")
        }
        // Gmail and Outlook show their Yes and No only for a calendar part of the message that says its method.
        for attachment in draft.attachments {
            guard let method = calendarMethod(attachment) else { continue }
            others.append("Content-Type: \(calendarType(method))\r\nContent-Transfer-Encoding: base64\r\n\r\n"
                + base64(attachment.data) + "\r\n")
        }
        let body: String
        if others.isEmpty {
            body = plain
        } else {
            let alt = "totality-alt-" + message.uuidString.lowercased()
            body = "Content-Type: multipart/alternative; boundary=\"\(alt)\"\r\n\r\n"
                + ([plain] + others).map { "--\(alt)\r\n" + $0 }.joined() + "--\(alt)--\r\n"
        }
        var out = headers.joined(separator: "\r\n") + "\r\n"
        guard !draft.attachments.isEmpty else { return Data((out + body).utf8) }
        let boundary = "totality-" + message.uuidString.lowercased()
        out += "Content-Type: multipart/mixed; boundary=\"\(boundary)\"\r\n\r\n"
        out += "--\(boundary)\r\n" + body
        for attachment in draft.attachments {
            out += "--\(boundary)\r\n"
            let type = calendarMethod(attachment).map(calendarType) ?? mimeType(attachment)
            out += "Content-Type: \(type);\r\n" + parameter("name", attachment.name) + "\r\n"
            out += "Content-Disposition: attachment;\r\n" + parameter("filename", attachment.name) + "\r\n"
            out += "Content-Transfer-Encoding: base64\r\n\r\n"
            out += base64(attachment.data)
            out += "\r\n"
        }
        out += "--\(boundary)--\r\n"
        return Data(out.utf8)
    }

    private static func base64(_ data: Data) -> String {
        data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
    }

    /// The method, when this attachment is an invitation or an answer to one.
    static func calendarMethod(_ attachment: MailDraftAttachment) -> String? {
        let parts = attachment.mimeType.lowercased().split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.first == "text/calendar", let named = parts.first(where: { $0.hasPrefix("method=") }) else { return nil }
        let method = named.dropFirst(7).uppercased()
        return ["REQUEST", "REPLY", "CANCEL"].contains(method) ? method : nil
    }

    static func calendarType(_ method: String) -> String {
        "text/calendar; method=\(method); charset=UTF-8"
    }

    public static func messageID(_ message: UUID) -> String {
        "<\(message.uuidString.lowercased())@\(MailDomain.name)>"
    }

    // MARK: Headers

    /// Line breaks and other controls would end a header and start another, so they become spaces.
    static func oneLine(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? " " : $0 }))
    }

    /// Printable ASCII stays as it is. Anything else becomes RFC 2047 encoded words, split between
    /// characters, never inside one, and short enough that each fits on its own line.
    static func encoded(_ value: String) -> String {
        if value.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }), value.utf8.count <= 900 { return value }
        var words: [Data] = []
        var chunk = Data()
        for character in value {
            let bytes = Data(String(character).utf8)
            if chunk.count + bytes.count > 45, !chunk.isEmpty {
                words.append(chunk)
                chunk = Data()
            }
            chunk += bytes
        }
        if !chunk.isEmpty { words.append(chunk) }
        return words.map { "=?UTF-8?B?\($0.base64EncodedString())?=" }.joined(separator: "\r\n ")
    }

    private static func addressField(_ name: String, _ list: [MailAddress]) -> String {
        "\(name): " + list.map(address).joined(separator: ",\r\n ")
    }

    static func address(_ address: MailAddress) -> String {
        let bare = oneLine(address.address).trimmingCharacters(in: .whitespaces)
        let name = oneLine(address.name).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.lowercased() != bare.lowercased() else { return bare }
        if name.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) }) {
            let escaped = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\" <\(bare)>"
        }
        return "\(encoded(name)) <\(bare)>"
    }

    static func cleanID(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
        guard !trimmed.isEmpty, trimmed.count <= 250,
              trimmed.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) && $0 != "<" && $0 != ">" })
        else { return nil }
        return trimmed
    }

    static func rfc5322Date(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }

    /// RFC 2231, so any name survives: plain when it's simple ASCII, or UTF-8 percent-encoded in
    /// sections short enough to keep every line well under the limit.
    static func parameter(_ name: String, _ value: String) -> String {
        let clean = oneLine(value)
        if !clean.isEmpty, clean.count <= 60,
           clean.unicodeScalars.allSatisfy({ (0x20...0x7E).contains($0.value) && $0 != "\"" && $0 != "\\" }) {
            return " \(name)=\"\(clean)\""
        }
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$&+-.^_`|~".utf8)
        var pieces: [String] = []
        var current = ""
        for byte in clean.utf8 {
            let token = allowed.contains(byte) ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
            if current.count + token.count > 60 {
                pieces.append(current)
                current = ""
            }
            current += token
        }
        pieces.append(current)
        if pieces.count == 1 { return " \(name)*=utf-8''\(pieces[0])" }
        return pieces.enumerated().map { index, piece in
            " \(name)*\(index)*=" + (index == 0 ? "utf-8''" : "") + piece
        }.joined(separator: ";\r\n")
    }

    static func mimeType(_ attachment: MailDraftAttachment) -> String {
        if calendarMethod(attachment) != nil { return "text/calendar" }
        let given = attachment.mimeType.lowercased()
        let parts = given.split(separator: "/", omittingEmptySubsequences: false)
        let token = Set("abcdefghijklmnopqrstuvwxyz0123456789!#$&-^_.+".utf8)
        if parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy(token.contains) }) { return given }
        return UTType(filenameExtension: (attachment.name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    // MARK: Body

    /// Lines end in CRLF and stay within 76 characters, with soft breaks where a line runs longer.
    /// Spaces at the end of a line, a leading dot, and a leading "From " are encoded, so nothing on the
    /// way can change them.
    static func quotedPrintable(_ text: String, protectMarkup: Bool = false) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { line -> String in
            let bytes = Array(line.utf8)
            var out = ""
            var width = 0
            for (index, byte) in bytes.enumerated() {
                let isLast = index == bytes.count - 1
                let literal: Bool
                switch byte {
                case 0x20, 0x09: literal = !isLast
                case 0x3D: literal = false
                case 0x3C where protectMarkup: literal = false
                case 0x2E where index == 0: literal = false
                case 0x46 where index == 0 && bytes.starts(with: Array("From ".utf8)): literal = false
                case 0x21...0x7E: literal = true
                default: literal = false
                }
                let token = literal ? String(UnicodeScalar(byte)) : String(format: "=%02X", byte)
                if width + token.count > 75 {
                    out += "=\r\n"
                    width = 0
                }
                out += token
                width += token.count
            }
            return out
        }.joined(separator: "\r\n")
    }
}

/// Converts simple Markdown-like formatting written in the mail composer into sanitized HTML for
/// `multipart/alternative` email alongside the plain-text fallback (MAIL-08 / GAP-17).
/// Returns `nil` when the message has no formatting so plain emails remain single-part `text/plain`.
enum MailHTMLWriter {
    static func render(_ plain: String) -> String? {
        guard hasFormatting(plain) else { return nil }
        let normalized = plain.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var htmlParts: [String] = []
        var inList = false

        func closeList() {
            if inList {
                htmlParts.append("</ul>")
                inList = false
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                if !inList {
                    htmlParts.append("<ul>")
                    inList = true
                }
                let item = String(trimmed.dropFirst(2))
                htmlParts.append("<li>\(inline(item))</li>")
            } else if trimmed.hasPrefix("> ") {
                closeList()
                let quote = String(trimmed.dropFirst(2))
                htmlParts.append("<blockquote>\(inline(quote))</blockquote>")
            } else if trimmed.isEmpty {
                closeList()
                htmlParts.append("<br>")
            } else {
                closeList()
                htmlParts.append("<p>\(inline(line))</p>")
            }
        }
        closeList()
        return "<!doctype html><html><body>\(htmlParts.joined(separator: "\n"))</body></html>"
    }

    private static func hasFormatting(_ text: String) -> Bool {
        text.range(of: #"\*[^*\r\n]+\*"#, options: .regularExpression) != nil
            || text.contains("\n- ")
            || text.hasPrefix("- ")
            || text.contains("\n* ")
            || text.hasPrefix("* ")
            || text.contains("\n> ")
            || text.hasPrefix("> ")
            || (text.contains("](") && text.contains("["))
    }

    private static func escape(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func inline(_ raw: String) -> String {
        // Never run emphasis replacements over generated href attributes.
        guard let links = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(((?:https?://|mailto:)[^)\s]+)\)"#) else {
            return emphasis(raw)
        }
        let source = raw as NSString
        var cursor = 0
        var result = ""
        for match in links.matches(in: raw, range: NSRange(location: 0, length: source.length)) {
            result += emphasis(source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            let url = escape(source.substring(with: match.range(at: 2)))
            let label = emphasis(source.substring(with: match.range(at: 1)))
            result += "<a href=\"\(url)\">\(label)</a>"
            cursor = NSMaxRange(match.range)
        }
        return result + emphasis(source.substring(from: cursor))
    }

    private static func emphasis(_ raw: String) -> String {
        var out = escape(raw)
        // **bold**
        out = out.replacingOccurrences(
            of: #"\*\*([^*]+)\*\*"#,
            with: "<strong>$1</strong>",
            options: .regularExpression
        )
        // *italic*
        out = out.replacingOccurrences(
            of: #"(?<!\*)\*([^*]+)\*(?!\*)"#,
            with: "<em>$1</em>",
            options: .regularExpression
        )
        return out
    }
}
