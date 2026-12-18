import AppIntents
import Foundation
import TotalityCore
import TotalityUI
import WidgetKit

/// One moment of a widget: what the sealed snapshot said, and how the widget was set up.
struct TotalityEntry: TimelineEntry {
    let date: Date
    let read: WidgetRead
    var config = ListWidgetIntent()
}

enum WidgetData {
    /// Fonts load once per widget process.
    static let fonts: Void = BundledFonts.register()

    static func read() -> WidgetRead {
        _ = fonts
        guard let store = WidgetStore.shared else { return .failed }
        return store.read(account: SharedContainer.signedInAccount)
    }

    static var sample: WidgetSnapshot {
        WidgetSnapshot(
            account: "", updatedAt: Date(), tasksToday: 2, unreadMessages: 5,
            lists: [.init(id: "sample", name: "Packing list", left: 3, items: [
                .init(title: "Pack traction cleats", detail: "Friday · 6:00 PM"),
                .init(title: "Fill water bottles", detail: "Saturday · 6:30 AM"),
                .init(title: "Pick up the map", detail: "Saturday · 7:00 AM"),
            ])],
            groups: [.init(id: "sample", name: "Boulder crew", channels: [.init(name: "chat", unread: 2)])]
        )
    }

    /// The snapshot only changes when the app writes it, and the app asks widgets to reload then.
    /// An hourly look catches a phone that was unlocked after a restart.
    static func timeline(_ entry: TotalityEntry) -> Timeline<TotalityEntry> {
        Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(3600)))
    }
}

struct CountsProvider: TimelineProvider {
    func placeholder(in context: Context) -> TotalityEntry {
        TotalityEntry(date: Date(), read: .ready(WidgetData.sample))
    }

    func getSnapshot(in context: Context, completion: @escaping (TotalityEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : TotalityEntry(date: Date(), read: WidgetData.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TotalityEntry>) -> Void) {
        completion(WidgetData.timeline(TotalityEntry(date: Date(), read: WidgetData.read())))
    }
}

struct ListProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TotalityEntry {
        TotalityEntry(date: Date(), read: .ready(WidgetData.sample))
    }

    func snapshot(for configuration: ListWidgetIntent, in context: Context) async -> TotalityEntry {
        if context.isPreview {
            var preview = ListWidgetIntent()
            preview.showContent = true
            return TotalityEntry(date: Date(), read: .ready(WidgetData.sample), config: preview)
        }
        return TotalityEntry(date: Date(), read: WidgetData.read(), config: configuration)
    }

    func timeline(for configuration: ListWidgetIntent, in context: Context) async -> Timeline<TotalityEntry> {
        WidgetData.timeline(TotalityEntry(date: Date(), read: WidgetData.read(), config: configuration))
    }
}
