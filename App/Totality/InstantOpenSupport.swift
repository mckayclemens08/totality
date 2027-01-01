import Foundation
import Network
import SwiftUI
import TotalityCalendar
import TotalityClock
import TotalityCore
import TotalityGroups
import TotalityHealth
import TotalityHiking
import TotalityMail
import TotalityMessages
import TotalityMusic
import TotalityNews
import TotalityReader
import TotalitySocial
import TotalityTasks
import TotalityWeather

/// Encrypted on-device snapshot payload for Home tile glances (Ruling A1).
struct HomeSnapshot: Codable, Sendable, Equatable {
    var linesByModule: [String: [String]]
    var referencesByModule: [String: ContentRef]? = nil
    var lineTargetsByModule: [String: [NotificationTarget?]]? = nil
    var readerCover: ReaderHomeCover? = nil
    var mailCard: MailHomeCopy? = nil
    var messagesCard: MessagesHomeCopy? = nil
    var socialCard: SocialHomeCopy? = nil
    var calendarCard: CalendarHomeCopy? = nil
    var tasksCard: TasksHomeCopy? = nil
    var weatherCard: WeatherHomeCopy? = nil
    var hikingCard: HikingHomeCopy? = nil
    var healthCard: HealthHomeCopy? = nil
    var musicCard: MusicHomeCopy? = nil
    var newsCard: NewsHomeCopy? = nil
    var clockCard: ClockHomeCopy? = nil
    var groupPills: [GroupPillCopy]? = nil
    var heroesByModule: [String: GlanceHero]? = nil
    var savedAt: Date

    /// Same payload with `savedAt` normalized so snapshot equality detects real content changes only (Closing 48).
    var contentCopy: HomeSnapshot {
        var copy = self
        copy.savedAt = .distantPast
        return copy
    }

    static let key = "home.glances"
}

/// Encrypted saved copies holding REAL module records so each Stage 1 screen opens directly
/// from its saved copy as live, tappable data (no preview overlay, no summary rows).
struct ReaderSnapshot: Codable, Sendable {
    var items: [ReaderItem]
    var folders: [ReaderItem]
    var opened: [UUID: Date]? = nil
    var savedAt: Date
    static let key = "live.reader"
}

struct MessagesSnapshot: Codable, Sendable {
    var chats: [ChatSummary]
    var savedAt: Date
    static let key = "live.messages"
}

struct TasksSnapshot: Codable, Sendable {
    var tasks: [TaskItem]
    var lists: [TaskList]
    var savedAt: Date
    static let key = "live.tasks"
}

struct CalendarSnapshot: Codable, Sendable {
    var events: [CalendarEvent]
    var savedAt: Date
    static let key = "live.calendar"
}

/// Lightweight connectivity monitor feeding `@Environment(\.isOffline)` so real screens
/// render the shared inline `OfflineLine` when disconnected.
@MainActor
@Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()

    private(set) var isOffline = false
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            Task { @MainActor [weak self] in
                self?.isOffline = offline
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.totality.network-monitor", qos: .utility))
    }
}

#if DEBUG
/// Debug-only launch option (`-show NAME -as STATE`).
/// Feeds `empty`, `offline`, `failed`, or `loading` directly into the real data source / model
/// so every screenshot shows the real screen drawing itself. Never compiled into Release builds.
struct DebugScreenLaunch: Equatable, Sendable {
    enum State: String, Sendable {
        case normal, empty, offline, failed, loading, sample
    }

    let screen: String
    let state: State
    let scrollPosition: String?
    let facesPath: String?

    static func parse(arguments: [String] = CommandLine.arguments) -> DebugScreenLaunch? {
        guard let showIndex = arguments.firstIndex(of: "-show"),
              showIndex + 1 < arguments.count else { return nil }
        let rawShow = arguments[showIndex + 1]
        // Lowercase only the screen/module prefix and kind; preserve case-sensitive IDs (UUIDs, Matrix rooms/events).
        let parts = rawShow.split(separator: ":", maxSplits: 2).map(String.init)
        let normalized: String
        switch parts.count {
        case 1: normalized = parts[0].lowercased()
        case 2: normalized = "\(parts[0].lowercased()):\(parts[1].lowercased())"
        default: normalized = "\(parts[0].lowercased()):\(parts[1].lowercased()):\(parts[2])"
        }
        let rawState: String
        if let asIndex = arguments.firstIndex(of: "-as"), asIndex + 1 < arguments.count {
            rawState = arguments[asIndex + 1].lowercased()
        } else {
            rawState = "normal"
        }
        let scrollPosition: String?
        if let atIndex = arguments.firstIndex(of: "-at"), atIndex + 1 < arguments.count {
            scrollPosition = arguments[atIndex + 1].lowercased()
        } else {
            scrollPosition = nil
        }
        let facesPath: String?
        if let facesIndex = arguments.firstIndex(of: "-faces"), facesIndex + 1 < arguments.count {
            facesPath = arguments[facesIndex + 1]
        } else {
            facesPath = nil
        }
        // The photographs' own words for first time, offline and couldn't load.
        var state = State(rawValue: ["new": "empty", "off": "offline", "fail": "failed"][rawState] ?? rawState) ?? .normal
        if ["profile", "profile-me", "follows", "m-profile", "m-follow"].contains(normalized) {
            return DebugScreenLaunch(screen: "social", state: state, scrollPosition: normalized, facesPath: facesPath)
        }
        if ["lock", "m-ntf2"].contains(normalized) {
            return DebugScreenLaunch(screen: "notifications", state: state, scrollPosition: normalized, facesPath: facesPath)
        }
        let docPages = ["gfile", "comments", "m-comment", "gmarks", "gread"]
        let page = normalized.hasPrefix("groups:") ? String(normalized.dropFirst(7)) : normalized
        if page == "gdocs" || (page == "groups" && scrollPosition == "gdocs") {
            state = State(rawValue: GroupsModel.docsLaunchState(rawState)) ?? .normal
        }
        if docPages.contains(page) || ["gdocs", "access", "wiki", "gfolder", "gselect", "gadd"].contains(page) {
            return DebugScreenLaunch(screen: "groups", state: state, scrollPosition: scrollPosition ?? page, facesPath: facesPath)
        }
        return DebugScreenLaunch(screen: normalized, state: state, scrollPosition: scrollPosition, facesPath: facesPath)
    }

    /// Parses a full `ContentRef`-style target (`module:kind:id`) when supplied.
    var contentTarget: (module: ModuleID, kind: String?, id: String?)? {
        let parts = screen.split(separator: ":", maxSplits: 2).map(String.init)
        // Music's screen is called by its name; the module behind it is the player.
        guard let first = parts.first, let mod = first == "music" ? .player : ModuleID(rawValue: first) else { return nil }
        return (mod, parts.count > 1 ? parts[1] : nil, parts.count > 2 ? parts[2] : nil)
    }

    var module: ModuleID? {
        contentTarget?.module
    }

    var isSpecialScreen: Bool {
        ["search", "activity", "outbox", "notifications", "report"].contains(screen)
    }
}
#endif
