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
