#if os(iOS)
import SwiftUI
import TotalityAI
import TotalityCore
import TotalityMail
import TotalityTasks
import UIKit
import UserNotifications

/// Push on the app's side (issues 164 and 232). It registers this phone's Apple push token with Totality's
/// push service and as the Matrix homeserver's pusher, and keeps each Gmail watch going. When an empty push
/// wakes the phone, `NotificationHub` asks every module what's new and posts the alerts itself. The server
/// never sees what they say.
@MainActor
final class PushSetup {
    static let shared = PushSetup()

    /// Fetches mail for a push and returns what to notify. Set once content opens.
    var onWake: (@MainActor () async -> [NewMailNote])?
    /// Keeps the Gmail watches going. Set once content opens.
    var keepWatching: (@MainActor () async -> Void)?

    /// The Pub/Sub topic this build's Gmail watches post to. Empty until the owner sets it up, and then
    /// instant sync stays off.
    static var topic: String? { Bundle.main.object(forInfoDictionaryKey: "TotalityGmailPushTopic") as? String }

    static func plan() -> GmailPushPlan? {
        guard let token = AccountSetup.searchToken else { return nil }
        return GmailPushPlan(topic: topic, push: PushClient(token: token))
    }

    /// This phone's Apple push token, once iOS has given it. The Matrix pusher is set from it.
    static var device: Data? {
        get { UserDefaults.standard.data(forKey: "push.device") }
        set { UserDefaults.standard.set(newValue, forKey: "push.device") }
    }

    /// Asks Apple for this phone's push token. iOS answers through the app delegate. Every signed-in phone
    /// registers, for Messages and Social as well as Gmail.
    func start() {
        guard AccountSetup.searchToken != nil else { return }
        UIApplication.shared.registerForRemoteNotifications()
        #if canImport(MatrixRustSDK) && canImport(WebRTC)
        CallRinger.shared.start()
        #endif
        if let device = Self.device { Task { await refreshDevice(device, force: true) } }
    }

    func registered(_ device: Data) {
        Self.device = device
        Task { await refreshDevice(device, force: true) }
    }

    private func refreshDevice(_ device: Data, force: Bool = false) async {
        #if canImport(MatrixRustSDK)
        if let matrix = MatrixMessagesService.latest {
            await matrix.setPusher(device: device, force: force)
            return
        }
        #endif
        guard let token = AccountSetup.searchToken else { return }
        let registration = await AccountSetup.accountID?().map { PushRegistration.ensure(account: $0, token: device).id }
        if (try? await PushClient(token: token).register(device: device, sandbox: PushClient.isSandbox, registration: registration)) != nil {
            SharedContainer.showsVisibleAlerts = true
        }
    }

    func registerMatrixDevice(_ device: Data, for account: String) async throws {
        guard let token = AccountSetup.searchToken, await AccountSetup.accountID?() == account,
              Self.device == device else { throw CancellationError() }
        let registration = PushRegistration.ensure(account: account, token: device).id
        try await PushClient(token: token).register(device: device, sandbox: PushClient.isSandbox, registration: registration)
        guard await AccountSetup.accountID?() == account, Self.device == device else { throw CancellationError() }
        SharedContainer.showsVisibleAlerts = true
    }

    /// Before signing out: this phone stops taking the account's Gmail, Matrix and Social pushes. iOS
    /// turns its token off whatever the network is like, and Apple then tells the push service it's gone.
    /// The push service and the homeserver are also told here, so neither waits for that.
    func unregister() async {
        SharedContainer.account = nil
        SharedContainer.showsVisibleAlerts = false
        SharedContainer.matrixPusherActive = false
        PushRegistration.clear()
        UIApplication.shared.unregisterForRemoteNotifications()
        var jobs: [@MainActor () async -> Void] = []
        #if canImport(MatrixRustSDK) && canImport(WebRTC)
        jobs.append { await CallRinger.shared.signedOut() }
        #endif
        guard let device = Self.device else {
            await FirstContent.wait(for: jobs, cap: .seconds(5))
            return
        }
        Self.device = nil
        if let token = AccountSetup.searchToken {
            jobs.append { try? await PushClient(token: token).remove(device: device) }
        }
        #if canImport(MatrixRustSDK)
        // Left behind, it would push this account's messages to whoever signs in here next.
        if let matrix = MatrixMessagesService.latest { jobs.append { await matrix.removePusher(device: device) } }
        #endif
        await FirstContent.wait(for: jobs, cap: .seconds(5))
    }

    /// Signing out didn't work, so the account is still here and its pushes come back.
    func resume() {
        #if canImport(MatrixRustSDK)
        SharedContainer.account = MatrixMessagesService.latest?.account
        #endif
        start()
    }

    /// The watches renew, and notifications are asked for the first time there's something to show.
    func renew() async {
        guard GmailPushSettings.shared.isOn, Self.plan() != nil else {
            await keepWatching?()
            return
        }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await keepWatching?()
    }

    /// One push. iOS gives about 30 seconds, so every module fetches what's new and the hub posts it.
    /// Mail's part fetches from Gmail through `onWake`.
    func woke() async -> UIBackgroundFetchResult {
        let hub = NotificationHub.shared
        let deadline = ContinuousClock.now + .seconds(2)
        while hub.owner == nil || hub.sources[.messages] == nil {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let posted = await hub.collect()
        // Renew pusher on wake so a previous-key silent wake rotates cleanly onto the new server key.
        if let device = Self.device { await refreshDevice(device, force: true) }
        if GmailPushSettings.shared.isOn { await keepWatching?() }
        return posted > 0 ? .newData : .noData
    }
}

/// The parts of instant sync iOS hands to an app delegate.
final class PushAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        SystemTaskReminders.shared.start()
        NotificationHub.shared.start()
        #if canImport(MatrixRustSDK) && canImport(WebRTC)
        // Before launch finishes, since a call may be what started Totality.
        CallRinger.shared.launch()
        #endif
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { PushSetup.shared.registered(deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping @Sendable () -> Void
    ) {
        if !LocalOpenModelStore.handleBackgroundEvents(identifier: identifier, completion: completionHandler) {
            completionHandler()
        }
    }

    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        await AppRefresh.shared.beginBackgroundWork()
        let result = await PushSetup.shared.woke()
        // Reading what's new started the message sync. iOS suspends the app as soon as this returns, and
        // kills one that's still holding the message store (0xdead10cc).
        await AppRefresh.shared.endBackgroundWork()
        return result
    }
}
#endif
