import SwiftUI
import TotalityCore
import TotalityUI

/// What a new event starts with, from the Calendar's own menu. The same choices as the Notifications page.
public struct DefaultAlertsSheet: View {
    let model: CalendarModel
    let onDone: () -> Void
    @State private var chosen = CalendarAlertDefaults()

    public init(model: CalendarModel, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
    }

    public var body: some View {
        VStack(spacing: 0) {
            ModuleHeader("Default alerts", backTitle: "Close", onBack: onDone)
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            ScrollView {
                GlassGroup {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        row("Events with a time", list: \.timed, allDay: false)
                        row("All day events", list: \.allDay, allDay: true)
                        DateTimeField("All day alerts ring at", selection: ringTime, displayedComponents: .hourAndMinute)
                        if model.canUseGoogle {
                            Toggle("Google events too", isOn: Binding(
                                get: { chosen.google },
                                set: { on in
                                    chosen.google = on
                                    Task { await model.setGoogleDefaultAlerts(on) }
                                }
                            ))
                        }
                    }
                    .font(Typeface.body)
                    .padding(.vertical, Space.s2)
                }
                .padding(Space.s4)
            }
            .topScrollFade()
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop())
        .onAppear { chosen = model.alertDefaults() }
    }

    private func row(_ title: String, list: WritableKeyPath<CalendarAlertDefaults, [Int]>, allDay: Bool) -> some View {
        SideBySide(alignment: .center) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            PillMenu(CalendarModel.alertsSummary(chosen[keyPath: list], allDay: allDay)) {
                ForEach(AlertOffset.presets(allDay: allDay), id: \.self) { minutes in
                    Toggle(AlertOffset.name(minutes, allDay: allDay), isOn: Binding(
                        get: { chosen[keyPath: list].contains(minutes) },
                        set: { on in change { $0[keyPath: list] = CalendarModel.alerts($0[keyPath: list], setting: minutes, on: on) } }
                    ))
                }
            }
        }
    }

    private var ringTime: Binding<Date> {
        Binding(
            get: { model.display.date(bySettingHour: chosen.allDayMinute / 60, minute: chosen.allDayMinute % 60, second: 0, of: model.currentDate) ?? model.currentDate },
            set: { date in
                let parts = model.display.dateComponents([.hour, .minute], from: date)
                change { $0.allDayMinute = (parts.hour ?? 9) * 60 + (parts.minute ?? 0) }
            }
        )
    }

    private func change(_ edit: (inout CalendarAlertDefaults) -> Void) {
        edit(&chosen)
        model.saveAlertDefaults(chosen)
    }
}

/// Search events, as far back as they go.
struct CalendarSearchView: View {
    let model: CalendarModel
    let onOpen: (CalendarEntry) -> Void
    let onBack: () -> Void
    @State private var query = ""
    @State private var hits: [SearchHit] = []

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Search events", subtitle: nil, backTitle: "Back", onBack: onBack) { EmptyView() }
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            SearchBox("Search events", text: $query)
                .padding(.horizontal, Space.s4)
            ScrollView {
                if !hits.isEmpty {
                    GlassGroup {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(hits, id: \.itemID) { hit in row(hit) }
                        }
                    }
                    .padding(.horizontal, Space.s4)
                } else if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    EmptyCard("No events found", systemImage: "magnifyingglass")
                        .padding(.horizontal, Space.s4)
                }
            }
            .topScrollFade()
        }
        .foregroundStyle(theme.textPrimary.color)
        .background(Backdrop())
        .edgeSwipeBack(onBack)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        #if DEBUG
        .onAppear { if model.debugRoute == "cal-search" { query = "dentist" } }
        #endif
        .task(id: query) {
            let found = await model.searchEvents(query)
            if !Task.isCancelled { hits = found }
        }
    }

    private func row(_ hit: SearchHit) -> some View {
        HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1 / 2) {
                Text(hit.title).font(Typeface.headline)
                Text(hit.detail ?? "").font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
            }
            Spacer(minLength: Space.s2)
            Image(systemName: "chevron.right").foregroundStyle(Theme.current.textSecondary.color).accessibilityHidden(true)
        }
        .padding(.vertical, Space.s3)
        .accessibilityElement(children: .combine)
        .tappable {
            if let entry = model.entry(withID: hit.itemID, on: hit.date) { onOpen(entry) } else { model.notice = "That event is no longer there." }
        }
    }
}
