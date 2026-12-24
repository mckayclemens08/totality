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

    private let registration = CallRegistration(account: "me", token: Data([1, 2, 3]))

    private func push(_ id: UUID = UUID(), room: String? = nil, ago: TimeInterval = 1, registration: UUID? = nil) -> CallPush {
        CallPush(call: id, room: room ?? self.room, sentAt: now.addingTimeInterval(-ago), registration: registration ?? self.registration.id)
    }

    private func plan(_ push: CallPush?, account: String? = "me", book: CallerBook.Reading? = nil, current: UUID? = nil,
                      finished: Set<UUID> = [], isOn: Bool = true, registration: CallRegistration.Reading? = nil) -> RingPlan {
        CallRules.plan(push, isOn: isOn, account: account, registration: registration ?? .kept(self.registration), book: book ?? .book(self.book), current: current, finished: finished, now: now, spare: spare)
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
        #expect(plan(push, account: nil, book: .locked, registration: .locked) == RingPlan(report: push.call, caller: nil, next: .ring(push)))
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
        let theirs = CallerBook(account: "someone-else", callers: [room: dana])
        #expect(plan(push, book: .book(theirs)) == RingPlan(report: push.call, caller: nil, next: .ring(push)))
    }

    @Test func aPushForWhoeverWasSignedInBeforeIsReportedWithoutANameAndEnded() {
        let ended = RingPlan(report: spare, caller: nil, next: .end(.otherAccount))
        // Their registration's ID, this account's own older one, no registration, and one kept for them.
        #expect(plan(push(registration: UUID())) == ended)
        #expect(plan(push(), registration: .empty) == ended)
        #expect(plan(push(), account: "someone-else") == ended)
        #expect(plan(push(), book: .empty, registration: .kept(CallRegistration(account: "me", token: Data([9])))) == ended)
    }

    @Test func aPushAfterRingingWasTurnedOffIsReportedAndEnded() {
        let push = push()
        let ended = RingPlan(report: spare, caller: nil, next: .end(.off))
        #expect(plan(push, isOn: false) == ended)
        // A call made inside Totality meanwhile is left alone.
        #expect(plan(push, current: push.call, isOn: false) == ended)
        #expect(plan(push, account: nil, isOn: false, registration: .locked) == ended)
        #expect(plan(nil, isOn: false) == RingPlan(report: spare, caller: nil, next: .end(.malformed)))
    }

    // MARK: The push

    @Test func thePushIsReadStrictly() {
        let id = UUID()
        let good: [AnyHashable: Any] = ["aps": [String: Any](), "call_id": id.uuidString.lowercased(), "room_id": room, "sent": 1_800_000_000,
                                          "registration": registration.id.uuidString.lowercased()]
        #expect(CallPush(good) == CallPush(call: id, room: room, sentAt: now, registration: registration.id))
        for (key, value) in [("call_id", "abc"), ("room_id", "abc"), ("room_id", "!" + String(repeating: "a", count: 400)), ("sent", "soon"), ("sent", 0), ("registration", "abc")] as [(String, Any)] {
            var bad = good
            bad[key] = value
            #expect(CallPush(bad) == nil)
        }
        for key in ["call_id", "room_id", "sent", "registration"] {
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

    @Test func theRegistrationIsKeptForOneAccount() throws {
        let keys = CallKeys()
        #expect(CallRegistration.read(keys) == .empty && CallRegistration.current(keys) == nil)
        try registration.save(keys)
        #expect(CallRegistration.read(keys) == .kept(registration))
        #expect(registration.isFor(registration.id, account: "me"))
        #expect(!registration.isFor(registration.id, account: "someone-else") && !registration.isFor(UUID(), account: "me"))
        keys.isLocked = true
        #expect(CallRegistration.read(keys) == .locked)
        keys.isLocked = false
        CallRegistration.clear(keys)
        #expect(CallRegistration.read(keys) == .empty)
    }

    @Test func aTokenThatCouldntBeTakenBackWaitsForItsOwnAccount() {
        let keys = CallKeys()
        let theirs = CallRegistration(account: "someone-else", token: Data([7]))
        CallTokenRemovals.add(registration, keys: keys)
        CallTokenRemovals.add(registration, keys: keys)
        CallTokenRemovals.add(theirs, keys: keys)
        #expect(CallTokenRemovals.due(for: "me", keys: keys) == [registration.token])
        // The same token under another account is that account's to take back.
        CallTokenRemovals.done(theirs.token, for: "me", keys: keys)
        #expect(CallTokenRemovals.due(for: "someone-else", keys: keys) == [theirs.token])
        CallTokenRemovals.done(registration.token, for: "me", keys: keys)
        CallTokenRemovals.done(theirs.token, for: "someone-else", keys: keys)
        #expect(keys.items.isEmpty)
        for n in 0..<20 { CallTokenRemovals.add(CallRegistration(account: "me", token: Data([UInt8(n)])), keys: keys) }
        #expect(CallTokenRemovals.due(for: "me", keys: keys).count == CallTokenRemovals.most)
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
