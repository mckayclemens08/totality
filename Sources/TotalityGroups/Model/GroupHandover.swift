import Foundation
import TotalityCore

/// One step of handing a group over, posted in the group's old room. Apps from before handovers skip these.
/// See `docs/groups-handover-design.md`.
struct HandoverStep: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case offer, accept, decline, cancel
        /// What the new owner had before the old one let them into everything, and that they have it again.
        case lent, returned
        /// What deleting someone else's post took before the owner's phone raised it, and that it's back.
        case locked, unlocked
        /// Which of the new owner's devices is moving the group, and for how long.
        case lease
        /// One room and the new one that follows it.
        case moved
        /// A doc nobody can open any more, so it has nothing to move.
        case left
        /// The forum, calendar, wiki and docs are being copied, so changes there wait a moment.
        case copying
        case finished
    }

    var v = 1
    var handover: Kind
    /// The offer this belongs to.
    var id: UUID
    var to: String?
    /// In an offer: whether the old owner had invite links, which stop working.
    var links: Bool?
    var old: String?
    var new: String?
    /// In `locked`: what it took before. In `lent`: their level and role in the group, or what one doc's own list gave
    /// them, nil when it didn't name them.
    var level: Int?
    var role: UUID?
    var access: GroupDocAccess?
    /// Every step of the move names the device that holds the lease.
    var device: String?
    var seconds: Int?

    static func offer(_ id: UUID, to heir: String, links: Bool = false) -> Self {
        Self(handover: .offer, id: id, to: heir.lowercased(), links: links ? true : nil)
    }
    static func accept(_ id: UUID) -> Self { Self(handover: .accept, id: id) }
    static func decline(_ id: UUID) -> Self { Self(handover: .decline, id: id) }
    static func cancel(_ id: UUID) -> Self { Self(handover: .cancel, id: id) }
    static func lent(_ id: UUID, level: Int, role: UUID?) -> Self { Self(handover: .lent, id: id, level: level, role: role) }
    static func lent(_ id: UUID, doc: String, access: GroupDocAccess?) -> Self { Self(handover: .lent, id: id, old: doc, access: access) }
    static func returned(_ id: UUID) -> Self { Self(handover: .returned, id: id) }
    static func locked(_ id: UUID, from level: Int) -> Self { Self(handover: .locked, id: id, level: level) }
    static func unlocked(_ id: UUID) -> Self { Self(handover: .unlocked, id: id) }
    static func lease(_ id: UUID, device: String) -> Self {
        Self(handover: .lease, id: id, device: device, seconds: Int(GroupHandover.leaseTime))
    }
    static func moved(_ id: UUID, from old: String, to new: String, device: String) -> Self {
        Self(handover: .moved, id: id, old: old, new: new, device: device)
    }
    static func left(_ id: UUID, _ old: String) -> Self { Self(handover: .left, id: id, old: old) }
    static func copying(_ id: UUID, device: String) -> Self { Self(handover: .copying, id: id, device: device) }
    static func finished(_ id: UUID, device: String) -> Self { Self(handover: .finished, id: id, device: device) }

    func encoded() throws -> String { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }

    static func decode(_ body: String) -> Self? {
        guard body.utf8.count <= 4_096, let step = try? JSONDecoder().decode(Self.self, from: Data(body.utf8)), step.v == 1 else { return nil }
        return step
    }
}

/// Where a handover stands, worked out from the old room's posts alone, so either phone can carry on after a crash.
/// The old owner owns the group until `finished`.
public struct GroupHandover: Hashable, Sendable {
    public enum Phase: Hashable, Sendable { case none, asked, declined, moving, finished }

    /// What an app that understands handovers says it does.
    static let feature = "handover"
    static let answerTime: TimeInterval = 7 * 24 * 60 * 60
    /// How long changes wait for a copy that never says it's done.
    static let copyTime: TimeInterval = 15 * 60
    /// How long a device that went quiet keeps the others from carrying on.
    static let leaseTime: TimeInterval = 10 * 60
    /// How long the server lets people be brought along without counting. The owner's phone renews it at each start.
    static let moveTime: TimeInterval = 7 * 24 * 60 * 60

    /// What the old owner's phone gave the new owner so they can make the copies, and what they had before.
    struct Lent: Codable, Hashable, Sendable {
        let to: String
        var level: Int?
        var role: UUID?
        /// By doc: what its own list gave them, nil when it didn't name them.
        var docs: [String: GroupDocAccess?] = [:]
    }

    struct Lease: Hashable, Sendable {
        let device: String
        let until: Date
    }

    /// The old room's creator, as the server gives it.
    public let owner: String
    /// The group's own room. It always has to be followed by a new one.
    let room: String
    public private(set) var phase = Phase.none
    private(set) var id: UUID?
    public private(set) var heir: String?
    private(set) var askedAt: Date?
    private(set) var declinedAt: Date?
    private(set) var hadLinks = false
    /// The new owner's word for which room follows which. A phone follows one only once it sees who made it.
    private(set) var moved: [String: String] = [:]
    private(set) var left: Set<String> = []
    /// New rooms of a move that was called off.
    private(set) var abandoned: Set<String> = []
    /// Moves that were called off, by offer, and whose they were: that phone may have empty rooms to leave.
    private(set) var cancelled: [UUID: String] = [:]
    private(set) var copyingAt: Date?
    private(set) var lease: Lease?
    /// Kept after a move is called off, until it's all been given back.
    private(set) var lent: Lent?
    /// What deleting others' posts took before `locked`, until it's put back.
    private(set) var lockedFrom: Int?
    private(set) var lockID: UUID?
    /// The latest offer, whatever came of it.
    private(set) var lastID: UUID?
    /// A post by either of the two is missing since the offer. It may have been the one that called this off, so
    /// nothing is handed over until the owner cancels and asks again.
    public private(set) var hasGap = false
    private var used: Set<UUID> = []

    init(owner: String, room: String) {
        self.owner = owner.lowercased()
        self.room = room
    }

    /// `sender` and `date` come from the server, never from the post. `people` are those the group's room had then,
    /// and `rooms` every room the group listed then, its own included.
    /// Returns false for a step that counts for nothing.
    @discardableResult
    mutating func take(_ step: HandoverStep, from sender: String, at date: Date, people: Set<String>, rooms: Set<String>) -> Bool {
        let sender = sender.lowercased()
        if step.handover == .offer {
            guard sender == owner, phase != .moving, phase != .finished, lent == nil, let to = step.to?.lowercased(),
                  to != owner, people.contains(to), used.insert(step.id).inserted else { return false }
            (phase, id, heir, askedAt, declinedAt, moved, left, copyingAt) = (.asked, step.id, to, date, nil, [:], [], nil)
            hadLinks = step.links == true
            (lastID, hasGap, lease) = (step.id, false, nil)
            return true
        }
        if step.handover == .locked {
            // Said before it's raised and before the offer, so a phone that stops in between knows what to put back.
            guard sender == owner, phase != .finished, lockID == nil, let level = step.level else { return false }
            (lockID, lockedFrom) = (step.id, level)
            return true
        }
        if step.handover == .unlocked {
            guard sender == owner, step.id == lockID else { return false }
            (lockID, lockedFrom) = (nil, nil)
            return true
        }
        if step.handover == .returned {
            guard sender == owner, step.id == lastID, phase == .none, lent != nil else { return false }
            lent = nil
            return true
        }
        guard step.id == id else { return false }
        /// Only the device whose turn it is moves anything, so one that was asleep can't undo what another did.
        let isTurn = sender == heir && phase == .moving && step.device != nil && step.device == lease?.device
            && lease.map { date < $0.until } == true
        switch step.handover {
        case .offer, .returned, .locked, .unlocked:
            return false
        case .lent:
            guard sender == owner, phase == .moving, let heir else { return false }
            var now = lent ?? Lent(to: heir)
            // The first one stands: one said again after a crash would name what they were lent.
            if let doc = step.old {
                guard rooms.contains(doc), now.docs[doc] == nil else { return false }
                now.docs.updateValue(step.access, forKey: doc)
            } else {
                guard let level = step.level, now.level == nil else { return false }
                (now.level, now.role) = (level, step.role)
            }
            lent = now
        case .lease:
            guard sender == heir, phase == .moving, let device = step.device, !device.isEmpty, let seconds = step.seconds, seconds > 0,
                  lease.map({ $0.device == device || date >= $0.until }) ?? true else { return false }
            lease = Lease(device: device, until: date + min(TimeInterval(seconds), Self.leaseTime))
        case .cancel:
            // Until it's finished the group is still the old owner's, and all of it still works. Without this, a new
            // owner whose phone never comes back would leave it stuck.
            guard sender == owner, phase == .asked || phase == .moving else { return false }
            if phase == .moving, let heir { cancelled[step.id] = heir }
            abandoned.formUnion(moved.values)
            (phase, id, heir, askedAt, moved, left, copyingAt) = (.none, nil, nil, nil, [:], [], nil)
            (lease, hasGap) = (nil, false)
        case .accept, .decline:
            guard sender == heir, phase == .asked, !hasGap, !hasExpired(at: date) else { return false }
            phase = step.handover == .accept ? .moving : .declined
            if phase == .declined { declinedAt = date }
        case .moved:
            // The first one stands, so a phone that tried twice can't send people to two rooms.
            guard isTurn, let old = step.old, let new = step.new, rooms.contains(old),
                  GroupNames.isRoomID(new), !rooms.contains(new), !abandoned.contains(new), moved[old] == nil,
                  !moved.values.contains(new) else { return false }
            moved[old] = new
            left.remove(old)
        case .left:
            guard sender == heir || sender == owner, phase == .moving, let old = step.old, old != room, rooms.contains(old),
                  moved[old] == nil else { return false }
            left.insert(old)
        case .copying:
            guard isTurn else { return false }
            copyingAt = date
        case .finished:
            guard isTurn, !hasGap, moved[room] != nil, rooms.isSubset(of: left.union(moved.keys)) else { return false }
            phase = .finished
        }
        return true
    }

    /// A post by one of the two was deleted, or can't be read here.
    mutating func missed(from sender: String, at date: Date) {
        guard phase == .asked || phase == .moving, let askedAt, date >= askedAt,
              sender.lowercased() == owner || sender.lowercased() == heir else { return }
        hasGap = true
    }

    func hasExpired(at now: Date) -> Bool {
        askedAt.map { now.timeIntervalSince($0) >= Self.answerTime } ?? false
    }

    /// It came to nothing, or there never was an offer.
    func isOver(at now: Date) -> Bool { phase == .none || phase == .declined || (phase == .asked && hasExpired(at: now)) }

    /// Whole days left to answer, never below 1 while it can still be answered.
    func daysLeft(at now: Date) -> Int {
        guard let askedAt else { return 0 }
        return max(0, Int(((Self.answerTime - now.timeIntervalSince(askedAt)) / 86_400).rounded(.up)))
    }

    func isCopying(at now: Date) -> Bool {
        phase == .moving && copyingAt.map { now.timeIntervalSince($0) < Self.copyTime } ?? false
    }
}

/// Points everything that names a room or doc of the old group at the new one.
struct HandoverLinks {
    private var pairs: [(old: String, new: String)] = []

    init(rooms: [String: String], ids: [UUID: UUID] = [:]) {
        // A link holds the room's ID as it is or escaped, so both are looked for, longest first.
        for (old, new) in rooms {
            let was = String(old.dropFirst()), now = String(new.dropFirst())
            pairs.append((was, now))
            let escaped = Self.escaped(was)
            if escaped != was { pairs.append((escaped, Self.escaped(now))) }
        }
        for (old, new) in ids {
            pairs.append((old.uuidString, new.uuidString))
            pairs.append((old.uuidString.lowercased(), new.uuidString.lowercased()))
        }
        pairs.sort { ($0.old.count, $0.old) > ($1.old.count, $1.old) }
    }

    private static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~"))) ?? text
    }

    func apply(_ text: String) -> String {
        pairs.reduce(text) { $1.old.isEmpty ? $0 : $0.replacingOccurrences(of: $1.old, with: $1.new) }
    }

    /// Room IDs and links have nothing JSON writes differently, so the encoded form can be changed directly.
    func apply(_ data: Data) -> Data { Data(apply(String(decoding: data, as: UTF8.self)).utf8) }
}

/// A group this phone followed to its new owner's rooms.
struct GroupFollow: Codable, Equatable, Sendable {
    /// What's still to be brought along.
    enum Chore: String, Codable, Sendable, CaseIterable { case mutes, answers, oldLinks, newLink, allowance, articles }

    /// Someone the new owner's phone couldn't bring along, and the level they had.
    struct Missing: Codable, Equatable, Sendable { let username: String, level: Int }

    let old: String
    let heir: String
    /// Old rooms and the ones that follow them.
    var rooms: [String: String]
    /// A room the old group listed. Anyone who managed it could list one that isn't the group's.
    struct Listed: Codable, Hashable, Sendable {
        let room: String
        let isDoc: Bool
        let adminsOnly: Bool
    }

    /// The old group's own room and those this phone has seen say they're its rooms. Nobody leaves, or is taken out of,
    /// any other on their own.
    var verified: Set<String> = []
    /// The rest, looked at again until they say either way.
    var unverified: Set<Listed> = []
    var oldOwner: String?
    /// The new group is shown and the old one isn't. False while the new owner's phone is about to finish.
    var isDone = false
    var chores: Set<Chore> = []
    /// Old rooms where this phone has ended the server's allowance.
    var ended: Set<String>?
    /// This person was the owner and hasn't chosen to stay or leave.
    var asksToStay = false
    var missing: [Missing] = []
    /// This person had links of their own from before. They end once this phone has ended them.
    var hadLinks = false
}

/// One device's turn to move a group, by a clock nobody can set.
struct HandoverTurn: Equatable, Sendable {
    let offer: UUID
    let ends: ContinuousClock.Instant
}

/// How far this phone has got with a move it's making or helping.
struct GroupHandoverWork: Equatable {
    enum State: Equatable {
        case working
        /// The old owner's phone still has to let the new owner into everything.
        case waitsForOwner
        /// The server takes no more invitations for now.
        case paused
        /// Another of this person's devices is moving it, or began the copies and left some.
        case otherDevice
        case failed(String)
    }

    var state = State.working
    /// Channels that have their new room.
    var moved = 0
    /// What it's moving now, for the words when that fails.
    var place: String?
    /// Tried again on its own from then on.
    var retry: Date?
}

/// What a group's page says about its handover. Usernames, for the view to show as names.
public enum GroupHandoverCard: Equatable, Sendable {
    case waiting(for: String, days: Int)
    case asked(by: String)
    /// `needsUpdate` are admins whose app would undo what's moved.
    case moving(Int, of: Int, waitsFor: String?, needsUpdate: [String], isPaused: Bool, isElsewhere: Bool, canCancel: Bool)
    /// A post is missing, so it can't go on. Only the owner can cancel it.
    case broken(owner: String, canCancel: Bool)
    /// It was called off, and the owner's phone hasn't taken back all they were given.
    case takingBack(from: String)
    case failed(String, moved: Int, of: Int)
    case declined(by: String)
    case unanswered(by: String)
    /// For the old owner.
    case finished(owner: String)
    case missing([String])
}
