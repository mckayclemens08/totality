import Foundation

/// How an event's lines are written into a chat message, so the person who gets it can add it to a calendar.
public enum EventMessageText {
    /// The zone as people write it, such as MST. An event that crosses a clock change names the place instead,
    /// because one short name can't be right for both its ends.
    public static func zone(_ zone: TimeZone, from start: Date, to end: Date) -> String {
        guard zone.secondsFromGMT(for: start) == zone.secondsFromGMT(for: end) else { return zone.identifier }
        return zone.abbreviation(for: start) ?? zone.identifier
    }

    /// One line, whatever was typed: each part of an event is read back by its line.
    public static func line(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
