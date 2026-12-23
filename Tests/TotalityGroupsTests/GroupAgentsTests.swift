import Foundation
import Testing
import TotalityCore
@testable import TotalityGroups

private let base = Date(timeIntervalSinceReferenceDate: 900 * 1_200_000)
private func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
private func span(_ from: Double, _ to: Double) -> DateInterval { DateInterval(start: at(from), end: at(to)) }

struct GroupAgentsTests {
    @MainActor @Test func reviewParticipantsAndZone() {
        #expect(GroupsModel.participants("@Priya, Jordan and @priya") == ["priya", "jordan"])
        #expect(AgentText.window(span(0, 30)).hasSuffix(TimeZone.current.abbreviation(for: span(0, 30).start) ?? ""))
        #expect(AgentText.slot(span(0, 30)).hasSuffix(TimeZone.current.abbreviation(for: span(0, 30).start) ?? ""))
    }

    let id = UUID()
    let roles = SharedRoomEvent.roles(["ana": 50, "priya": 50, "jordan": 50, "lee": 10, "mo": 75])

    private func post(_ p: AgentPost, _ sender: String, at date: Date = base.addingTimeInterval(-3600)) throws -> SharedRoomEvent {
        .post(id: UUID().uuidString, sender: sender, date: date, body: try p.encoded())
    }

    private func read(_ events: [SharedRoomEvent]) -> AgentBoard {
        AgentBoard.reading(SharedRoomHistory(events: [roles] + events, members: [], isEncrypted: true))
    }

    private var request: AgentPost {
        AgentPost.request(id: id, title: "Launch review", start: at(0), end: at(240), minutes: 30, to: ["priya", "jordan"])
    }

    @Test func postsAreCheckedAndCalendarPostsStayApart() throws {
        let body = try request.encoded()
        #expect(AgentPost.decode(body) == request)
        #expect(CalendarPost.decode(body) == nil)
        let event = CalendarPost(kind: .event, id: id, title: "Review", start: at(0), end: at(60), allDay: false, askAnswers: true)
        #expect(AgentPost.decode(try event.encoded()) == nil)
        func refused(_ change: (inout AgentPost) -> Void) {
            var copy = request
            change(&copy)
            #expect(throws: (any Error).self) { try copy.encoded() }
        }
        refused { $0.end = $0.start }
        refused { $0.minutes = 300; $0.end = at(60) }
        refused { $0.end = at(15 * 24 * 60) }
        refused { $0.to = [] }
        refused { $0.to = ["priya", "priya"] }
        refused { $0.to = (0...20).map { "p\($0)" } }
        refused { $0.title = String(repeating: "a", count: 121) }
        refused { $0.busy = [] }
        var reply = AgentPost(kind: .fbReply, id: id, busy: (0...200).map { AgentPost.Span(start: at(Double($0)), end: at(Double($0) + 1)) })
        #expect(throws: (any Error).self) { try reply.encoded() }
        reply.busy = [AgentPost.Span(start: at(10), end: at(5))]
        #expect(throws: (any Error).self) { try reply.encoded() }
    }

    @Test func onlyThoseAskedAnswerOnceAndOnlyInsideTheWindow() throws {
        let busy = AgentPost(kind: .fbReply, id: id, busy: [
            AgentPost.Span(start: at(-120), end: at(60)), AgentPost.Span(start: at(200), end: at(400)),
        ])
        let board = read(try [
            post(request, "ana"),
            post(AgentPost(kind: .fbReply, id: id, busy: []), "mo"),
            post(AgentPost(kind: .fbReply, id: id, busy: []), "lee"),
            post(busy, "priya"),
            post(AgentPost(kind: .fbDecline, id: id), "priya"),
            post(AgentPost(kind: .fbDecline, id: id), "jordan"),
            post(AgentPost(kind: .fbCancel, id: id), "priya"),
        ])
        let job = try #require(board.jobs[id])
        #expect(board.enabled)
        #expect(job.author == "ana")
        #expect(job.replies.keys.sorted() == ["priya"])
        #expect(job.replies["priya"] == [span(0, 60), span(200, 240)])
        #expect(job.declined == ["jordan"])
        #expect(!job.cancelled)
        #expect(job.waiting.isEmpty)
    }

    @Test func guestsCantAskAndLateRepliesDontCount() throws {
        var guestRequest = request
        guestRequest.id = UUID()
        let board = read(try [
            post(guestRequest, "lee"),
            post(request, "ana"),
            post(AgentPost(kind: .fbReply, id: id, busy: []), "priya", at: at(5)),
            post(AgentPost(kind: .fbDone, id: id, slot: at(500)), "ana"),
            post(AgentPost(kind: .fbDone, id: id, slot: at(30)), "jordan"),
        ])
        #expect(board.jobs.count == 1)
        let job = try #require(board.jobs[id])
        #expect(job.replies.isEmpty)
        #expect(job.invited == nil)
        let done = read(try [post(request, "ana"), post(AgentPost(kind: .fbDone, id: id, slot: at(30)), "ana"),
                             post(AgentPost(kind: .fbCancel, id: id), "ana")])
        #expect(done.jobs[id]?.invited == at(30))
        #expect(done.jobs[id]?.cancelled == false)
    }

    @Test func firstOpeningSkipsEveryonesBusyTimes() {
        let window = span(0, 240)
        #expect(FreeBusy.firstOpening(in: window, minutes: 30, busy: [span(0, 60), span(50, 150)]) == span(150, 180))
        #expect(FreeBusy.firstOpening(in: window, minutes: 30, busy: [span(0, 61)]) == span(75, 105))
        #expect(FreeBusy.firstOpening(in: window, minutes: 30, busy: [span(0, 220)]) == nil)
        #expect(FreeBusy.free(in: window, busy: [span(30, 60), span(-10, 10)]) == [span(10, 30), span(60, 240)])
        #expect(FreeBusy.describe(free: [window], window: window) == "Free for all of the requested time.")
        #expect(FreeBusy.describe(free: [], window: window) == "Busy for all of the requested time.")
    }

    @Test func writtenUpdatesTakeOneApprovedReplyEachFromThoseAsked() throws {
        let asked = base.addingTimeInterval(-3600)
        let question = AgentPost(kind: .upRequest, id: id, end: asked.addingTimeInterval(7 * 86_400), to: ["priya", "jordan"],
                                 text: "What changed this week?")
        #expect(AgentPost.decode(try question.encoded()) == question)
        var long = question
        long.text = String(repeating: "a", count: AgentPost.maxQuestion + 1)
        #expect(throws: (any Error).self) { try long.encoded() }
        var tooLate = question
        tooLate.end = asked.addingTimeInterval(15 * 86_400)
        let board = read(try [
            post(question, "ana", at: asked),
            post(AgentPost(kind: .upReply, id: id, text: "Not asked"), "mo", at: asked),
            post(AgentPost(kind: .upReply, id: id, text: "The mobile proofs are ready for review."), "priya", at: asked),
            post(AgentPost(kind: .upReply, id: id, text: "Changed my mind"), "priya", at: asked),
            post(AgentPost(kind: .upDecline, id: id), "jordan", at: asked),
        ])
        let job = try #require(board.updates[id])
        #expect(job.answers == ["priya": "The mobile proofs are ready for review."])
        #expect(job.declined == ["jordan"])
        #expect(job.waiting.isEmpty)
        let other = UUID()
        var late = tooLate
        late.id = other
        let rejected = read(try [post(late, "ana", at: asked)])
        #expect(rejected.updates[other] == nil)
        let afterDue = read(try [
            post(question, "ana", at: asked),
            post(AgentPost(kind: .upReply, id: id, text: "Too late"), "priya", at: asked.addingTimeInterval(8 * 86_400)),
        ])
        #expect(afterDue.updates[id]?.answers.isEmpty == true)
        let cancelled = read(try [
            post(question, "ana", at: asked),
            post(AgentPost(kind: .upCancel, id: id), "priya", at: asked),
            post(AgentPost(kind: .upCancel, id: id), "ana", at: asked),
        ])
        #expect(cancelled.updates[id]?.cancelled == true)
    }
}
