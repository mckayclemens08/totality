#if os(iOS)
import Foundation
import TotalityAI
import TotalityCalendar
import TotalityClock
import TotalityHealth
import TotalityTasks
import TotalityWeather
import TotalityCore
import TotalityMail
import TotalityMessages
import TotalityReader
import TotalitySocial
import UIKit

/// Plugs each module's notifications into `NotificationHub` (issue 232). It lives in the app, which may
/// import every module, so the modules never import each other.
@MainActor
enum NotificationsSetup {
    /// Once content opens: Messages joins and the hub collects on the refresh beat. iOS asks for permission
    /// later, with the first group, chat or reminder, and not at launch (owner, 2026-12-25).
    static func connect(messages: MessagesModel) {
        let hub = NotificationHub.shared
        hub.isInFront = { UIApplication.shared.applicationState == .active }
        connectMessages(messages)
        AppRefresh.shared.extras["notifications"] = { await NotificationHub.shared.collect() }
        HealthReminders.scheduler = { await HealthReminders.schedule($0) }
        // Messages alerts come straight from pushes now, which the phone can't hide once they arrive, so
        // turning them off stops the pushes instead.
        hub.preferencesChanged["matrix.pusher"] = { Task { await syncMessagesPusher() } }
        if let owner = SignedInAccount.shared.id {
            Task { await RemindMe.shared.openAsync(owner: owner) }
        }
    }

    /// Register after the account's mailbox has been installed, so a cold tap reaches that model.
    static func connect(mail: MailAccountModel) {
        let hub = NotificationHub.shared
        guard let owner = mail.account, owner == SignedInAccount.shared.id, hub.sources[.mail] == nil else { return }
        hub.register(MailNotifications(mail: mail))
        AlertRouter.shared.register(mail.current)
    }

    /// Whether the homeserver should push this phone for new messages.
    /// Pushes also carry message requests, so they stop only when both are off. Mentions ride on these
    /// pushes: a phone can't hide a push once it arrives, so "mentions only" would still show every message.
    static var messagesAlertsOn: Bool {
        let preferences = NotificationHub.shared.preferences
        return preferences.isOn(MessagesNotifications.message) || preferences.isOn(MessagesNotifications.request)
    }

    static func syncMessagesPusher() async {
        #if canImport(MatrixRustSDK)
        guard let matrix = MatrixMessagesService.latest, let device = PushSetup.device else { return }
        if messagesAlertsOn { await matrix.setPusher(device: device) } else { await matrix.removePusher(device: device) }
        #endif
    }

    /// A background wake must reach Messages even while Reader and the rest of Home are opening.
    static func connectMessages(_ messages: MessagesModel) {
        let hub = NotificationHub.shared
        guard let owner = SignedInAccount.shared.id, hub.sources[.messages] == nil else { return }
        let source = MessagesNotifications(model: messages, expectedAccount: owner)
        source.primeCursorIfNeeded()
        hub.register(source)
        AlertRouter.shared.register(messages)
    }

    /// Calendar joins so a tap on one of its alerts opens that event. Its alerts are planned on the phone
    /// by the Calendar itself, so it has nothing to fetch.
    static func connect(calendar: CalendarModel) {
        NotificationHub.shared.register(CalendarNotifications(model: calendar))
        AlertRouter.shared.register(calendar)
        NotificationHub.shared.preferencesChanged["calendar"] = { [weak calendar] in Task { await calendar?.alertSwitchesChanged() } }
    }

    /// Device-scheduled alerts use the same account-bound route as alerts collected by the hub.
    static func connect(tasks: TasksModel, clock: ClockModel, weather: WeatherModel, reader: ReaderModel, ai: AIModel, health: HealthModel? = nil) {
        let hub = NotificationHub.shared
        // Alerts already planned are changed with the switches, not at each module's next refresh.
        hub.preferencesChanged["tasks"] = { [weak tasks] in tasks?.alertSwitchesChanged() }
        hub.preferencesChanged["health"] = { HealthReminders.alertSwitchesChanged() }
        hub.preferencesChanged["ai"] = { [weak ai] in Task { await ai?.alertSwitchesChanged() } }
        hub.preferencesChanged["remindme"] = { RemindMe.shared.alertSwitchesChanged() }
        // Register every module's single AlertOpening handler with AlertRouter.
        let router = AlertRouter.shared
        router.register(reader)
        router.register(tasks)
        router.register(clock)
        router.register(weather)
        router.register(ai)
        if let health {
            router.register(health)
            health.restAlert = { await HealthRestAlert.set($0) }
        }
        // Remind me on a Reader document opens that document.
        hub.register(LocalNotificationRoute(module: .reader) { target in
            guard target.kind == "item", let id = UUID(uuidString: target.item) else { return }
            reader.requestedItem = id
        })
        hub.register(LocalNotificationRoute(module: .tasks) { target in
            guard target.kind == "task" else { return }
            tasks.requestedTask = UUID(uuidString: target.item)
        })
        hub.register(LocalNotificationRoute(module: .clock) { target in
            guard ["alarm", "timer", "bedtime", "focus"].contains(target.kind) else { return }
            clock.requestRow(target.kind + ":" + target.item)
        })
        // Ask's scheduled reviews and follow-ups open Ask, where the card waits.
        hub.register(LocalNotificationRoute(module: .ai) { [weak ai] target in
            if target.kind == "schedule" { ai?.openReminder(target.item) }
        })
        // Health routes each goal nudge (calories, protein, steps, workout) to its matching screen and day.
        hub.register(LocalNotificationRoute(module: .health) { [weak health] target in
            let date = Double(target.item).map(Date.init(timeIntervalSince1970:))
            health?.requestGoal(target.kind, date: date)
        })
        hub.register(LocalNotificationRoute(module: .weather) { target in
            guard target.kind == "alert" else { return }
            weather.requestedAlert = target.item
        })
    }

    /// Social joins once its model is made. Its likes, comments and follows poke the other person's phones.
    static func connect(social: SocialModel) {
        NotificationHub.shared.register(SocialNotifications(model: social, owner: SignedInAccount.shared.id))
        AlertRouter.shared.register(social)
        social.onActivity = { names in
            guard let token = AccountSetup.searchToken else { return }
            Task { try? await PushClient(token: token).poke(names) }
        }
    }

    /// Everything leaves with the account. On a same-account key transition, pass `keepPendingForOwner`
    /// so queued alert taps survive while the account re-opens.
    static func disconnect(clearDeliveredAlerts: Bool = true, keepPendingForOwner: String? = nil) {
        let hub = NotificationHub.shared
        hub.resetAccount(clearDeliveredAlerts: clearDeliveredAlerts, keepPendingForOwner: keepPendingForOwner)
        if clearDeliveredAlerts { HealthReminders.cancelPending() }
        SystemTaskReminders.shared.onAction = nil
        Outbox.shared.reset()
        RemindMe.shared.close()
        AppRefresh.shared.extras["notifications"] = nil
        Task { await hub.updateBadge() }
    }
}

@MainActor
private final class LocalNotificationRoute: NotificationSource {
    let module: ModuleID
    let kinds: [NotificationKind] = []
    let open: (NotificationTarget) -> Void
    init(module: ModuleID, open: @escaping (NotificationTarget) -> Void) {
        self.module = module
        self.open = open
    }

    func newNotifications() async -> [AppNotification] { [] }
    func prepareToOpen(_ target: NotificationTarget) { open(target) }
}

/// Calendar's part: taps. Alerts are set by `SystemReminders` and Snooze is done by the hub.
@MainActor
final class CalendarNotifications: NotificationSource {
    let module = ModuleID.calendar
    let kinds: [NotificationKind] = []
    private let model: CalendarModel

    init(model: CalendarModel) {
        self.model = model
    }

    func newNotifications() async -> [AppNotification] { [] }

    func prepareToOpen(_ target: NotificationTarget) {
        if target.kind == "event", !target.item.isEmpty {
            model.requestAlertTarget(target.item)
        } else if target.kind == "day" {
            if let seconds = Double(target.item) {
                model.request(.day(CalendarDay(Date(timeIntervalSince1970: seconds), in: model.display)))
            } else if !target.item.isEmpty {
                model.requestAlertTarget(target.item)
            }
        }
    }
}

/// Mail's part. Gmail wakes the phone (non-negotiable 8); the notes are written here from mail the phone
/// fetched itself, as before. Mark read works from the lock screen.
@MainActor
final class MailNotifications: NotificationSource {
    static let newMail = NotificationKind(module: .mail, key: "newMail", name: "New mail", detail: "")

    let module = ModuleID.mail
    let kinds = [newMail]
    private let mail: MailAccountModel

    init(mail: MailAccountModel) {
        self.mail = mail
    }

    func newNotifications() async -> [AppNotification] {
        // In front, Mail is already showing it, and the minute-by-minute refresh fetches anyway. Instant
        // Gmail being off only means Gmail waits for the phone's own checks, as the rest does.
        guard UIApplication.shared.applicationState != .active,
              let onWake = PushSetup.shared.onWake else { return [] }
        return await onWake().map { note in
            AppNotification(
                id: "mail." + note.id.uuidString.lowercased(), kind: Self.newMail, title: note.title, subtitle: note.subtitle,
                body: note.body, isPrivate: true, thread: note.account.uuidString.lowercased(),
                target: NotificationTarget(
                    module: .mail, kind: "conversation", item: note.conversationID.uuidString,
                    event: note.id.uuidString, mailbox: note.account.uuidString
                ),
                actions: [.markRead], date: Date()
            )
        }
    }

    func badgeCount() -> Int {
        MailBadge.shared.count(in: mail.current.mailbox)
    }

    func prepareToOpen(_ target: NotificationTarget) {
        if let mailbox = target.mailbox.flatMap(UUID.init(uuidString:)) {
            mail.current.requestedMailboxID = mailbox
        }
        if let messageID = target.event, let uuid = UUID(uuidString: messageID) {
            mail.current.request(MailMessageReference(id: uuid))
            return
        }
        guard target.kind == "conversation", let id = UUID(uuidString: target.item) else { return }
        mail.current.requestFromSearch(id)
    }

    func perform(_ action: NotificationAction, on target: NotificationTarget, text: String?) async {
        guard action == .markRead, target.kind == "conversation", let id = UUID(uuidString: target.item) else { return }
        let model = mail.current
        if model.phase != .ready { await model.refresh() }
        guard mail.current === model, target.owner == SignedInAccount.shared.id,
              let conversation = model.mailbox.conversations(in: .inbox).first(where: { $0.id == id }) else { return }
        await model.markRead(conversation)
    }
}
#endif
