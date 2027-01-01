import TotalityCore

/// What a send that was approved in Ask came to. Anything that reached someone, or may have, is closed:
/// trying again would send it to them twice. It throws, which leaves the card with Try again, only when
/// nobody got it.
public enum AskSendReport {
    public enum Arrival: Sendable, Equatable { case reached, maybe, offline, missed }

    public static let openedInSocial = "Approved · opened in Social"
    public static let sent = "Approved · sent"
    public static let maybeSent = "Approved · may have sent"
    public static let waiting = "Approved · waiting in the Outbox"

    public static func mail(_ people: [(address: String, arrival: Arrival)]) throws -> AIExecution {
        let missed = people.filter { $0.arrival == .offline || $0.arrival == .missed }
        let unsure = people.filter { $0.arrival == .maybe }.map(\.address)
        guard people.contains(where: { $0.arrival == .reached || $0.arrival == .maybe }) else {
            if missed.allSatisfy({ $0.arrival == .offline }) {
                throw AISourceBridgeError.failed("You’re offline, so it wasn’t sent.")
            }
            let who = missed.map(\.address).joined(separator: ", ")
            throw AISourceBridgeError.failed("Mail didn’t send it to \(who). Open Mail to see why.")
        }
        var notes: [String] = []
        if !missed.isEmpty { notes.append("Not to \(missed.map(\.address).joined(separator: ", "))") }
        if !unsure.isEmpty { notes.append("May have sent to \(unsure.joined(separator: ", ")). Check Mail before sending again.") }
        let reached = people.contains { $0.arrival == .reached }
        return AIExecution(result: reached ? sent : maybeSent,
                           note: notes.isEmpty ? nil : notes.joined(separator: "\n"),
                           opens: notes.isEmpty ? nil : .mail)
    }

    public static func message(mayHaveSent: Bool) -> AIExecution {
        mayHaveSent ? AIExecution(result: maybeSent, note: "Check the chat before sending again.", opens: .messages)
                    : AIExecution(result: sent)
    }

    /// `unconfirmed` are photos that may have gone. `problem` is the sender's words for what didn't.
    public static func photos(sent count: Int, unconfirmed: Int, of total: Int, problem: String?) throws -> AIExecution {
        if count == 0, unconfirmed == 0, let problem { throw AISourceBridgeError.failed(problem) }
        guard unconfirmed > 0 else {
            guard let problem else { return AIExecution(result: sent) }
            return AIExecution(result: "Approved · \(count) of \(total) sent", note: problem, opens: .messages)
        }
        let left = max(total - count - unconfirmed, 0)
        var words = ["\(unconfirmed) of \(total) may have been sent."]
        if left > 0 { words.append("\(left) of \(total) not sent.") }
        words.append("Check the chat before sending again.")
        return AIExecution(result: count > 0 ? "Approved · \(count) of \(total) sent" : maybeSent,
                           note: words.joined(separator: " "), opens: .messages)
    }
}
