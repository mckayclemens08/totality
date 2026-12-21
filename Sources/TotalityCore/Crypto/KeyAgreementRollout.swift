import Foundation

/// Decision B10: hybrid post-quantum key-agreement rollout policy with a 90-day transition window for old clients.
/// Unknown envelope versions always fail closed (no silent downgrade).
public enum KeyAgreementSuite: UInt8, Sendable, Equatable {
    case classicalV1 = 1
    case hybridPQV2 = 2
}

public enum HybridPQRollout {
    /// Days classical v1 clients remain accepted after hybrid PQ rollout starts.
    public static let legacyWindowDays = 90
    public static let legacyWindow: TimeInterval = TimeInterval(legacyWindowDays) * 86_400

    public enum Decision: Equatable, Sendable {
        case accept(KeyAgreementSuite)
        case updateRequired
        case rejectUnknownVersion(UInt8)
    }

    public static func evaluate(envelopeVersion: UInt8, rolloutStartedAt: Date?, now: Date) -> Decision {
        guard let suite = KeyAgreementSuite(rawValue: envelopeVersion) else {
            return .rejectUnknownVersion(envelopeVersion)
        }
        switch suite {
        case .hybridPQV2:
            return .accept(.hybridPQV2)
        case .classicalV1:
            guard let rolloutStartedAt else { return .accept(.classicalV1) }
            if now.timeIntervalSince(rolloutStartedAt) >= legacyWindow {
                return .updateRequired
            }
            return .accept(.classicalV1)
        }
    }
}
