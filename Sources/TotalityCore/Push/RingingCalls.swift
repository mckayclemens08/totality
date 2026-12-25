import Foundation
import Observation

/// What a call push says (docs/ringing-calls-design.md): the chat's room ID, the call's random ID, when it
/// was made, and which registration of this phone it's for (`CallRegistration`). Who is calling is worked out on this phone, from `CallerBook`.
public struct CallPush: Equatable, Sendable {
    public let call: UUID
    public let room: String
    public let sentAt: Date
    public let registration: UUID

    public init(call: UUID, room: String, sentAt: Date, registration: UUID) {
        self.call = call
        self.room = room
        self.sentAt = sentAt
        self.registration = registration
    }

    /// Nil for a push that isn't shaped like a call. It still has to be reported as one: see `CallRules.plan`.
    public init?(_ payload: [AnyHashable: Any]) {
        guard let id = (payload["call_id"] as? String).flatMap(UUID.init(uuidString:)),
              let room = payload["room_id"] as? String, room.hasPrefix("!"), room.count > 1, room.utf8.count <= 300,
              let registration = (payload["registration"] as? String).flatMap(UUID.init(uuidString:)),
              let sent = payload["sent"] as? Int, sent > 0 else { return nil }
        self.init(call: id, room: room, sentAt: Date(timeIntervalSince1970: TimeInterval(sent)), registration: registration)
    }
}

/// This phone's call token as given to the push service for one account. The ID is random and means nothing to
/// anyone else. It comes back in each push, so one meant for the account signed in here before never rings.
public struct CallRegistration: Codable, Equatable, Sendable {
    /// What the Keychain gave: nothing can be read until the phone has been unlocked once since it started.
    public enum Reading: Equatable, Sendable {
        case locked, empty, kept(CallRegistration)
    }

    public let id: UUID
    public let account: String
    public let token: Data

    public init(id: UUID = UUID(), account: String, token: Data) {
        self.id = id
        self.account = account
        self.token = token
    }

    public func isFor(_ push: UUID, account: String?) -> Bool { id == push && self.account == account }

    static let item = "registration"

    public static func read(_ keys: any KeyStore = CallerBook.keys) -> Reading {
        do {
            guard let data = try keys.load(item), let kept = try? JSONDecoder().decode(CallRegistration.self, from: data) else { return .empty }
            return .kept(kept)
        } catch {
            return .locked
        }
    }

    public static func current(_ keys: any KeyStore = CallerBook.keys) -> CallRegistration? {
        if case .kept(let kept) = read(keys) { kept } else { nil }
    }

    public func save(_ keys: any KeyStore = CallerBook.keys) throws {
        try keys.save(try JSONEncoder().encode(self), as: Self.item)
    }

    public static func clear(_ keys: any KeyStore = CallerBook.keys) { try? keys.delete(item) }
}

/// Call tokens the push service hasn't been told to forget yet, such as after signing out with no network. Only
/// the account a token was given for can take it back, so each waits until that account is signed in here again.
public struct CallTokenRemovals: Codable, Equatable, Sendable {
    struct Removal: Codable, Equatable, Sendable {
        let account: String
        let token: Data
    }
    static let item = "removals"
    /// A token this old in the list is long dead at Apple, which tells the push service so.
    static let most = 10
    var waiting: [Removal] = []

    static func load(_ keys: any KeyStore) -> CallTokenRemovals {
        (try? keys.load(item)).flatMap { $0 }.flatMap { try? JSONDecoder().decode(CallTokenRemovals.self, from: $0) } ?? .init()
    }

    private func save(_ keys: any KeyStore) {
        if waiting.isEmpty { try? keys.delete(Self.item) } else if let data = try? JSONEncoder().encode(self) { try? keys.save(data, as: Self.item) }
    }

    public static func add(_ old: CallRegistration, keys: any KeyStore = CallerBook.keys) {
        var list = load(keys)
        let removal = Removal(account: old.account, token: old.token)
        list.waiting.removeAll { $0 == removal }
        list.waiting = Array((list.waiting + [removal]).suffix(most))
        list.save(keys)
    }

    public static func due(for account: String, keys: any KeyStore = CallerBook.keys) -> [Data] {
        load(keys).waiting.filter { $0.account == account }.map(\.token)
    }

    /// The push service has let it go, or this account is about to give it again.
    public static func done(_ token: Data, for account: String, keys: any KeyStore = CallerBook.keys) {
        var list = load(keys)
        let removal = Removal(account: account, token: token)
        guard list.waiting.contains(removal) else { return }
        list.waiting.removeAll { $0 == removal }
        list.save(keys)
    }
}

/// The names of the people who can call, and the chats whose person is blocked, by room ID. Kept in this
/// iPhone's Keychain so a call can say who it's from the moment it rings, while the phone is locked.
public struct CallerBook: Codable, Equatable, Sendable {
    public struct Caller: Codable, Equatable, Sendable {
        public let name: String
        /// Their Matrix ID.
        public let person: String

        public init(name: String, person: String) {
            self.name = name
            self.person = person
        }
    }

    /// What the Keychain gave: nothing can be read until the phone has been unlocked once since it started.
    public enum Reading: Equatable, Sendable {
        case locked, empty, book(CallerBook)
    }

    public let account: String
    public let callers: [String: Caller]
    public let blocked: Set<String>

    public init(account: String, callers: [String: Caller], blocked: Set<String> = []) {
        self.account = account
        self.callers = callers
        self.blocked = blocked
    }

    /// Messages' own rule: readable while the phone is locked, never in a backup or on another device.
    public static var keys: any KeyStore { KeychainKeyStore(service: "app.totality.calls", afterFirstUnlock: true) }
    static let item = "book"

    public static func read(_ keys: any KeyStore = CallerBook.keys) -> Reading {
        do {
            guard let data = try keys.load(item), let book = try? JSONDecoder().decode(CallerBook.self, from: data) else { return .empty }
            return .book(book)
        } catch {
            return .locked
        }
    }

    public func save(_ keys: any KeyStore = CallerBook.keys) {
        guard Self.read(keys) != .book(self), let data = try? JSONEncoder().encode(self) else { return }
        try? keys.save(data, as: Self.item)
    }

    public static func clear(_ keys: any KeyStore = CallerBook.keys) { try? keys.delete(item) }
}

/// What to do about one call push. iOS ends an app that gets one and doesn't report a call at once, so every
/// push, whatever is wrong with it, has something to report.
public struct RingPlan: Equatable, Sendable {
    public enum Next: Equatable, Sendable {
        case ring(CallPush)
        /// The call already ringing or connected here. iOS turns the second report down, which is all it needs.
        case already
        case end(Ending)
    }

    public enum Ending: Equatable, Sendable {
        case malformed, signedOut, blocked
        /// Calls don't ring this phone any more, and the push was already on its way.
        case off
        /// Meant for an account that was signed in here before.
        case otherAccount
        /// Over before its push came.
        case finished
        /// Too old to answer, or this phone is already in a call. Both are missed calls.
        case tooLate(CallPush), busy(CallPush)
    }

    /// The ID iOS is told about.
    public let report: UUID
    /// Who's calling, or nil when this phone can't say yet: "Totality call".
    public let caller: CallerBook.Caller?
    public let next: Next
}

public enum CallRules {
    /// How long a call rings before the caller gives up.
    public static let ringSeconds: TimeInterval = 45
    /// What a call says when this phone can't tell who it's from.
    public static let unknownCaller = "Totality call"

    /// `current` is the call this phone is in or ringing for. `finished` are the ones it's done with. A push
    /// that can't be a live call is reported under a new ID, so it never touches a real one. `isOn` is false once
    /// ringing has been turned off, and then nothing rings.
    public static func plan(
        _ push: CallPush?, isOn: Bool = true, account: String?, registration: CallRegistration.Reading, book: CallerBook.Reading,
        current: UUID?, finished: Set<UUID>, now: Date = Date(), spare: UUID = UUID()
    ) -> RingPlan {
        guard let push else { return RingPlan(report: spare, caller: nil, next: .end(.malformed)) }
        guard isOn else { return RingPlan(report: spare, caller: nil, next: .end(.off)) }
        if push.call == current { return RingPlan(report: push.call, caller: nil, next: .already) }
        var caller: CallerBook.Caller?
        var isBlocked = false
        switch registration {
        // Not unlocked since it started. The account and the names can't be read, and the server has already
        // checked the caller, so it rings without a name. Whose call it is gets checked once they can be.
        case .locked: break
        case .empty, .kept:
            guard let account else { return RingPlan(report: spare, caller: nil, next: .end(.signedOut)) }
            guard case .kept(let kept) = registration, kept.isFor(push.registration, account: account) else {
                return RingPlan(report: spare, caller: nil, next: .end(.otherAccount))
            }
            if case .book(let book) = book, book.account == account {
                isBlocked = book.blocked.contains(push.room)
                caller = book.callers[push.room]
            }
        }
        if isBlocked { return RingPlan(report: spare, caller: nil, next: .end(.blocked)) }
        if finished.contains(push.call) { return RingPlan(report: spare, caller: caller, next: .end(.finished)) }
        if now.timeIntervalSince(push.sentAt) >= ringSeconds {
            return RingPlan(report: spare, caller: caller, next: .end(.tooLate(push)))
        }
        if current != nil { return RingPlan(report: push.call, caller: caller, next: .end(.busy(push))) }
        return RingPlan(report: push.call, caller: caller, next: .ring(push))
    }

    /// Apple doesn't allow CallKit in apps from its China store. There, and on a phone set to China, calls ring
    /// inside Totality and arrive as ordinary alerts, and this phone never asks for a call token.
    public static func allowsCallKit(storefront: String?, region: String?) -> Bool {
        storefront != "CHN" && region != "CN"
    }
}

/// How often one chat may ring this phone while Totality is open, when a call comes over the chat and not by
/// push. The same limit the server keeps for pushes (`RINGS_PER_CHAT` in server/matrix-guard).
public struct RingLimit: Sendable {
    public static let most = 5
    public static let window: TimeInterval = 10 * 60
    private var rings: [String: [UUID: Date]] = [:]

    public init() {}

    /// Whether this call may ring. One call counts once, however many times it's asked about.
    public mutating func allows(_ call: UUID, in room: String, now: Date = Date()) -> Bool {
        var recent = (rings[room] ?? [:]).filter { now.timeIntervalSince($0.value) < Self.window }
        defer { rings[room] = recent }
        if recent[call] != nil { return true }
        guard recent.count < Self.most else { return false }
        recent[call] = now
        return true
    }
}

/// The Calls switches on the Notifications page. They stay on this iPhone.
@MainActor
@Observable
public final class CallSettings {
    public static let shared = CallSettings()

    /// Whether calls ring through iOS, as phone calls do, even with Totality closed.
    public var ringsLikePhone: Bool {
        didSet { save(ringsLikePhone, "calls.rings", oldValue) }
    }
    /// Off to begin with: iOS can sync the Phone app's Recents through iCloud.
    public var showsInRecents: Bool {
        didSet { save(showsInRecents, "calls.recents", oldValue) }
    }
    /// The app sets this where CallKit may be used. Elsewhere the switches would do nothing, so they're hidden.
    public var isAvailable = false
    @ObservationIgnored public var changed: (@MainActor () -> Void)?
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = SharedContainer.defaults) {
        self.defaults = defaults
        ringsLikePhone = defaults.object(forKey: "calls.rings") as? Bool ?? true
        showsInRecents = defaults.bool(forKey: "calls.recents")
    }

    private func save(_ value: Bool, _ key: String, _ old: Bool) {
        guard value != old else { return }
        defaults.set(value, forKey: key)
        changed?()
    }
}
