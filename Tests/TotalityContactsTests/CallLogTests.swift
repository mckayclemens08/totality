import Foundation
import Testing
import TotalityCore
@testable import TotalityContacts

private final class WaitingKeys: KeyStore, @unchecked Sendable {
    var items: [String: Data] = [:]
    var isLocked = false
    func load(_ name: String) throws -> Data? {
        if isLocked { throw KeyStoreError.keyMissing }
        return items[name]
    }
    func save(_ data: Data, as name: String) throws {
        if isLocked { throw KeyStoreError.keyMissing }
        items[name] = data
    }
    func delete(_ name: String) throws { items[name] = nil }
}

@Suite struct CallLogTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }()
    // Friday 4 December 2026, 18:00 UTC.
    private static let now = Date(timeIntervalSince1970: 1_796_407_200)

    private func call(_ direction: CallRecord.Direction, hoursAgo: Double, duration: TimeInterval? = nil) -> CallRecord {
        CallRecord(id: UUID(), room: "!room:usetotality.com", name: "Carter Nielson", direction: direction,
                   startedAt: Self.now.addingTimeInterval(-hoursAgo * 3600), duration: duration)
    }

    #if DEBUG
    @MainActor @Test func callsSampleShowsEveryKeptCallWithoutAConnection() throws {
        let (model, _) = try makeModel()
        model.calendar = Self.utc
        model.applyDebugSample()
        model.applyDebugCalls()
        #expect(!model.canCall)
        #expect(model.calls.map(\.room) == ["sample-dana", "sample-sam", "sample-priya", "sample-leo"])
        let lines = model.calls.map { $0.historyDetail(now: model.now, calendar: model.calendar) }
        #expect(lines.first == "Today, 12 min")
        #expect(lines.last == "Dec 18, 41 min")
        #expect(lines.contains { $0.hasPrefix("Missed, yesterday 6:12") })
        #expect(lines.contains { $0.hasPrefix("Missed while on another call, Mon") })
        #expect(model.calls.compactMap(\.chatRow).map(\.title) == ["Missed voice call", "Missed while on another call"])
    }

    @MainActor @Test func homeBirthdayIsSunday() throws {
        let (model, _) = try makeModel()
        model.applyDebugSample()
        let birthday = try #require(model.upcoming.first)
        #expect(birthday.card.givenName == "Leo")
        #expect(model.calendar.component(.weekday, from: birthday.date) == 1)
        #expect(birthday.daysAway == 2)
    }
    #endif

    @MainActor @Test func homeFacesOpenTheirOwnCardOnce() throws {
        let (model, _) = try makeModel()
        let cards = ["Leo", "Dana", "Sam"].map { ContactCard(id: UUID(), givenName: $0) }
        model.cards = cards
        var opens = 0
        let tile = ContactsHomeTile(model: model, size: .small) { opens += 1 }
        for card in cards {
            tile.open(card)
            #expect(model.takeRequest()?.id == card.id)
            #expect(model.takeRequest() == nil)
        }
        #expect(opens == cards.count)
    }

    @MainActor @Test func homeCallbackRequiresTheDisplayedCallAndAnAvailableRoom() async throws {
        let (model, _) = try makeModel()
        await model.load()
        let missed = call(.missed, hoursAgo: 1)
        await model.record(missed)
        var dialled: String?
        model.onCallBack = { dialled = $0.room }
        #expect(model.homeCallback(in: [missed.room]) == nil)
        model.canCall = true
        #expect(model.homeCallback(in: ["!another:usetotality.com"]) == nil)
        let target = try #require(model.homeCallback(in: [missed.room]))
        #expect(target == missed)
        model.onCallBack?(target)
        #expect(dialled == missed.room)
    }

    @Test func detailsReadAsOnTheMockup() {
        #expect(call(.outgoing, hoursAgo: 1, duration: 134).detail(now: Self.now, calendar: Self.utc) == "Outgoing · 2:14 · Today")
        #expect(call(.missed, hoursAgo: 24).detail(now: Self.now, calendar: Self.utc) == "Missed · Yesterday")
        #expect(call(.incoming, hoursAgo: 96, duration: 760).detail(now: Self.now, calendar: Self.utc) == "Incoming · 12:40 · Mon")
        #expect(call(.unanswered, hoursAgo: 2).detail(now: Self.now, calendar: Self.utc) == "No answer · Today")
        #expect(call(.declined, hoursAgo: 24 * 10).detail(now: Self.now, calendar: Self.utc) == "Declined · Nov 24")
        #expect(CallRecord.length(3729) == "1:02:09")
    }

    @Test func keepsNewestFirstAndDropsTheOldest() async throws {
        let log = CallLog(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        #expect(await log.calls().isEmpty)
        let older = call(.missed, hoursAgo: 50)
        let newer = call(.outgoing, hoursAgo: 1, duration: 60)
        try await log.add(older)
        try await log.add(newer)
        #expect(await log.calls() == [newer, older])
        for hour in 0..<CallHistory.limit { try await log.add(call(.incoming, hoursAgo: Double(hour) / 10)) }
        let kept = await log.calls()
        #expect(kept.count == CallHistory.limit)
        #expect(!kept.contains(older))
    }

    /// Only a missed call and one that was cut off show in the chat.
    @Test func theChatShowsMissedAndDroppedCalls() throws {
        let missed = try #require(call(.missed, hoursAgo: 1).chatRow)
        #expect(missed.title == "Missed voice call" && missed.at == Self.now.addingTimeInterval(-3600))
        let cut = CallRecord(id: UUID(), room: "!room:usetotality.com", name: "Carter Nielson", direction: .outgoing,
                             startedAt: Self.now, duration: 190, dropped: true)
        let row = try #require(cut.chatRow)
        #expect(row.title == "Call dropped" && row.detail == "3 min · No connection" && row.at == Self.now.addingTimeInterval(190))
        for direction in [CallRecord.Direction.outgoing, .unanswered, .incoming, .declined] {
            #expect(call(direction, hoursAgo: 1, duration: 60).chatRow == nil)
        }
        #expect(CallRecord.minutes(42) == "42 sec" && CallRecord.minutes(3729) == "1 hr 2 min")
    }

    @Test func busyMissSurvivesSealedHistoryAndStillOffersCallback() async throws {
        let log = CallLog(store: MemoryBlobStore(), rootKey: try ContentRootKey.generate())
        let busy = CallRecord(id: UUID(), room: "!room:usetotality.com", name: "Sam Okafor",
                              direction: .missed, startedAt: Self.now, duration: nil, missedWhileBusy: true)
        try await log.add(busy)
        let saved = await log.calls()
        let restored = try #require(saved.first)
        #expect(restored == busy)
        #expect(restored.chatRow?.id == busy.id)
        #expect(restored.chatRow?.title == "Missed while on another call")
    }

    @Test func callsKeptBeforeDroppedWasNotedStillOpen() throws {
        let kept = call(.incoming, hoursAgo: 1, duration: 60)
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(kept)) as? [String: Any])
        json["dropped"] = nil
        let opened = try JSONDecoder().decode(CallRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(opened == kept && opened.dropped == nil)
    }

    /// A call leaves the waiting list only once the history has it, and each account has its own.
    @Test func callsWaitUntilTheHistoryHasThem() {
        let keys = WaitingKeys()
        let first = call(.missed, hoursAgo: 2), second = call(.incoming, hoursAgo: 1, duration: 60)
        #expect(WaitingCalls.add(first, account: "me", keys: keys) && WaitingCalls.add(second, account: "me", keys: keys))
        WaitingCalls.add(second, account: "me", keys: keys)
        #expect(WaitingCalls.all(account: "me", keys: keys) == [second, first])
        #expect(WaitingCalls.all(account: "someone-else", keys: keys).isEmpty)
        WaitingCalls.kept(second.id, account: "me", keys: keys)
        #expect(WaitingCalls.all(account: "me", keys: keys) == [first])
        WaitingCalls.kept(first.id, account: "me", keys: keys)
        #expect(keys.items.isEmpty)
        keys.isLocked = true
        #expect(!WaitingCalls.add(first, account: "me", keys: keys))
    }

    @Test func mergingKeepsEveryCallOnce() {
        let a = call(.outgoing, hoursAgo: 1, duration: 30), b = call(.missed, hoursAgo: 2)
        let merged = CallHistory.merged(CallHistory(calls: [a]), CallHistory(calls: [b, a]))
        #expect(merged.calls == [a, b])
        #expect(CallHistory.merged(merged, merged) == merged)
    }

    /// Sealed on the device: the stored bytes don't hold the name, and another key can't open them.
    @Test func historyIsSealed() async throws {
        let store = MemoryBlobStore()
        let log = CallLog(store: store, rootKey: try ContentRootKey.generate())
        try await log.add(call(.outgoing, hoursAgo: 1, duration: 60))
        let names = try store.names()
        #expect(names.count == 1 && names[0].hasSuffix(CallLog.suffix))
        let bytes = try #require(try store.read(names[0]))
        #expect(bytes.range(of: Data("Carter".utf8)) == nil)
        let stranger = CallLog(store: store, rootKey: try ContentRootKey.generate())
        #expect(await stranger.calls().isEmpty)
    }
}
