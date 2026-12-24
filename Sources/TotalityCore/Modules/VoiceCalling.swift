import SwiftUI

private enum StartVoiceCallKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

public extension EnvironmentValues {
    /// The app supplies a call action to direct chat screens when voice calling is available.
    var startVoiceCall: (@MainActor (String) -> Void)? {
        get { self[StartVoiceCallKey.self] }
        set { self[StartVoiceCallKey.self] = newValue }
    }
}

/// A call shown in its chat, between the messages around it. The app supplies them from People's call history.
public struct ChatCallRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let detail: String
    public let symbol: String
    public let at: Date

    public init(id: UUID, title: String, detail: String, symbol: String, at: Date) {
        self.id = id
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.at = at
    }
}

private struct ChatCallsKey: EnvironmentKey {
    static let defaultValue: [String: [ChatCallRow]] = [:]
}

public extension EnvironmentValues {
    /// Missed and dropped calls by the room ID of their chat.
    var chatCalls: [String: [ChatCallRow]] {
        get { self[ChatCallsKey.self] }
        set { self[ChatCallsKey.self] = newValue }
    }
}

/// Only a live, eligible two-person chat is listed or offered for calling from Calendar.
public struct CalendarCallChat: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let handle: String
    public let photo: Data?

    public init(id: String, name: String, handle: String, photo: Data? = nil) {
        self.id = id
        self.name = name
        self.handle = handle
        self.photo = photo
    }
}

public enum CalendarCallAvailability: Sendable {
    case eligible(CalendarCallChat), unavailable, busy, failed
}

public struct CalendarCalls: Sendable {
    public let revision: Int
    public let chats: @MainActor @Sendable () async throws -> [CalendarCallChat]
    public let check: @MainActor @Sendable (String) async -> CalendarCallAvailability
    public let dial: @MainActor @Sendable (_ occurrenceID: String, _ roomID: String) async -> CalendarCallAvailability

    public init(
        revision: Int,
        chats: @escaping @MainActor @Sendable () async throws -> [CalendarCallChat],
        check: @escaping @MainActor @Sendable (String) async -> CalendarCallAvailability,
        dial: @escaping @MainActor @Sendable (String, String) async -> CalendarCallAvailability
    ) {
        self.revision = revision
        self.chats = chats
        self.check = check
        self.dial = dial
    }
}

private enum CalendarCallsKey: EnvironmentKey {
    static let defaultValue: CalendarCalls? = nil
}

extension EnvironmentValues {
    public var calendarCalls: CalendarCalls? {
        get { self[CalendarCallsKey.self] }
        set { self[CalendarCallsKey.self] = newValue }
    }
}
