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

/// Who a calendar file came from, as Mail or Messages knows it. Nothing the file says is used for this.
/// The one message an event was made from.
public enum CalendarFileSource: Codable, Sendable, Hashable {
    /// Module `.mail`, the message's own ID, and its subject as the title.
    case mail(ContentRef)
    case chat(AppointmentSource)
}

public struct CalendarFileSender: Sendable, Equatable {
    /// Nil from a chat, which gives no email address.
    public let address: String?
    public let name: String
    /// False when Mail's sender checks failed.
    public let proved: Bool

    /// The message the file came in, kept inside the event it makes.
    public var source: CalendarFileSource?

    public init(address: String?, name: String = "", proved: Bool = false, source: CalendarFileSource? = nil) {
        self.source = source
        self.address = address
        self.name = name
        self.proved = proved
    }

    /// Whether it's known to have come from this address.
    public func isFrom(_ other: String) -> Bool {
        proved && address?.lowercased() == other.lowercased()
    }

    public var line: String {
        guard let address else { return "Sent by \(name) in a chat" }
        return proved ? "Sent by \(address)" : "Sent by \(address), which couldn’t be proved"
    }
}

public struct CalendarHandoffs: Sendable {
    /// The groups this phone always shows its free time to, and how to stop one. Set by the app.
    public var freeTimeShares: (@MainActor @Sendable () -> [FreeTimeShare])?
    public var stopSharingFreeTime: (@MainActor @Sendable (String) -> Void)?
    public var reviewInvite: (@MainActor @Sendable (Data, CalendarFileSender) -> Bool)?
    public var draftAppointment: (@MainActor @Sendable (String, AppointmentSource) -> Bool)?
    public var openAppointmentSource: (@MainActor @Sendable (AppointmentSource) -> Bool)?
    /// Opens that exact mail. False words for the row come back when it can't.
    public var openMail: (@MainActor @Sendable (ContentRef) async -> String?)?
    public var chooseWeatherPlace: (@MainActor @Sendable () -> Void)?
    public var composeEventEmail: (@MainActor @Sendable (EventEmailDraft) -> Bool)?

    public init(
        reviewInvite: (@MainActor @Sendable (Data, CalendarFileSender) -> Bool)? = nil,
        draftAppointment: (@MainActor @Sendable (String, AppointmentSource) -> Bool)? = nil,
        openAppointmentSource: (@MainActor @Sendable (AppointmentSource) -> Bool)? = nil,
        openMail: (@MainActor @Sendable (ContentRef) async -> String?)? = nil,
        composeEventEmail: (@MainActor @Sendable (EventEmailDraft) -> Bool)? = nil,
        chooseWeatherPlace: (@MainActor @Sendable () -> Void)? = nil,
        freeTimeShares: (@MainActor @Sendable () -> [FreeTimeShare])? = nil,
        stopSharingFreeTime: (@MainActor @Sendable (String) -> Void)? = nil
    ) {
        self.freeTimeShares = freeTimeShares
        self.stopSharingFreeTime = stopSharingFreeTime
        self.reviewInvite = reviewInvite
        self.draftAppointment = draftAppointment
        self.openAppointmentSource = openAppointmentSource
        self.openMail = openMail
        self.composeEventEmail = composeEventEmail
        self.chooseWeatherPlace = chooseWeatherPlace
    }
}

public struct FreeTimeShare: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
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
