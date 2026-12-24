import Foundation

/// One step of a voice call, sent through the encrypted chat as a hidden note (`QuietNote`): the invitation, the
/// answer, or the end of it.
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

    public init(id: UUID, kind: Kind, sdp: String?) {
        self.id = id
        self.kind = kind
        self.sdp = sdp
    }

    /// The signal in a hidden note, or nil when the note is something else.
    public init?(type: String, payload: String) {
        guard type == Self.messageType, payload.utf8.count < 24_000,
              let signal = try? JSONDecoder().decode(VoiceSignal.self, from: Data(payload.utf8)) else { return nil }
        self = signal
    }
}
