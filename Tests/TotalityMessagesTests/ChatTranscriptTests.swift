import Foundation
import Testing
@testable import TotalityMessages

@Suite struct ChatTranscriptTests {
    private let midnightUTC = Date(timeIntervalSince1970: 1_767_225_600)

    @Test func dayHeadingsFollowTheLocalCalendar() {
        let before = message("Before midnight", at: midnightUTC.addingTimeInterval(-60))
        let after = message("After midnight", at: midnightUTC)
        let utc = calendar(offset: 0)
        let mountainTime = calendar(offset: -7 * 60 * 60)

        #expect(ChatTranscript.startsDay(before, after: nil, calendar: utc))
        #expect(ChatTranscript.startsDay(after, after: before, calendar: utc))
        #expect(!ChatTranscript.startsDay(after, after: before, calendar: mountainTime))
    }

    @Test func consecutiveBubblesJoinOnlyForTheSameSenderOnTheSameDay() {
        let utc = calendar(offset: 0)
        let first = message("See you at the trailhead", at: midnightUTC)
        let second = message("I'll bring breakfast", at: midnightUTC.addingTimeInterval(60))
        let reply = message("Sounds good", sender: "carter", at: second.time)
        let nextDay = message("Thanks for yesterday", at: midnightUTC.addingTimeInterval(24 * 60 * 60))

        #expect(ChatTranscript.sameRun(first, second, calendar: utc))
        #expect(!ChatTranscript.sameRun(second, reply, calendar: utc))
        #expect(!ChatTranscript.sameRun(second, nextDay, calendar: utc))
        #expect(!ChatTranscript.sameRun(nil, first, calendar: utc))
        #expect(!ChatTranscript.sameRun(second, nil, calendar: utc))
    }

    @Test func aMessageAfterANoticeStillNamesItsSender() {
        let notice = ChatMessage(
            id: "before-joining", sender: "ana", body: LockedMessage.beforeYouJoined, isOwn: false,
            time: midnightUTC, kind: .onceNotice(.beforeYouJoined), canReply: false
        )
        let first = message("See you at the trailhead", at: midnightUTC.addingTimeInterval(60))
        #expect(!ChatTranscript.sameRun(notice, first, calendar: calendar(offset: 0)))
    }

    @Test func onlyPlainWordsInARowSitCloseTogether() {
        let utc = calendar(offset: 0)
        let first = message("See you at the trailhead", at: midnightUTC)
        let second = message("Bring layers", at: midnightUTC.addingTimeInterval(60))
        var voice = message("", at: second.time)
        voice.attachmentName = "voice-note.m4a"
        let photo = ChatMessage(id: "p", sender: "ana", body: "Photo", isOwn: false, time: second.time,
                                kind: .photo(width: 4, height: 3))

        #expect(ChatTranscript.groups(first, second, calendar: utc))
        #expect(!ChatTranscript.groups(first, voice, calendar: utc))
        #expect(!ChatTranscript.groups(voice, second, calendar: utc))
        #expect(!ChatTranscript.groups(photo, second, calendar: utc))
        #expect(!ChatTranscript.groups(first, message("Ok", sender: "carter", at: second.time), calendar: utc))
        #expect(!ChatTranscript.groups(nil, first, calendar: utc))
        #expect(ChatTranscript.gap(grouped: true) < ChatTranscript.gap(grouped: false))
    }

    private func calendar(offset: Int) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: offset)!
        return calendar
    }

    private func message(_ body: String, sender: String = "ana", at time: Date) -> ChatMessage {
        ChatMessage(id: body, sender: sender, body: body, isOwn: false, time: time)
    }
}
