import Foundation
import TotalityUI
import TotalityCore

enum ChatTranscript {
    nonisolated static func startsDay(_ message: ChatMessage, after previous: ChatMessage?, calendar: Calendar) -> Bool {
        guard let previous else { return true }
        return !calendar.isDate(previous.time, inSameDayAs: message.time)
    }

    /// The calls that go after `message` and before `next`, oldest first. The newest message takes every call since;
    /// the leading interval keeps earlier calls visible even when older messages have disappeared.
    nonisolated static func calls(_ calls: [ChatCallRow], after message: ChatMessage?, before next: ChatMessage?) -> [ChatCallRow] {
        calls.filter { call in
            (message.map { $0.time <= call.at } ?? true) && (next.map { call.at < $0.time } ?? true)
        }.sorted { $0.at < $1.at }
    }

    nonisolated static func sameRun(_ first: ChatMessage?, _ second: ChatMessage?, calendar: Calendar) -> Bool {
        guard let first, let second else { return false }
        // A notice carries a sender, but it isn't one of their messages, so the next one still names them.
        guard !first.isOnceNotice, !second.isOnceNotice else { return false }
        return first.sender == second.sender && first.isOwn == second.isOwn
            && !startsDay(second, after: first, calendar: calendar)
    }

    /// Only plain words sent one after another sit close together. Everything else gets the same even gap.
    nonisolated static func groups(_ first: ChatMessage?, _ second: ChatMessage?, calendar: Calendar) -> Bool {
        guard let first, let second, sameRun(first, second, calendar: calendar) else { return false }
        return [first, second].allSatisfy {
            $0.kind == .text && $0.attachmentName == nil && !$0.viewOnce && SharedContentLink.parse($0.body) == nil
        }
    }

    nonisolated static func gap(grouped: Bool) -> CGFloat { grouped ? Space.s1 : Metric.tileGap }
}

/// Matrix sync omits room_id for events already scoped to a room. Check any explicit
/// room, and bind the SDK's aggregated edit to the original server event.
public enum MatrixTextEdit {
    private static func object(_ json: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
    }

    public static func sender(_ json: String) -> String? { object(json)?["sender"] as? String }

    public static func target(_ json: String) -> String? {
        guard let content = object(json)?["content"] as? [String: Any],
              let relation = content["m.relates_to"] as? [String: Any],
              relation["rel_type"] as? String == "m.replace" else { return nil }
        return relation["event_id"] as? String
    }

    public static func isReplacement(_ data: Data) -> Bool {
        let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let content = raw?["content"] as? [String: Any]
        return (content?["m.relates_to"] as? [String: Any])?["rel_type"] as? String == "m.replace"
    }

    public static func body(original: String, replacements: [String], room: String, event: String,
                            sender: String) -> (text: String, edited: Bool)? {
        func matches(_ raw: [String: Any]) -> Bool {
            raw["type"] as? String == "m.room.message" && raw["sender"] as? String == sender
                && (raw["unsigned"] as? [String: Any])?["redacted_because"] == nil
                && (raw["room_id"] == nil || raw["room_id"] as? String == room)
        }
        guard let source = object(original), matches(source), source["event_id"] as? String == event,
              let content = source["content"] as? [String: Any], content["msgtype"] as? String == "m.text",
              (content["m.relates_to"] as? [String: Any])?["rel_type"] as? String != "m.replace",
              let initial = content["body"] as? String else { return nil }
        var best: (time: UInt64, id: String, text: String)?
        for json in replacements {
            guard let raw = object(json), matches(raw),
                  let id = raw["event_id"] as? String, id.hasPrefix("$"), id != event,
                  let number = raw["origin_server_ts"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(), let time = UInt64(number.stringValue),
                  let edit = raw["content"] as? [String: Any], edit["msgtype"] as? String == "m.text",
                  let relation = edit["m.relates_to"] as? [String: Any],
                  relation["rel_type"] as? String == "m.replace", relation["event_id"] as? String == event,
                  // A relation nested in the new content is ignored, as the Matrix spec says.
                  let new = edit["m.new_content"] as? [String: Any], new["msgtype"] as? String == "m.text",
                  let text = new["body"] as? String else { continue }
            if let best, (time, id) <= (best.time, best.id) { continue }
            best = (time, id, text)
        }
        var body = best?.text ?? initial
        // Matrix legacy reply fallbacks duplicate the original in the plain body.
        if (content["m.relates_to"] as? [String: Any])?["m.in_reply_to"] != nil, body.hasPrefix("> ") {
            while body.hasPrefix("> "), let newline = body.firstIndex(of: "\n") {
                body.removeSubrange(...newline)
            }
            if body.hasPrefix("\n") { body.removeFirst() }
        }
        return (body, best != nil)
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
            guard let event = message.replyTo?.eventID else { return message }
            var copy = message
            if let target = targets[event], target.kind != .deleted {
                copy.replyTo = ReplyPreview(sender: target.sender, text: target.body, eventID: event)
            } else if !loaded.contains(event) {
                copy.replyTo = ReplyPreview(sender: "", text: "Original message unavailable", eventID: event)
            } else {
                copy.replyTo = nil
            }
            return copy
        }
    }
}
