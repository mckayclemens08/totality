import SwiftUI
import TotalityCore
import TotalityUI
import WidgetKit

/// Counts on the Lock Screen and Home Screen (mockup screen 16): never titles, so nothing private shows
/// while the iPhone is locked.
struct CountsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TotalityCounts", provider: CountsProvider()) { entry in
            CountsView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackground() }
                .widgetURL(URL(string: "totality://open/tasks"))
        }
        .configurationDisplayName("Counts")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .systemSmall])
    }
}

/// A task list or a group (mockup screens 17–18).
struct ListWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TotalityList", intent: ListWidgetIntent.self, provider: ListProvider()) { entry in
            ListView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackground() }
        }
        .configurationDisplayName("List")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct WidgetBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { (scheme == .dark ? Theme.dark : Theme.light).bg.color }
}

private struct Palette {
    let theme: Theme
    init(_ scheme: ColorScheme) { theme = scheme == .dark ? .dark : .light }
    var primary: Color { theme.textPrimary.color }
    var secondary: Color { theme.textSecondary.color }
}

/// Signed out, locked after a restart, updating, or failed: the same words in every widget.
private struct StateView: View {
    let read: WidgetRead
    let compact: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = Palette(scheme)
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(title).font(Typeface.headline).foregroundStyle(palette.primary)
            if !compact, let detail {
                Text(detail).font(Typeface.caption).foregroundStyle(palette.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var title: String { Self.title(for: read) }

    static func title(for read: WidgetRead) -> String {
        switch read {
        case .signedOut: "Signed out"
        case .lockedAfterRestart: "Open Totality to unlock"
        case .updating: "Updating widget…"
        case .failed: "Couldn’t update widget"
        case .ready: ""
        }
    }

    private var detail: String? {
        switch read {
        case .signedOut: "Sign in to Totality to show widgets."
        case .lockedAfterRestart: "Your widget data is locked after restart."
        default: nil
        }
    }
}

struct CountsView: View {
    let entry: TotalityEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if case .ready(let snapshot) = entry.read {
            counts(snapshot)
        } else {
            switch family {
            case .accessoryCircular:
                Image(systemName: "lock").font(.title3)
            case .accessoryInline:
                Text("Totality · " + StateView.title(for: entry.read))
            default:
                StateView(read: entry.read, compact: family != .systemSmall)
            }
        }
    }

    @ViewBuilder
    private func counts(_ snapshot: WidgetSnapshot) -> some View {
        let palette = Palette(scheme)
        switch family {
        case .accessoryCircular:
            VStack(spacing: 0) {
                Text("\(snapshot.tasksToday)").font(Typeface.statNumber)
                Text("Tasks").font(Typeface.micro)
            }
        case .accessoryInline:
            Text("\(snapshot.tasksToday) tasks · \(snapshot.unreadMessages) messages")
        case .accessoryRectangular:
            HStack(spacing: Space.s4) {
                count(snapshot.tasksToday, "Tasks")
                count(snapshot.unreadMessages, "Messages")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        default:
            VStack(alignment: .leading, spacing: Space.s2) {
                count(snapshot.tasksToday, "Tasks today")
                count(snapshot.unreadMessages, "Unread messages")
            }
            .foregroundStyle(palette.primary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func count(_ value: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(value)").font(Typeface.statNumber)
            Text(label).font(Typeface.tileDetail)
        }
    }
}

struct ListView: View {
    let entry: TotalityEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if case .ready(let snapshot) = entry.read {
            switch entry.config.module {
            case .tasks: tasks(snapshot)
            case .groups: group(snapshot)
            }
        } else {
            StateView(read: entry.read, compact: family == .systemSmall)
                .widgetURL(URL(string: "totality://open/tasks"))
        }
    }

    private var rows: Int {
        switch family {
        case .systemLarge: 6
        case .systemMedium: 2
        default: 0
        }
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased())
            .font(Typeface.tileLabel)
            .tracking(Typeface.tileLabelTracking)
            .foregroundStyle(Palette(scheme).secondary)
    }

    @ViewBuilder
    private func tasks(_ snapshot: WidgetSnapshot) -> some View {
        let palette = Palette(scheme)
        let chosen = entry.config.list?.id ?? WidgetSnapshot.todayID
        if let list = snapshot.lists.first(where: { $0.id == chosen }) {
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: Space.s1/2) {
                        label("Tasks · \(list.left) left")
                        // Counts only, unless content is on: even a list's name can be private.
                        Text(entry.config.showContent ? list.name : "Tasks")
                            .font(Typeface.headline)
                            .foregroundStyle(palette.primary)
                            .privacySensitive(entry.config.hideWhileLocked)
                    }
                    Spacer(minLength: 4)
                    Text("\(list.left)").font(Typeface.statNumber).foregroundStyle(palette.primary)
                }
                if list.left == 0 {
                    Text("No tasks left").font(Typeface.caption).foregroundStyle(palette.secondary)
                } else if entry.config.showContent, rows > 0 {
                    ForEach(Array(list.items.prefix(rows).enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: Space.s1/4) {
                            Text(item.title).font(Typeface.tileRow).foregroundStyle(palette.primary).lineLimit(1)
                            if !item.detail.isEmpty {
                                Text(item.detail).font(Typeface.tileDetail).foregroundStyle(palette.secondary)
                            }
                        }
                        .privacySensitive(entry.config.hideWhileLocked)
                    }
                }
                Spacer(minLength: 0)
                if family != .systemSmall {
                    Link(destination: URL(string: "totality://tasks/new?list=\(list.id)")!) {
                        Label("Task", systemImage: "plus")
                            .font(Typeface.tileDetail.weight(.medium))
                            .foregroundStyle(palette.primary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(URL(string: "totality://open/tasks"))
        } else {
            VStack(alignment: .leading, spacing: Space.s1) {
                label("Tasks")
                Text("This list is gone").font(Typeface.headline).foregroundStyle(palette.primary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(URL(string: "totality://open/tasks"))
        }
    }

    @ViewBuilder
    private func group(_ snapshot: WidgetSnapshot) -> some View {
        let palette = Palette(scheme)
        // A group that was chosen and has since gone shows as gone, never as some other group.
        let shown: WidgetSnapshot.Group? = if let picked = entry.config.group {
            snapshot.groups.first { $0.id == picked.id }
        } else {
            snapshot.groups.first
        }
        if let group = shown {
            VStack(alignment: .leading, spacing: Space.s2) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: Space.s1/2) {
                        label("Groups · \(group.unread) unread")
                        Text(entry.config.showContent ? group.name : "Group")
                            .font(Typeface.headline)
                            .foregroundStyle(palette.primary)
                            .privacySensitive(entry.config.hideWhileLocked)
                    }
                    Spacer(minLength: 4)
                    Text("\(group.unread)").font(Typeface.statNumber).foregroundStyle(palette.primary)
                }
                if entry.config.showContent, rows > 0 {
                    ForEach(Array(group.channels.filter { $0.unread > 0 }.prefix(rows).enumerated()), id: \.offset) { _, channel in
                        Text("#\(channel.name) · \(channel.unread) unread")
                            .font(Typeface.tileRow)
                            .foregroundStyle(palette.primary)
                            .privacySensitive(entry.config.hideWhileLocked)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(URL(string: "totality://open/groups?item=\(group.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")"))
        } else {
            VStack(alignment: .leading, spacing: Space.s1) {
                label("Groups")
                Text(entry.config.group == nil ? "No groups yet" : "This group is gone")
                    .font(Typeface.headline).foregroundStyle(palette.primary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(URL(string: "totality://open/groups"))
        }
    }
}
