import Foundation
import Security
import Testing
@testable import TotalityCore

private final class CallKeys: KeyStore, @unchecked Sendable {
    var items: [String: Data] = [:]
    /// As the Keychain is before the phone's first unlock.
    var isLocked = false
    func load(_ name: String) throws -> Data? {
        if isLocked { throw KeyStoreError.unexpectedStatus(errSecInteractionNotAllowed) }
        return items[name]
    }
    func save(_ data: Data, as name: String) throws { items[name] = data }
    func delete(_ name: String) throws { items[name] = nil }
}

@Suite struct RingingCallsTests {
    private let room = "!abc:usetotality.com"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let spare = UUID()
    private let dana = CallerBook.Caller(name: "Dana Whitfield", person: "@dana_whitfield:usetotality.com")
    private var book: CallerBook { CallerBook(account: "me", callers: [room: dana], blocked: ["!blocked:usetotality.com"]) }

    private func push(_ id: UUID = UUID(), room: String? = nil, ago: TimeInterval = 1) -> CallPush {
        CallPush(call: id, room: room ?? self.room, sentAt: now.addingTimeInterval(-ago))
    }

    private func plan(_ push: CallPush?, account: String? = "me", book: CallerBook.Reading? = nil, current: UUID? = nil,
                      finished: Set<UUID> = []) -> RingPlan {
        CallRules.plan(push, account: account, book: book ?? .book(self.book), current: current, finished: finished, now: now, spare: spare)
    }

    // MARK: Every push reports a call

    @Test func aCallRingsWithTheNameThisPhoneKnows() {
        let push = push()
        #expect(plan(push) == RingPlan(report: push.call, caller: dana, next: .ring(push)))
    }

    @Test func aCallFromAChatThisPhoneHasntSeenRingsWithoutAName() {
        let push = push(room: "!new:usetotality.com")
        #expect(plan(push) == RingPlan(report: push.call, caller: nil, next: .ring(push)))
        #expect(plan(push, book: .empty).next == .ring(push))
    }

    @Test func beforeTheFirstUnlockItRingsWithoutAName() {
        // The account can't be read either, and that isn't the same as being signed out.
        let push = push()
        #expect(plan(push, account: nil, book: .locked) == RingPlan(report: push.call, caller: nil, next: .ring(push)))
    }

    @Test func aMalformedPushReportsACallAndEndsIt() {
        #expect(plan(nil) == RingPlan(report: spare, caller: nil, next: .end(.malformed)))
    }

    @Test func signedOutReportsACallAndEndsIt() {
        #expect(plan(push(), account: nil) == RingPlan(report: spare, caller: nil, next: .end(.signedOut)))
        #expect(plan(push(), account: nil, book: .empty).next == .end(.signedOut))
    }

    @Test func aBlockedCallerIsReportedWithoutANameAndEnded() {
        #expect(plan(push(room: "!blocked:usetotality.com")) == RingPlan(report: spare, caller: nil, next: .end(.blocked)))
    }

    @Test func aCallThatIsAlreadyOverIsReportedUnderANewIDAndEnded() {
        let push = push()
        #expect(plan(push, finished: [push.call]) == RingPlan(report: spare, caller: dana, next: .end(.finished)))
    }

    @Test func anOldPushIsReportedAndCountsAsMissed() {
        let old = push(ago: CallRules.ringSeconds)
        #expect(plan(old) == RingPlan(report: spare, caller: dana, next: .end(.tooLate(old))))
        let justInTime = push(ago: CallRules.ringSeconds - 1)
        #expect(plan(justInTime).next == .ring(justInTime))
    }

    @Test func aSecondCallIsReportedAndCountsAsMissed() {
        let second = push()
        #expect(plan(second, current: UUID()) == RingPlan(report: second.call, caller: dana, next: .end(.busy(second))))
    }

    @Test func aRepeatedPushReportsTheSameCallAndTouchesNothing() {
        let push = push()
        #expect(plan(push, current: push.call) == RingPlan(report: push.call, caller: nil, next: .already))
        // Even one that turns up late in a long call.
        let late = self.push(push.call, ago: 600)
        #expect(plan(late, current: push.call).next == .already)
    }

    @Test func anotherAccountsNamesAreNeverShown() {
        let push = push()
        #expect(plan(push, account: "someone-else") == RingPlan(report: push.call, caller: nil, next: .ring(push)))
    }

    // MARK: The push

    @Test func thePushIsReadStrictly() {
        let id = UUID()
        let good: [AnyHashable: Any] = ["aps": [String: Any](), "call_id": id.uuidString.lowercased(), "room_id": room, "sent": 1_800_000_000]
        #expect(CallPush(good) == CallPush(call: id, room: room, sentAt: now))
        for (key, value) in [("call_id", "abc"), ("room_id", "abc"), ("room_id", "!" + String(repeating: "a", count: 400)), ("sent", "soon"), ("sent", 0)] as [(String, Any)] {
            var bad = good
            bad[key] = value
            #expect(CallPush(bad) == nil)
        }
        for key in ["call_id", "room_id", "sent"] {
            var bad = good
            bad[key] = nil
            #expect(CallPush(bad) == nil)
        }
        #expect(CallPush([:]) == nil)
    }

    // MARK: Names, limits and switches

    @Test func theBookTellsLockedFromEmpty() {
        let keys = CallKeys()
        #expect(CallerBook.read(keys) == .empty)
        book.save(keys)
        #expect(CallerBook.read(keys) == .book(book))
        keys.isLocked = true
        #expect(CallerBook.read(keys) == .locked)
        keys.isLocked = false
        CallerBook.clear(keys)
        #expect(CallerBook.read(keys) == .empty)
    }

    @Test func oneChatRingsOnlySoOften() {
        var limit = RingLimit()
        let calls = (0..<RingLimit.most).map { _ in UUID() }
        for call in calls {
            let rings = limit.allows(call, in: room, now: now)
            #expect(rings)
        }
        let sixth = limit.allows(UUID(), in: room, now: now)
        let sameAgain = limit.allows(calls[0], in: room, now: now)
        let elsewhere = limit.allows(UUID(), in: "!other:usetotality.com", now: now)
        let later = limit.allows(UUID(), in: room, now: now.addingTimeInterval(RingLimit.window))
        #expect(!sixth && sameAgain && elsewhere && later)
    }

    @Test func chinaNeverUsesCallKit() {
        #expect(CallRules.allowsCallKit(storefront: "USA", region: "US"))
        #expect(CallRules.allowsCallKit(storefront: nil, region: nil))
        #expect(!CallRules.allowsCallKit(storefront: "CHN", region: "US"))
        #expect(!CallRules.allowsCallKit(storefront: "USA", region: "CN"))
    }

    @MainActor @Test func recentsStartOffAndRingingStartsOn() {
        let name = "calls." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = CallSettings(defaults: defaults)
        #expect(settings.ringsLikePhone && !settings.showsInRecents)
        var changes = 0
        settings.changed = { changes += 1 }
        settings.ringsLikePhone = false
        settings.ringsLikePhone = false
        settings.showsInRecents = true
        #expect(changes == 2)
        let again = CallSettings(defaults: defaults)
        #expect(!again.ringsLikePhone && again.showsInRecents)
    }
}
