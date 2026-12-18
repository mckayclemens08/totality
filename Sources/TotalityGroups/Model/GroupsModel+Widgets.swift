import TotalityCore

/// Groups' part of the widgets' snapshot: each group shown on Home, with its channels' unread counts.
extension GroupsModel {
    public var widgetGroups: [WidgetSnapshot.Group] {
        visibleGroups.map { group in
            WidgetSnapshot.Group(
                id: group.room, name: group.name,
                channels: channels(of: group).filter { $0.kind == .text }.map {
                    WidgetSnapshot.Channel(name: $0.name, unread: unread[$0.room] ?? 0)
                }
            )
        }
    }
}
