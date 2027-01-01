import SwiftUI
import TotalityCore

/// Each part of the app's one sign and colour, the same wherever it's named.
public enum ModuleMark {
    public static func icon(_ module: ModuleID) -> String {
        switch module {
        case .messages: "bubble.left"
        case .calendar: "calendar"
        case .tasks: "checklist"
        case .mail: "envelope"
        case .reader: "book"
        case .social: "person.2"
        case .photos: "photo.on.rectangle"
        case .contacts: "person.crop.circle"
        case .weather: "cloud.sun"
        case .hiking: "figure.hiking"
        case .health: "heart"
        case .player: "music.note"
        case .news: "newspaper"
        default: ModuleEntry.all.first { $0.id == module }?.systemImage ?? (module == .calls ? "phone" : "circle")
        }
    }

    public static func color(_ module: ModuleID, _ theme: Theme = Theme.current) -> Color {
        switch module {
        case .messages, .mail, .weather, .clock: theme.blue.color
        case .tasks: theme.teal.color
        case .social, .health: theme.clay.color
        case .calendar, .photos: theme.gold.color
        case .contacts, .calls, .player, .groups, .ai: theme.plum.color
        case .reader, .hiking, .news, .web: theme.pine.color
        default: theme.textSecondary.color
        }
    }
}
