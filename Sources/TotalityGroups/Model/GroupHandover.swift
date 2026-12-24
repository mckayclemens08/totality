import Foundation

/// One step of handing a group over, posted in the group's old room.
/// Nothing in the app posts or reads these yet: see `docs/groups-handover-design.md`.
struct HandoverStep: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case offer, accept, decline, cancel, moved, finished }

    var v = 1
    var handover: Kind
    /// The offer this belongs to.
    var id: UUID
    var to: String?
    var old: String?
    var new: String?

    static func offer(_ id: UUID, to heir: String) -> Self { Self(handover: .offer, id: id, to: heir.lowercased()) }
    static func accept(_ id: UUID) -> Self { Self(handover: .accept, id: id) }
    static func decline(_ id: UUID) -> Self { Self(handover: .decline, id: id) }
    static func cancel(_ id: UUID) -> Self { Self(handover: .cancel, id: id) }
    static func moved(_ id: UUID, from old: String, to new: String) -> Self { Self(handover: .moved, id: id, old: old, new: new) }
    static func finished(_ id: UUID) -> Self { Self(handover: .finished, id: id) }
}

/// Where a handover stands, worked out from the old room's posts alone, so either phone can carry on after a crash.
/// The old owner owns the group until `isFinished`.
struct GroupHandover: Equatable, Sendable {
    enum Phase: Equatable, Sendable { case none, asked, declined, moving, finished }

    static let answerTime: TimeInterval = 7 * 24 * 60 * 60

    /// The old room's creator, as the server gives it.
    let owner: String
    private(set) var phase = Phase.none
    private(set) var id: UUID?
    private(set) var heir: String?
    private(set) var askedAt: Date?
    /// The new owner's word for which room follows which. Use `successor(of:creator:)` to act on it.
    private(set) var moved: [String: String] = [:]
    private var used: Set<UUID> = []

    init(owner: String) { self.owner = owner.lowercased() }

    /// `sender` and `date` come from the server, never from the post. `people` are those in the group's room then,
    /// and `rooms` every room the group listed then, its own included.
    /// Returns false for a step that counts for nothing.
    @discardableResult
    mutating func take(_ step: HandoverStep, from sender: String, at date: Date, people: Set<String>, rooms: Set<String>) -> Bool {
        let sender = sender.lowercased()
        if step.handover == .offer {
            guard sender == owner, phase != .moving, phase != .finished, let to = step.to?.lowercased(),
                  to != owner, people.contains(to), used.insert(step.id).inserted else { return false }
            (phase, id, heir, askedAt, moved) = (.asked, step.id, to, date, [:])
            return true
        }
        guard step.id == id else { return false }
        switch step.handover {
        case .offer:
            return false
        case .cancel:
            // After accepting, rooms may already have moved. Going back would leave two halves.
            guard sender == owner, phase == .asked else { return false }
            (phase, id, heir, askedAt) = (.none, nil, nil, nil)
        case .accept, .decline:
            guard sender == heir, phase == .asked, people.contains(sender), !hasExpired(at: date) else { return false }
            phase = step.handover == .accept ? .moving : .declined
        case .moved:
            // The first one stands, so a phone that tried twice can't send people to two rooms.
            guard sender == heir, phase == .moving, let old = step.old, let new = step.new, rooms.contains(old),
                  GroupNames.isRoomID(new), !rooms.contains(new), moved[old] == nil, !moved.values.contains(new) else { return false }
            moved[old] = new
        case .finished:
            guard sender == heir, phase == .moving, !rooms.isEmpty, rooms.isSubset(of: moved.keys) else { return false }
            phase = .finished
        }
        return true
    }

    func hasExpired(at now: Date) -> Bool {
        askedAt.map { now.timeIntervalSince($0) >= Self.answerTime } ?? false
    }

    /// The room to follow `old` into. `creator` is who the server says made the new room; anyone but the new owner
    /// means it isn't theirs to hand out.
    func successor(of old: String, creator: (String) -> String?) -> String? {
        guard let new = moved[old], let heir, creator(new)?.lowercased() == heir else { return nil }
        return new
    }

    /// The next room the new owner's phone has to make. The group's own room is last: once people follow it,
    /// everything it lists is already there.
    func next(in rooms: [String], group: String) -> String? {
        guard phase == .moving else { return nil }
        return rooms.first { $0 != group && moved[$0] == nil } ?? (moved[group] == nil ? group : nil)
    }
}
