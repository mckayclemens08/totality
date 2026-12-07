import Foundation

struct BlueskyAvailability {
    static let lifetime: Duration = .seconds(300)
    private(set) var expires: ContinuousClock.Instant?
    private(set) var generation = 0

    func allows(at now: ContinuousClock.Instant) -> Bool {
        expires.map { now < $0 } ?? false
    }

    static func isApproval(_ data: Data, status: Int) -> Bool {
        struct Config: Decodable { let showBlueskyInForYou: Bool }
        return status == 200 && (try? JSONDecoder().decode(Config.self, from: data))?.showBlueskyInForYou == true
    }

    static func remainingLifetime(age: String?) -> Duration? {
        guard let age else { return lifetime }
        guard let seconds = Int(age), seconds >= 0, .seconds(seconds) < lifetime else { return nil }
        return lifetime - .seconds(seconds)
    }

    mutating func approve(at now: ContinuousClock.Instant, for duration: Duration = BlueskyAvailability.lifetime) {
        expires = now.advanced(by: duration)
    }

    mutating func invalidate() {
        expires = nil
        generation += 1
    }
}
