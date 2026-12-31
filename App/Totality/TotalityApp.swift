import SwiftUI
import TotalityCore
#if canImport(AlarmKit) && os(iOS) && !targetEnvironment(macCatalyst)
import AppIntents
import TotalityClock

@available(iOS 26, *)
struct TotalityIntentPackage: AppIntentsPackage {
    static let includedPackages: [any AppIntentsPackage.Type] = [ClockIntentPackage.self]
}
#endif
import TotalityMessages
import TotalityPhotos
import TotalityTasks
import TotalityUI

enum AppLaunchClock {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var startUptime: TimeInterval?

    static func markStart() {
        lock.withLock {
            if startUptime == nil { startUptime = ProcessInfo.processInfo.systemUptime }
        }
    }

    static func elapsedMilliseconds() -> Int {
        let start = lock.withLock { startUptime ?? ProcessInfo.processInfo.systemUptime }
        return Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
}

@main
struct TotalityApp: App {
    #if os(iOS)
    // Instant Gmail sync's push token and wake-ups come through here.
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushDelegate
    #endif

    init() {
        FocusControls.install()
        AppLaunchClock.markStart()
        AppTiming.shared.begin("launch")
        #if os(iOS)
        NetworkMonitor.shared.start()
        #endif
        // Geist and Geist Serif, before the first screen draws.
        BundledFonts.register()
        // Temp-file sweeps do not affect the first Home frame; keep them off the launch path.
        Task.detached(priority: .utility) {
            MessagesStorePaths.sweepVideoStaging()
            GroupDocAttachmentCrypto.sweepDecryptedStaging()
            ReaderCopies.sweep()
            PlainLeftovers.sweep()
        }
        #if canImport(UIKit)
        SystemAppearance.apply()
        #endif
        // iOS needs this before launch finishes. A run with no library open does nothing.
        SyncSchedule.register()
        // Before launch finishes too, so Complete or Snooze on a notification, or a place reminder, that
        // wakes the app is handled.
        SystemTaskReminders.shared.start()
        #if os(iOS)
        // After Tasks, so its reminder buttons keep working: the hub takes over as iOS's notification
        // delegate and hands Tasks' own alerts back to it (issue 232).
        NotificationHub.shared.start()
        #endif
    }

    var body: some Scene {
        // One window on Mac: a second would hold its own copy of a note and could overwrite the first.
        #if os(macOS)
        Window("Totality", id: "main") {
            RootView()
                .followsTheme()
        }
        .defaultSize(width: 430, height: 800)
        #else
        WindowGroup {
            RootView()
                .followsTheme()
                // Every page and sheet: pulling down puts the keyboard away.
                .scrollDismissesKeyboard(.interactively)
        }
        .backgroundTask(.appRefresh(AppRefresh.backgroundIdentifier)) {
            await AppRefresh.shared.runInBackground()
        }
        #endif
    }
}
