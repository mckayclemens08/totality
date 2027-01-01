import Foundation

/// One network route a call may connect over. Routes found after the first two seconds follow the invitation or
/// answer in their own signal (D4 / GAP-04).
public struct VoiceCandidate: Codable, Sendable, Equatable {
    public let candidate: String
    public let sdpMid: String?
    public let sdpMLineIndex: Int32

    public init(candidate: String, sdpMid: String?, sdpMLineIndex: Int32) {
        self.candidate = candidate
        self.sdpMid = sdpMid
        self.sdpMLineIndex = sdpMLineIndex
    }

    fileprivate var isValidRoute: Bool {
        sdpMLineIndex >= 0 && candidate.hasPrefix("candidate:") &&
            candidate.utf8.count <= 2048 && !candidate.contains(where: { $0.isNewline })
    }
}

/// Routes that came before their call was ready for them. Anyone in the chat can send them, so both the calls
/// remembered and the routes for each are limited.
public struct WaitingRoutes: Sendable {
    public static let mostCalls = 4
    public static let mostRoutes = 128
    private var waiting: [(call: UUID, routes: [VoiceCandidate])] = []

    public init() {}

    public mutating func add(_ routes: [VoiceCandidate], for call: UUID) {
        var held = take(call)
        held += routes.prefix(max(0, Self.mostRoutes - held.count))
        waiting.append((call, held))
        if waiting.count > Self.mostCalls { waiting.removeFirst() }
    }

    public mutating func take(_ call: UUID) -> [VoiceCandidate] {
        guard let index = waiting.firstIndex(where: { $0.call == call }) else { return [] }
        return waiting.remove(at: index).routes
    }
}

/// Bounded initial ICE gathering policy so phones ring within 2 seconds instead of waiting for every route.
public enum IceGatherPolicy {
    /// Maximum time to wait for initial candidates before sending the SDP offer/answer.
    public static let initialWait: TimeInterval = 2.0
    public static let pollStepMilliseconds: Int = 100
    public static func nextPoll(after elapsed: Duration) -> Duration? {
        let remaining = Duration.seconds(initialWait) - elapsed
        guard remaining > .zero else { return nil }
        return min(.milliseconds(pollStepMilliseconds), remaining)
    }
    public static var maxPollIterations: Int {
        Int((initialWait * 1000.0) / Double(pollStepMilliseconds))
    }

    /// Returns true when we should stop waiting and send the SDP immediately.
    public static func shouldSendSDP(isComplete: Bool, hasSDP: Bool, elapsed: TimeInterval) -> Bool {
        guard hasSDP else { return false }
        return isComplete || elapsed >= initialWait
    }
}

/// One step of a voice call, sent through the encrypted chat as a hidden note (`QuietNote`): the invitation, the
/// answer, routes found late, or the end of it.
public struct VoiceSignal: Codable, Sendable, Equatable {
    public static let messageType = "app.totality.voice.v1"
    public enum Kind: String, Codable, Sendable {
        case invite, answer, end, decline

        /// What the chat list and an alert say for it.
        public var words: String {
            switch self {
            case .invite: "Voice call"
            case .answer: "Voice call answered"
            case .end: "Voice call ended"
            case .decline: "Voice call declined"
            }
        }
    }
    public let id: UUID
    public let kind: Kind
    public let sdp: String?
    private let candidates: [VoiceCandidate]?

    public init(id: UUID, kind: Kind, sdp: String?) {
        self.id = id
        self.kind = kind
        self.sdp = sdp
        candidates = nil
    }

    /// Later routes go as an answer with no description. Versions from before routes were sent on their own ignore
    /// one of those: their call code wants a description, and their alerts are silent for every answer. A kind of its
    /// own, or an event of Matrix's own, would make their phones sound for each batch.
    private init(id: UUID, routes: [VoiceCandidate]) {
        self.id = id
        kind = .answer
        sdp = nil
        candidates = routes
    }

    /// The routes this signal carries, or nil when it's a step of the call.
    public var routes: [VoiceCandidate]? { candidates }

    static let mostRoutes = 32
    /// Well under the 24,000 bytes every version reads. One over that would show as a message.
    static let mostBytes = 16_000

    /// As many signals as the routes need. A burst can pass both limits. A route no phone would take is left out.
    public static func carrying(_ routes: [VoiceCandidate], call id: UUID) -> [VoiceSignal] {
        let encoder = JSONEncoder()
        guard let envelope = try? encoder.encode(VoiceSignal(id: id, routes: [])).count else { return [] }
        var signals: [VoiceSignal] = [], batch: [VoiceCandidate] = [], bytes = envelope
        for route in routes where route.isValidRoute {
            guard let size = try? encoder.encode(route).count + 1, envelope + size < mostBytes else { continue }
            if batch.count == mostRoutes || bytes + size >= mostBytes {
                signals.append(VoiceSignal(id: id, routes: batch))
                batch = []
                bytes = envelope
            }
            bytes += size
            batch.append(route)
        }
        if !batch.isEmpty { signals.append(VoiceSignal(id: id, routes: batch)) }
        return signals
    }

    /// The hidden note this signal is sent as.
    public func note() throws -> String {
        try QuietNote.content(type: Self.messageType, payload: String(decoding: JSONEncoder().encode(self), as: UTF8.self), words: kind.words)
    }

    /// The signal in a hidden note, or nil when the note is something else.
    public init?(type: String, payload: String) {
        guard type == Self.messageType, payload.utf8.count < 24_000,
              let signal = try? JSONDecoder().decode(VoiceSignal.self, from: Data(payload.utf8)) else { return nil }
        if let routes = signal.candidates {
            guard signal.kind == .answer, signal.sdp == nil, (1...Self.mostRoutes).contains(routes.count),
                  routes.allSatisfy(\.isValidRoute) else { return nil }
        }
        self = signal
    }
}
