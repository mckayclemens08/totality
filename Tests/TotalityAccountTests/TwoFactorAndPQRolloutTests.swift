import Foundation
import Testing
import TotalityCore
@testable import TotalityAccount

@Suite("2FA policy (B7) and hybrid PQ 90-day rollout (B10)")
struct TwoFactorAndPQRolloutTests {
    @Test func twoFactorPolicyRequiresForPublicGroupManagersAndRecoversWithKey() {
        #expect(TwoFactorPolicy.isRequired(isPublicGroupManager: false) == false)
        #expect(TwoFactorPolicy.isRequired(isPublicGroupManager: true) == true)
        #expect(TwoFactorPolicy.statusLabel(enabled: false, isPublicGroupManager: false) == "Recommended")
        #expect(TwoFactorPolicy.statusLabel(enabled: false, isPublicGroupManager: true) == "Required")
        #expect(TwoFactorPolicy.statusLabel(enabled: true, isPublicGroupManager: true) == "On")
        #expect(TwoFactorPolicy.recoveryUsesRecoveryKey == true)
        #expect(TwoFactorPolicy.requirementMessage(isPublicGroupManager: true).contains("recovery key"))
    }

    @Test func hybridPQRolloutEnforces90DayLegacyWindowAndRejectsUnknown() {
        let start = Date(timeIntervalSince1970: 1_766_000_000)
        // Before rollout starts: v1 still accepted.
        #expect(HybridPQRollout.evaluate(envelopeVersion: 1, rolloutStartedAt: nil, now: start) == .accept(.classicalV1))
        // Day 89: v1 still accepted.
        #expect(HybridPQRollout.evaluate(envelopeVersion: 1, rolloutStartedAt: start, now: start.addingTimeInterval(89 * 86_400)) == .accept(.classicalV1))
        // Day 90+: v1 must update.
        #expect(HybridPQRollout.evaluate(envelopeVersion: 1, rolloutStartedAt: start, now: start.addingTimeInterval(90 * 86_400)) == .updateRequired)
        // v2 hybrid PQ always accepted.
        #expect(HybridPQRollout.evaluate(envelopeVersion: 2, rolloutStartedAt: start, now: start.addingTimeInterval(365 * 86_400)) == .accept(.hybridPQV2))
        // Unknown versions always fail closed.
        #expect(HybridPQRollout.evaluate(envelopeVersion: 0, rolloutStartedAt: start, now: start) == .rejectUnknownVersion(0))
        #expect(HybridPQRollout.evaluate(envelopeVersion: 99, rolloutStartedAt: start, now: start) == .rejectUnknownVersion(99))
    }
}
