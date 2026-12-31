import Foundation
import Testing
import TotalityCore
@testable import TotalityCalendar

private let clientID = "204117362514-q4f8kd2lmz0x7r1t9vbn3c6hwyas5pe0.apps.googleusercontent.com"
private let me = "mckay.clemens@gmail.com"
private let denver = TimeZone(identifier: "America/Denver")!

private func at(_ month: Int, _ day: Int, _ hour: Int = 9, _ minute: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = denver
    return calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
}

/// Fails chosen writes, so a split can be stopped half way.
private final class FlakyBlobs: BlobStore, @unchecked Sendable {
    let base = MemoryBlobs()
    private let lock = NSLock()
    private var left: Int?
    /// Lets this many writes through, then fails every one until cleared.
    func fail(after writes: Int?) { lock.withLock { left = writes } }
    func read(_ name: String) throws -> Data? { try base.read(name) }
    func write(_ data: Data, as name: String) throws {
        try lock.withLock {
            guard let n = left else { return }
            if n == 0 { throw CocoaError(.fileWriteUnknown) }
            left = n - 1
        }
        try base.write(data, as: name)
    }
    func delete(_ name: String) throws { try base.delete(name) }
    func names() throws -> [String] { try base.names() }
}

@MainActor
@Suite struct OwnSeriesTests {
    private let blobs = FlakyBlobs()

    private func make() throws -> (CalendarModel, CalendarVault) {
        let vault = CalendarVault(store: blobs, rootKey: try .generate())
        let model = CalendarModel(
            vault: vault, devices: FakeDevices(), reminders: FakeReminders(), display: Dates.calendar("America/Denver"),
            defaults: UserDefaults(suiteName: "totality.tests.\(UUID().uuidString)")!, now: { at(10, 28, 8) }
        )
        return (model, vault)
    }

    /// Weekly at 9, across the end of daylight saving on November 1.
    private func weekly(_ vault: CalendarVault) async throws -> CalendarEvent {
        let event = CalendarEvent(
            title: "Lab", start: at(10, 14), end: at(10, 14, 10), timeZoneID: denver.identifier,
            repeatRule: RepeatRule(frequency: .weekly)
        )
        try await vault.save(event)
        return event
    }

    private func starts(_ vault: CalendarVault) async throws -> [Date] {
        let display = Dates.calendar("America/Denver")
        return try await vault.list().events.flatMap {
            $0.occurrences(from: CalendarDay(year: 2026, month: 10, day: 1), through: CalendarDay(year: 2026, month: 11, day: 30), in: display)
        }.map(\.start).sorted()
    }

    private func occurrence(_ event: CalendarEvent, _ date: Date) throws -> EventOccurrence {
        let day = CalendarDay(date, in: event.ownCalendar)
        return try #require(event.occurrences(from: day, through: day, in: event.ownCalendar).first)
    }

    @Test func thisAndLaterLeavesEarlierOnesAndKeepsDeletedOnesDeletedThroughDaylightSaving() async throws {
        let (model, vault) = try make()
        var event = try await weekly(vault)
        await model.load()
        await model.delete(try occurrence(event, at(11, 11)), scope: .thisOccurrence)
        event = try await vault.event(event.id)
        let from = try occurrence(event, at(10, 28))
        var draft = model.draft(for: from)
        draft.start = at(10, 28, 11)
        draft.end = at(10, 28, 12)
        #expect(await model.update(from, with: draft, scope: .thisAndLater))
        #expect(try await starts(vault) == [at(10, 14), at(10, 21), at(10, 28, 11), at(11, 4, 11), at(11, 18, 11), at(11, 25, 11)])
    }

    @Test func aSplitThatStoppedHalfWayFinishesWithNoDoubles() async throws {
        let (model, vault) = try make()
        let event = try await weekly(vault)
        await model.load()
        let from = try occurrence(event, at(10, 28))
        var draft = model.draft(for: from)
        draft.title = "Lab B"
        blobs.fail(after: 1)
        #expect(await model.update(from, with: draft, scope: .thisAndLater) == false)
        blobs.fail(after: nil)
        #expect(await model.update(from, with: draft, scope: .thisAndLater))
        let all = try await starts(vault)
        #expect(Set(all).count == all.count)
        #expect(all.count == 7)
        #expect(try await vault.list().events.count == 2)
    }

    @Test func deletingThisAndLaterEndsTheSeriesAndTakesLaterEditedOnes() async throws {
        let (model, vault) = try make()
        var event = try await weekly(vault)
        await model.load()
        for date in [at(10, 21), at(11, 11)] {
            let one = try occurrence(event, date)
            var draft = model.draft(for: one)
            draft.title = "Moved"
            #expect(await model.update(one, with: draft, scope: .thisOccurrence))
            event = try await vault.event(event.id)
        }
        await model.delete(try occurrence(event, at(10, 28)), scope: .thisAndLater)
        #expect(try await starts(vault) == [at(10, 14), at(10, 21)])
        // All takes the edited one too.
        event = try await vault.event(event.id)
        await model.delete(try occurrence(event, at(10, 14)), scope: .allOccurrences)
        #expect(try await starts(vault).isEmpty)
    }

    /// Totality's own changed occurrences are events of their own, so "This and later" can't set them back.
    @Test func thisAndLaterKeepsOwnChangedOnesAsTheyWere() async throws {
        let (model, vault) = try make()
        var event = try await weekly(vault)
        await model.load()
        let one = try occurrence(event, at(11, 11))
        var draft = model.draft(for: one)
        draft.title = "Special"
        #expect(await model.update(one, with: draft, scope: .thisOccurrence))
        event = try await vault.event(event.id)
        let from = try occurrence(event, at(10, 28))
        var later = model.draft(for: from)
        later.title = "Lab B"
        #expect(await model.update(from, with: later, scope: .thisAndLater))
        #expect(try await vault.list().events.filter { $0.title == "Special" }.count == 1)
        let all = try await starts(vault)
        #expect(Set(all).count == all.count)
    }

    @Test func aSeriesChangedElsewhereIsLeftAlone() async throws {
        let (model, vault) = try make()
        let event = try await weekly(vault)
        await model.load()
        let from = try occurrence(event, at(10, 28))
        var newer = event
        newer.title = "Lab, room 2"
        newer.updatedAt = event.updatedAt.addingTimeInterval(5)
        try await vault.save(newer)
        #expect(await model.update(from, with: model.draft(for: from), scope: .thisAndLater) == false)
        await model.delete(from, scope: .thisAndLater)
        #expect(try await vault.list().events == [newer])
    }
}

/// Google with one weekly series, which changes as it's told to.
private final class FakeSeries: GoogleHTTP, @unchecked Sendable {
    private let lock = NSLock()
    var access = "owner"
    var master: [String: Any] = [
        "id": "series01", "etag": "\"m1\"", "summary": "Standup", "recurrence": ["RRULE:FREQ=WEEKLY;BYDAY=WE"],
        "start": ["dateTime": "2026-10-14T09:00:00-06:00", "timeZone": "America/Denver"],
        "end": ["dateTime": "2026-10-14T09:15:00-06:00", "timeZone": "America/Denver"],
    ]
    var instanceTag = "\"i1\""
    var later: [[String: Any]] = []
    var made: [String: [String: Any]] = [:]
    var offline = false
    /// Fails the change that ends the old series.
    var endingFails: Int?
    private(set) var writes: [(method: String, path: String, body: [String: Any])] = []

    var instance: [String: Any] {
        ["id": "series01_20261028T150000Z", "etag": instanceTag, "summary": "Standup", "recurringEventId": "series01",
         "originalStartTime": ["dateTime": "2026-10-28T15:00:00Z"],
         "start": ["dateTime": "2026-10-28T09:00:00-06:00", "timeZone": "America/Denver"],
         "end": ["dateTime": "2026-10-28T09:15:00-06:00", "timeZone": "America/Denver"]]
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        if url == GoogleSignIn.tokenURL { return answer(200, ["access_token": "ya29"]) }
        if url == GoogleSignIn.revokeURL { return answer(200, [:]) }
        if offline { throw URLError(.notConnectedToInternet) }
        let method = request.httpMethod ?? "GET"
        let path = url.path
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return lock.withLock {
            if method != "GET" { writes.append((method, path, body)) }
            if path.hasSuffix("/calendarList") { return answer(200, ["items": [["id": me, "summary": me, "accessRole": access, "primary": true]]]) }
            if path.hasSuffix("/instances") { return answer(200, ["items": later]) }
            if path.hasSuffix("/events") {
                if method == "GET" { return answer(200, ["items": [instance], "nextSyncToken": "s"]) }
                let id = body["id"] as? String ?? "plain"
                if made[id] != nil { return answer(409, [:]) }
                made[id] = body
                return answer(200, ["id": id])
            }
            let id = url.lastPathComponent
            if id == "series01" {
                if method == "GET" { return answer(200, master) }
                if let endingFails { return answer(endingFails, [:]) }
                master.merge(body) { _, new in new }
                return answer(200, master)
            }
            if id.hasPrefix("series01_") { return answer(200, method == "GET" ? instance : [:]) }
            if method == "DELETE" { made[id] = nil; return answer(204, [:]) }
            if method == "PATCH" { made[id, default: [:]].merge(body) { _, new in new }; return answer(200, [:]) }
            return made[id].map { answer(200, $0) } ?? answer(404, [:])
        }
    }

    private func answer(_ status: Int, _ body: [String: Any]) -> (Data, HTTPURLResponse) {
        (try! JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: GoogleSignIn.tokenURL, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}

private func setUp(_ fake: FakeSeries, blobs: MemoryBlobs = MemoryBlobs(), rootKey: ContentRootKey? = nil) async throws -> (GoogleCalendars, GoogleEventKey) {
    let accounts = GoogleAccounts(signIn: try #require(GoogleSignIn(clientID: clientID, http: fake)), keychain: MemoryKeys())
    try accounts.keep(address: me, refreshToken: "1//r", granted: [GoogleCalendarAPI.scope, GoogleCalendarAPI.editScope])
    let calendars = GoogleCalendars(accounts: accounts, store: blobs, rootKey: try rootKey ?? .generate(), now: { at(10, 20) })
    _ = await calendars.sync()
    let shown = await calendars.events(from: at(10, 1), to: at(11, 30))
    return (calendars, try #require(shown.first?.google))
}

private func body(_ key: GoogleEventKey, title: String, hour: Int = 9, day: Int = 28) -> GoogleEventBody {
    GoogleEventBody(title: title, location: "", notes: "", start: at(10, day, hour), end: at(10, day, hour, 15), isAllDay: false, timeZone: denver)
}

private func queued(_ key: GoogleEventKey, _ title: String) -> QueuedGoogleChange {
    QueuedGoogleChange(kind: .update, account: key.account, calendar: key.calendar, calendarTitle: key.calendarTitle,
                       event: key.event, body: body(key, title: title), scope: .thisOccurrence)
}

@Suite struct GoogleSeriesTests {
    @Test func thisAndLaterStartsANewSeriesAndEndsTheOldOne() async throws {
        let fake = FakeSeries()
        fake.later = [["id": "series01_20261111T160000Z", "status": "cancelled", "originalStartTime": ["dateTime": "2026-11-11T16:00:00Z"]]]
        let (calendars, key) = try await setUp(fake)
        try await calendars.update(key, with: body(key, title: "Standup B", hour: 11, day: 29), scope: .thisAndLater)
        let new = try #require(fake.made.values.first)
        #expect(new["summary"] as? String == "Standup B")
        #expect((new["start"] as? [String: String])?["dateTime"] == "2026-10-29T17:00:00Z")
        // Moved a day later, and the deleted date stays deleted at the new wall time.
        #expect(new["recurrence"] as? [String] == ["RRULE:FREQ=WEEKLY;BYDAY=TH", "EXDATE:20261112T180000Z"])
        #expect(fake.master["recurrence"] as? [String] == ["RRULE:FREQ=WEEKLY;BYDAY=WE;UNTIL=20261028T145959Z"])
    }

    @Test func deletingThisAndLaterOnlyEndsTheSeries() async throws {
        let fake = FakeSeries()
        let (calendars, key) = try await setUp(fake)
        try await calendars.delete(key, scope: .thisAndLater)
        #expect(fake.writes.map(\.method) == ["PATCH"])
        #expect(Set(fake.writes[0].body.keys) == ["recurrence"])
    }

    /// Two later occurrences changed on their own, and one that still matches the series.
    private func changedSeries() -> FakeSeries {
        let fake = FakeSeries()
        func later(_ day: Int, _ title: String, hour: Int = 9) -> [String: Any] {
            let original = day > 31 ? "2026-11-\(String(format: "%02d", day - 31))T16:00:00Z" : "2026-10-\(day)T15:00:00Z"
            let date = day > 31 ? "2026-11-\(String(format: "%02d", day - 31))" : "2026-10-\(day)"
            let zone = day > 31 ? "-07:00" : "-06:00"
            return ["id": "series01_\(day)", "summary": title, "originalStartTime": ["dateTime": original],
                    "start": ["dateTime": "\(date)T\(String(format: "%02d", hour)):00:00\(zone)"],
                    "end": ["dateTime": "\(date)T\(String(format: "%02d", hour)):15:00\(zone)"]]
        }
        fake.later = [later(35, "Retro"), later(42, "Standup", hour: 14), later(49, "Standup")]
        return fake
    }

    @Test func changedLaterOccurrencesAreCountedAndAskedAboutBeforeAnythingIsSent() async throws {
        let fake = changedSeries()
        let (calendars, key) = try await setUp(fake)
        #expect(try await calendars.changedLater(key) == 2)
        await #expect(throws: GoogleCalendarProblem.laterChanged(2)) {
            try await calendars.update(key, with: body(key, title: "Standup B"), scope: .thisAndLater)
        }
        #expect(fake.writes.isEmpty)
        try await calendars.update(key, with: body(key, title: "Standup B"), scope: .thisAndLater, reverting: 2)
        #expect(fake.writes.filter { $0.method == "DELETE" }.map { $0.path.split(separator: "/").last ?? "" } == ["series01_35", "series01_42"])
        #expect(fake.made.count == 1)
        #expect(GoogleCalendarProblem.laterChanged(2).message == "2 later events you changed will go back to the series\u{2019} details.")
    }

    @Test func deletingThisAndLaterTakesTheChangedOnesToo() async throws {
        let fake = changedSeries()
        let (calendars, key) = try await setUp(fake)
        try await calendars.delete(key, scope: .thisAndLater)
        #expect(fake.writes.map(\.method) == ["PATCH", "DELETE", "DELETE"])
        #expect(fake.writes.dropFirst().allSatisfy { !$0.path.hasSuffix("series01_49") })
    }

    @Test func aWaitingChangeStopsToAskAndTryingAgainAgrees() async throws {
        let fake = changedSeries()
        let (calendars, key) = try await setUp(fake)
        let waiting = QueuedGoogleChange(kind: .update, account: key.account, calendar: key.calendar, calendarTitle: key.calendarTitle,
                                         event: key.event, body: body(key, title: "Standup B"), scope: .thisAndLater)
        try await calendars.enqueue(waiting)
        await calendars.sendQueued()
        #expect(fake.writes.isEmpty)
        #expect(await calendars.queued().first?.problem == GoogleCalendarProblem.revertWarning(2))
        await calendars.sendQueued(retrying: waiting.id)
        #expect(await calendars.queued().isEmpty)
        #expect(fake.made.count == 1)
    }

    @Test func aHalfDoneSplitFinishesWithOneNewSeries() async throws {
        let fake = FakeSeries()
        fake.master["recurrence"] = ["RRULE:FREQ=WEEKLY;COUNT=10"]
        fake.later = [["originalStartTime": ["dateTime": "2026-10-14T15:00:00Z"]], ["originalStartTime": ["dateTime": "2026-10-21T15:00:00Z"]]]
        let (calendars, key) = try await setUp(fake)
        fake.endingFails = 500
        await #expect(throws: GoogleCalendarProblem.unreachable) {
            try await calendars.update(key, with: body(key, title: "Standup B"), scope: .thisAndLater)
        }
        fake.endingFails = nil
        try await calendars.update(key, with: body(key, title: "Standup B"), scope: .thisAndLater)
        #expect(fake.made.count == 1)
        #expect(fake.made.values.first?["recurrence"] as? [String] == ["RRULE:FREQ=WEEKLY;COUNT=8"])
        #expect(fake.master["recurrence"] as? [String] == ["RRULE:FREQ=WEEKLY;UNTIL=20261028T145959Z"])
        // A third press, after it's all done, adds nothing.
        try await calendars.update(key, with: body(key, title: "Standup B"), scope: .thisAndLater)
        #expect(fake.made.count == 1)
    }

    @Test func aChangeElsewhereStopsEveryChoice() async throws {
        for scope in [EditScope.thisAndLater, .allOccurrences] {
            let fake = FakeSeries()
            let (calendars, key) = try await setUp(fake)
            fake.instanceTag = "\"i2\""
            await #expect(throws: GoogleCalendarProblem.changedOnGoogle) {
                try await calendars.update(key, with: body(key, title: "Mine"), scope: scope)
            }
            #expect(!fake.writes.contains { $0.method != "DELETE" })
        }
        // Changed between reading and ending the series: the new one is taken back.
        let fake = FakeSeries()
        let (calendars, key) = try await setUp(fake)
        fake.endingFails = 412
        await #expect(throws: GoogleCalendarProblem.changedOnGoogle) {
            try await calendars.update(key, with: body(key, title: "Mine"), scope: .thisAndLater)
        }
        #expect(fake.made.isEmpty)
    }

    @Test func guestsAreNeverDroppedByASplit() async throws {
        let fake = FakeSeries()
        fake.master["attendees"] = [["email": "a@example.com"]]
        let (calendars, key) = try await setUp(fake)
        await #expect(throws: GoogleCalendarProblem.cantSplit) {
            try await calendars.update(key, with: body(key, title: "Mine"), scope: .thisAndLater)
        }
        #expect(fake.writes.isEmpty)
    }

    @Test func aQueuedChangeIsSentOnceWhenGoogleIsBack() async throws {
        let fake = FakeSeries()
        let (calendars, key) = try await setUp(fake)
        fake.offline = true
        try await calendars.enqueue(queued(key, "First"))
        try await calendars.enqueue(queued(key, "Second"))
        await calendars.sendQueued()
        #expect(await calendars.queued().map(\.title) == ["Second"])
        fake.offline = false
        await calendars.sendQueued()
        await calendars.sendQueued()
        #expect(fake.writes.count == 1)
        #expect(await calendars.queued().isEmpty)
    }

    @Test func aQueuedChangeChecksVersionAndOwnerAgain() async throws {
        for lostOwnership in [false, true] {
            let fake = FakeSeries()
            let (calendars, key) = try await setUp(fake)
            try await calendars.enqueue(queued(key, "Mine"))
            if lostOwnership { fake.access = "reader" } else {
                // Another device's change reaches this one with the next read.
                fake.instanceTag = "\"i2\""
            }
            await calendars.sendQueued()
            #expect(fake.writes.isEmpty)
            #expect(await calendars.queued().first?.problem != nil)
        }
    }

    @Test func aNewEventSentTwiceIsMadeOnce() async throws {
        let fake = FakeSeries()
        let (calendars, key) = try await setUp(fake)
        let target = GoogleTarget(account: me, calendar: me, title: "Personal")
        let id = UUID()
        try await calendars.create(body(key, title: "Lunch"), in: target, id: id)
        try await calendars.create(body(key, title: "Lunch"), in: target, id: id)
        #expect(fake.made.count == 1)
    }

    @Test("User 2 can't read user 1's waiting changes")
    func waitingChangesAreSealed() async throws {
        let fake = FakeSeries()
        let blobs = MemoryBlobs()
        let (calendars, key) = try await setUp(fake, blobs: blobs)
        try await calendars.enqueue(queued(key, "Surprise party"))
        #expect(blobs.everything.range(of: Data("Surprise".utf8)) == nil)
        let other = GoogleCalendars(accounts: nil, store: blobs, rootKey: try .generate())
        #expect(await other.queued().isEmpty)
    }

    @Test func repeatEndsMoveWithTheDay() {
        #expect(SeriesRule.continued(["RRULE:FREQ=WEEKLY;UNTIL=20261028T150000Z"], used: 0, dayShift: 1, excluded: [], allDay: false, zone: denver)
            == ["RRULE:FREQ=WEEKLY;UNTIL=20261029T150000Z"])
        // A monthly rule by weekday can't say another day, so it isn't guessed at.
        #expect(SeriesRule.continued(["RRULE:FREQ=MONTHLY;BYDAY=2WE"], used: 0, dayShift: 1, excluded: [], allDay: false, zone: denver) == nil)
    }
}
