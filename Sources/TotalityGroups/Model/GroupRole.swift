import Foundation

/// What someone may do in a group: their power level in the group's rooms. The server enforces membership
/// and power; every device checks posts against the sender's level again before using them.
public enum GroupRole: Int, Codable, Sendable, Comparable, CaseIterable, Identifiable {
    /// Reads and posts only in the channels they're added to.
    case guest = 10
    /// Reads and posts in every channel.
    case member = 50
    /// Invites, removes and changes roles below Admin, and changes channels and settings.
    case admin = 75
    /// Made the group, so outranks everyone in every room. There is one.
    case owner = 100

    public var id: Int { rawValue }

    /// The role a power level gives. Anything between two rounds down; below Guest is no role.
    public init?(level: Int) {
        guard let role = Self.allCases.reversed().first(where: { level >= $0.rawValue }) else { return nil }
        self = role
    }

    public static func < (a: GroupRole, b: GroupRole) -> Bool { a.rawValue < b.rawValue }

    public var name: String {
        switch self {
        case .guest: "Guest"
        case .member: "Member"
        case .admin: "Admin"
        case .owner: "Owner"
        }
    }

    /// Admins and the owner manage the group.
    public var manages: Bool { self >= .admin }

    /// Whether someone with this role may give `target` to, or remove, someone who is now `current`.
    public func canChange(_ current: GroupRole, to target: GroupRole) -> Bool {
        manages && current < self && target < self && current != .owner
    }

    /// The roles this one can hand out. Guest waits for choosing a guest's channels one by one; until then a
    /// guest would either see nothing or everything.
    public var grantable: [GroupRole] { Self.allCases.filter { $0 < self && $0 != .owner && $0 != .guest } }

    /// The level every room is made with: who may invite, remove, redact and change the room.
    public static let manageLevel = GroupRole.admin.rawValue
}
