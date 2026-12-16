import Foundation

enum ChatTranscript {
    nonisolated static func startsDay(_ message: ChatMessage, after previous: ChatMessage?, calendar: Calendar) -> Bool {
        guard let previous else { return true }
        return !calendar.isDate(previous.time, inSameDayAs: message.time)
    }

    nonisolated static func sameRun(_ first: ChatMessage?, _ second: ChatMessage?, calendar: Calendar) -> Bool {
        guard let first, let second else { return false }
        return first.sender == second.sender && first.isOwn == second.isOwn
            && !startsDay(second, after: first, calendar: calendar)
    }
}

/// Matrix sync omits room_id for events already scoped to a room. Check any explicit
/// room, and bind the SDK's aggregated edit to the original server event.
public enum MatrixTextEdit {
    public static func body(original: String, replacement: String?, room: String, event: String,
                            sender: String) -> (text: String, edited: Bool)? {
        func object(_ json: String) -> [String: Any]? {
            try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        }
        func matches(_ raw: [String: Any]) -> Bool {
            raw["type"] as? String == "m.room.message" && raw["sender"] as? String == sender
                && (raw["room_id"] == nil || raw["room_id"] as? String == room)
        }
        guard let source = object(original), matches(source), source["event_id"] as? String == event,
              let content = source["content"] as? [String: Any], content["msgtype"] as? String == "m.text",
              let initial = content["body"] as? String else { return nil }
        guard let raw = replacement.flatMap(object), matches(raw),
              let edit = raw["content"] as? [String: Any],
              edit["msgtype"] as? String == "m.text",
              let relation = edit["m.relates_to"] as? [String: Any],
              relation["rel_type"] as? String == "m.replace", relation["event_id"] as? String == event,
              let new = edit["m.new_content"] as? [String: Any], new["msgtype"] as? String == "m.text",
              let text = new["body"] as? String else { return (initial, false) }
        return (text, true)
    }
}

extension ChatTranscript {
    static func refreshQuotes(_ visible: [ChatMessage], all: [ChatMessage]) -> [ChatMessage] {
        guard visible.contains(where: { $0.replyTo?.eventID != nil }) else { return visible }
        var targets: [String: ChatMessage] = [:]
        for message in visible {
            if let event = message.matrixEventID { targets[event] = message }
        }
        let loaded = Set(all.compactMap(\.matrixEventID))
        return visible.map { message in
            guard let event = message.replyTo?.eventID, loaded.contains(event) else { return message }
            var copy = message
            if let target = targets[event], target.kind != .deleted {
                copy.replyTo = ReplyPreview(sender: target.sender, text: target.body, eventID: event)
            } else {
                copy.replyTo = nil
            }
            return copy
        }
    }
}
