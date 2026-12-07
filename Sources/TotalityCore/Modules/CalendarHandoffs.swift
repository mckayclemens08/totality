import Foundation
import SwiftUI

/// Identifies the chat behind an appointment without keeping the message text.
public struct AppointmentSource: Codable, Hashable, Sendable {
    public let chatID: String
    public let title: String
    /// Matrix's event ID. Older appointments may have a local timeline ID instead.
    public let messageID: String?

    public init(chatID: String, title: String, messageID: String? = nil) {
        self.chatID = chatID
        self.title = title
        self.messageID = messageID
    }
}

public struct EventEmailDraft: Hashable, Sendable {
    public let subject: String
    public let body: String

    public init(subject: String, body: String) {
        self.subject = subject
        self.body = body
    }
}

public struct CalendarHandoffs: Sendable {
    public var reviewInvite: (@MainActor @Sendable (Data) -> Bool)?
    public var draftAppointment: (@MainActor @Sendable (String, AppointmentSource) -> Bool)?
    public var openAppointmentSource: (@MainActor @Sendable (AppointmentSource) -> Bool)?
    public var chooseWeatherPlace: (@MainActor @Sendable () -> Void)?
    public var composeEventEmail: (@MainActor @Sendable (EventEmailDraft) -> Bool)?

    public init(
        reviewInvite: (@MainActor @Sendable (Data) -> Bool)? = nil,
        draftAppointment: (@MainActor @Sendable (String, AppointmentSource) -> Bool)? = nil,
        openAppointmentSource: (@MainActor @Sendable (AppointmentSource) -> Bool)? = nil,
        composeEventEmail: (@MainActor @Sendable (EventEmailDraft) -> Bool)? = nil,
        chooseWeatherPlace: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.reviewInvite = reviewInvite
        self.draftAppointment = draftAppointment
        self.openAppointmentSource = openAppointmentSource
        self.composeEventEmail = composeEventEmail
        self.chooseWeatherPlace = chooseWeatherPlace
    }
}

private enum CalendarHandoffsKey: EnvironmentKey {
    static let defaultValue = CalendarHandoffs()
}

extension EnvironmentValues {
    public var calendarHandoffs: CalendarHandoffs {
        get { self[CalendarHandoffsKey.self] }
        set { self[CalendarHandoffsKey.self] = newValue }
    }
}
