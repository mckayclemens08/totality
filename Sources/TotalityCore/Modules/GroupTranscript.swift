import Foundation

/// One incremental page of channel history. No query crosses this boundary.
public struct TranscriptLine: Sendable {
    public let ref: ContentRef
    public let sender: String
    public let date: Date
    public let expires: Date?
    public let thread: String?

    public init(room: String, event: String, text: String, sender: String, date: Date, thread: String?, expires: Date? = nil) {
        self.expires = expires
        ref = ContentRef(module: .messages, kind: .post, id: UUID(),
                         keyRef: .room(roomID: room, eventID: event), preview: .init(title: text))
        self.sender = sender
        self.date = date
        self.thread = thread
    }
}

@MainActor public protocol GroupTranscript: Sendable {
    func scan(channel: String, receive: @escaping @MainActor @Sendable ([TranscriptLine]) async throws -> Void) async throws
}
