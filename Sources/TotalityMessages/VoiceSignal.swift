import Foundation

/// A single ICE network route sent via Matrix `m.call.candidates` (trickle ICE, D4 / GAP-04).
/// Older phones ignore `m.call.candidates` and keep connecting via the candidates in the initial SDP.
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

/// Matrix `m.call.candidates` payload carrying late ICE candidates after the initial 2-second ring window.
public struct VoiceCandidatesPacket: Codable, Sendable, Equatable {
    public static let matrixEventType = "m.call.candidates"
    public let callId: String
    public let version: Int
    public let candidates: [VoiceCandidate]

    enum CodingKeys: String, CodingKey {
        case callId = "call_id"
        case version
        case candidates
    }

    public init(callId: UUID, candidates: [VoiceCandidate]) {
        self.callId = callId.uuidString
        self.version = 1
        self.candidates = candidates
    }

    public var callUUID: UUID? { UUID(uuidString: callId) }

    /// A burst collected before the offer can exceed both the route count and wire size limits.
    public static func batches(callID: UUID, routes: [VoiceCandidate]) -> [VoiceCandidatesPacket] {
        var packets: [VoiceCandidatesPacket] = []
        var batch: [VoiceCandidate] = []
        let encoder = JSONEncoder()
        guard let envelope = try? encoder.encode(VoiceCandidatesPacket(callId: callID, candidates: [])).count else { return [] }
        var bytes = envelope
        for route in routes where route.isValidRoute {
            guard let size = try? encoder.encode(route).count, envelope + size < 16_000 else { continue }
            if batch.count == 32 || bytes + size + (batch.isEmpty ? 0 : 1) >= 16_000 {
                packets.append(VoiceCandidatesPacket(callId: callID, candidates: batch))
                batch = []
                bytes = envelope
            }
            bytes += size + (batch.isEmpty ? 0 : 1)
            batch.append(route)
        }
        if !batch.isEmpty { packets.append(VoiceCandidatesPacket(callId: callID, candidates: batch)) }
        return packets
    }

    /// Encodes the Matrix `m.call.candidates` event body as JSON.
    public func encodedJSON() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    /// Decodes a validated `m.call.candidates` JSON body, rejecting oversized or empty packets.
    public static func decode(json: String) -> VoiceCandidatesPacket? {
        guard json.utf8.count < 16_000,
              let packet = try? JSONDecoder().decode(VoiceCandidatesPacket.self, from: Data(json.utf8)),
              packet.callUUID != nil,
              !packet.candidates.isEmpty,
              packet.candidates.count <= 32 else { return nil }
        return packet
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
/// answer, or the end of it.
public struct VoiceSignal: Codable, Sendable, Equatable {
    public static let messageType = "app.totality.voice.v1"
    public enum Kind: String, Codable, Sendable {
        case invite, answer, end, decline, candidates

        /// What the chat list and an alert say for it.
        public var words: String {
            switch self {
            case .invite: "Voice call"
            case .answer: "Voice call answered"
            case .end: "Voice call ended"
            case .decline: "Voice call declined"
            case .candidates: "Voice call routes"
            }
        }
    }
    public let id: UUID
    public let kind: Kind
    public let sdp: String?
    public let candidates: [VoiceCandidate]?

    public init(id: UUID, kind: Kind, sdp: String?, candidates: [VoiceCandidate]? = nil) {
        self.id = id
        self.kind = kind
        self.sdp = sdp
        self.candidates = candidates
    }

    /// The signal in a hidden note, or nil when the note is something else.
    public init?(type: String, payload: String) {
        guard type == Self.messageType, payload.utf8.count < 24_000,
              let signal = try? JSONDecoder().decode(VoiceSignal.self, from: Data(payload.utf8)) else { return nil }
        if signal.kind == .candidates {
            guard signal.sdp == nil, let routes = signal.candidates, (1...32).contains(routes.count),
                  routes.allSatisfy({ $0.isValidRoute }) else { return nil }
        }
        self = signal
    }
}
