/// A fresh answer about someone's rights in a doc.
public enum RightsCheck: Equatable, Sendable {
    case yes, no, cantSay

    public static func ask(_ level: (@MainActor @Sendable () async -> Int?)?, atLeast needed: Int) async -> RightsCheck {
        guard let level, let now = await level() else { return .cantSay }
        return now >= needed ? .yes : .no
    }

    public var refusal: String? {
        switch self {
        case .yes: nil
        case .no: "You can no longer publish from this doc."
        case .cantSay: "Can’t check right now. Try again."
        }
    }
}
