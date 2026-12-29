import SwiftUI
import TotalityCore

/// Only Home creates these requests. The destination consumes one when its data is ready.
public enum HomeShortcut: CaseIterable, Hashable, Sendable {
    case addReading
    case newMessage
    case searchMessages
    case newEvent
    case upcoming
    case write
    case addPhotos
    case albums
    case addPerson
    case addPlace
    case findTrails
    case recordHike
    case addFood
    case workout
    case liked
    case upNext
    case savedNews
    case searchNews
    case newAlarm
    case newTimer

    private var menu: (module: ModuleID, title: String, icon: String) {
        switch self {
        case .addReading: (.reader, "Add a book or file", "plus")
        case .newMessage: (.messages, "New message", "bubble.left")
        case .searchMessages: (.messages, "Search", "magnifyingglass")
        case .newEvent: (.calendar, "New event", "plus")
        case .upcoming: (.tasks, "Upcoming", "calendar")
        case .write: (.mail, "Write", "square.and.pencil")
        case .addPhotos: (.photos, "Add photos", "plus")
        case .albums: (.photos, "Albums", "square.stack")
        case .addPerson: (.contacts, "Add a person", "plus")
        case .addPlace: (.weather, "Add a place", "plus")
        case .findTrails: (.hiking, "Find trails", "figure.hiking")
        case .recordHike: (.hiking, "Record hike", "record.circle")
        case .addFood: (.health, "Add food", "plus")
        case .workout: (.health, "Start a workout", "dumbbell")
        case .liked: (.player, "Liked", "heart")
        case .upNext: (.player, "Up next", "list.bullet")
        case .savedNews: (.news, "Saved", "bookmark")
        case .searchNews: (.news, "Search", "magnifyingglass")
        case .newAlarm: (.clock, "New alarm", "alarm")
        case .newTimer: (.clock, "New timer", "timer")
        }
    }

    public var module: ModuleID { menu.module }

    public func action(open: @escaping @MainActor (HomeShortcut) -> Void) -> HomeTileAction {
        HomeTileAction(menu.title, systemImage: menu.icon) { open(self) }
    }
}

@MainActor @Observable
public final class HomeLaunch {
    private(set) var pending: HomeShortcut?

    public init(_ shortcut: HomeShortcut) { pending = shortcut }

    func take(_ shortcut: HomeShortcut, ready: Bool) -> Bool {
        guard ready, pending == shortcut else { return false }
        pending = nil
        return true
    }
}

extension EnvironmentValues {
    @Entry public var homeLaunch: HomeLaunch? = nil
}

private struct HomeShortcutHandler: ViewModifier {
    @Environment(\.homeLaunch) private var launch
    let shortcut: HomeShortcut
    let ready: Bool
    let perform: @MainActor () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: ready && launch?.pending == shortcut, initial: true) { _, requested in
            if requested, launch?.take(shortcut, ready: ready) == true { perform() }
        }
    }
}

extension View {
    public func onHomeShortcut(
        _ shortcut: HomeShortcut, ready: Bool = true, perform: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(HomeShortcutHandler(shortcut: shortcut, ready: ready, perform: perform))
    }
}
