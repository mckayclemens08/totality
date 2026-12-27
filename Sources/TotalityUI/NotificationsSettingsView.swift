import SwiftUI
import TotalityCore
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

/// Account › Notifications (issue 232, mockup on the PR): a switch per module and per kind, quiet hours,
/// grouping, previews and badges. Everything here stays on this device.
public struct NotificationsSettingsView: View {
    @Bindable private var hub: NotificationHub
    @Bindable private var calls = CallSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var permission: UNAuthorizationStatus?
    @State private var selectedGroup: NotificationPreferences.TopGroup?

    public init(hub: NotificationHub = .shared) {
        self.hub = hub
    }

    private static let names: [ModuleID: String] = [
        .social: "Social", .messages: "Messages", .calls: "Calls", .mail: "Mail", .tasks: "Tasks", .calendar: "Calendar", .health: "Health", .clock: "Clock", .weather: "Weather",
    ]
    private static let icons: [ModuleID: String] = [
        .social: "person.2", .messages: "bubble.left.and.bubble.right", .calls: "phone", .mail: "envelope", .tasks: "checklist",
        .calendar: "calendar", .health: "heart", .clock: "alarm", .weather: "cloud.bolt",
    ]

    public var body: some View {
        let theme = Theme.current
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s5) {
                Text("Totality creates notification previews on this device.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)

                if permission == .denied || permission == .notDetermined {
                    permissionCard
                }

                if hub.deferredAlertsCount > 0 {
                    note("\(hub.deferredAlertsCount) reminders are waiting for earlier alerts to fire.")
                }

                // REM-02: keep the working SnoozedView live here until Tasks → Upcoming embeds it.
                SnoozedView { target in
                    Task { await hub.respond(to: target, action: nil, text: nil) }
                }

                // Six top-level rows so the first screen fits without scrolling (NOTE-01).
                VStack(alignment: .leading, spacing: Space.s3) {
                    SectionLabel("Alerts")
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(NotificationPreferences.TopGroup.allCases.enumerated()), id: \.element.id) { index, topGroup in
                            if index > 0 {
                                Divider().overlay(theme.line.color).padding(.horizontal, Space.s4)
                            }
                            topGroupRow(topGroup)
                        }
                    }
                    .padding(.vertical, Space.s1)
                    .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                }

                // NOTE-05: keep the working Calendar defaults editor accessible until Calendar settings hosts it.
                if modules.contains(.calendar), hub.preferences.isOn(.calendar) {
                    VStack(alignment: .leading, spacing: Space.s3) {
                        SectionLabel("Calendar reminder defaults")
                        calendarDefaults
                    }
                }

                group("Quiet hours") {
                    toggle("Quiet hours", detail: nil, isOn: $hub.preferences.quietHoursOn)
                    if hub.preferences.quietHoursOn {
                        HStack(spacing: Space.s3) {
                            timePicker("From", minutes: $hub.preferences.quietStart)
                            timePicker("Until", minutes: $hub.preferences.quietEnd)
                        }
                        .padding(.horizontal, Space.s4)
                        .padding(.bottom, Space.s2)
                        note(NotificationPreferences.quietHoursNote)
                        toggle("Close friends break through", detail: "Their messages and posts ring even in quiet hours",
                               isOn: $hub.preferences.closeFriendsBreakThrough)
                    }
                }

                group("On the lock screen") {
                    toggle("Show message text", detail: "For encrypted messages and Close-friends posts. Off shows only who it's from.",
                           isOn: $hub.preferences.showsPrivateText)
                }

                #if canImport(UIKit)
                if let permission, permission != .denied, permission != .notDetermined {
                    HeaderPill("iOS notification settings", systemImage: "gearshape", action: openSystemSettings)
                }
                #endif
                note("These settings stay on this iPhone. iOS's own Settings › Totality can still turn every alert off.")
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Backdrop())
        .pushedHeader("Notifications")
        .sheet(item: $selectedGroup) { topGroup in
            topGroupSheet(topGroup)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            await hub.updateBadge()
        }
        .onChange(of: hub.preferences) { Task { await hub.updateBadge() } }
    }

    private func isGroupOn(_ topGroup: NotificationPreferences.TopGroup) -> Bool {
        topGroup.modules.contains { hub.preferences.isOn($0) }
    }

    private func topGroupRow(_ topGroup: NotificationPreferences.TopGroup) -> some View {
        let theme = Theme.current
        let on = Binding<Bool>(
            get: { isGroupOn(topGroup) },
            set: { enabled in
                Haptics.play(.toggle)
                for mod in topGroup.modules {
                    hub.preferences.set(mod, on: enabled)
                }
            }
        )
        return HStack(spacing: Space.s3) {
            Button {
                selectedGroup = topGroup
            } label: {
                HStack(spacing: Space.s3) {
                    Image(systemName: topGroup.systemImage)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .fixedIcon()
                        .frame(width: Space.s5)
                        .accessibilityHidden(true)
                    Text(topGroup.name)
                        .font(Typeface.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(theme.textTertiary.color)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(SoftPress())
            .accessibilityLabel("\(topGroup.name) details")

            Toggle(topGroup.name, isOn: on)
                .labelsHidden()
                .tint(theme.accent.color)
                .accessibilityLabel("\(topGroup.name) alerts")
        }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s3)
        .frame(minHeight: Metric.headerButton)
    }

    private func topGroupSheet(_ topGroup: NotificationPreferences.TopGroup) -> some View {
        let theme = Theme.current
        return VStack(spacing: Space.s3) {
            ModuleHeader(topGroup.name, backTitle: "Done", onBack: { selectedGroup = nil }) { EmptyView() }
                .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if topGroup == .messages && calls.isAvailable {
                        group("Calls") {
                            toggle("Ring like a phone call", detail: nil, isOn: $calls.ringsLikePhone)
                            if calls.ringsLikePhone {
                                toggle("Show in the Phone app’s Recents", detail: "Recents can sync through your iCloud account",
                                       isOn: $calls.showsInRecents)
                            }
                        }
                    }
                    ForEach(topGroup.modules.filter { $0 != .calls }, id: \.self) { module in
                        moduleCard(module)
                    }
                }
            }
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
    }

    private var modules: [ModuleID] {
        var seen: [ModuleID] = []
        for kind in hub.kinds where !seen.contains(kind.module) { seen.append(kind.module) }
        return seen
    }

    private func moduleCard(_ module: ModuleID) -> some View {
        let theme = Theme.current
        let on = Binding(get: { hub.preferences.isOn(module) }, set: { hub.preferences.set(module, on: $0) })
        return VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: on) {
                Label(Self.names[module] ?? module.rawValue.capitalized, systemImage: Self.icons[module] ?? "bell")
                    .font(Typeface.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }
            .tint(theme.accent.color)
            .padding(.horizontal, Space.s4)
            .padding(.vertical, Space.s3)
            if on.wrappedValue {
                Rectangle()
                    .fill(theme.textSecondary.color.opacity(Glass.chip))
                    .frame(height: Space.hairline)
                    .padding(.horizontal, Space.s4)
                    .accessibilityHidden(true)
                ForEach(hub.kinds.filter { $0.module == module }) { kind in
                    toggle(kind.name, detail: kind.detail, isOn: Binding(
                        get: { hub.preferences.isOn(kind) }, set: { hub.preferences.set(kind, on: $0) }
                    ))
                    .padding(.leading, Space.s5)
                }
                if hub.sources[module] != nil {
                    toggle("Badge on the app icon", detail: nil, isOn: Binding(
                        get: { hub.preferences.badges(module) }, set: { hub.preferences.setBadges(module, on: $0) }
                    ))
                    .padding(.leading, Space.s5)
                }
            }
        }
        .padding(.vertical, Space.s1)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }

    // MARK: Calendar defaults

    private var eventAlertsOn: Bool { hub.preferences.isOn(NotificationHub.reminderKinds[1]) }

    /// What new events start with, and the hour all-day alerts ring. Existing events keep their own.
    @ViewBuilder private var calendarDefaults: some View {
        let theme = Theme.current
        defaultAlerts("Default alerts \u{B7} timed events", list: $hub.preferences.calendarAlerts.timed, allDay: false)
        defaultAlerts("Default alerts \u{B7} all-day events", list: $hub.preferences.calendarAlerts.allDay, allDay: true)
        group("All-day alerts", isPart: true) {
            DateTimeField("All-day alerts ring at", selection: allDayTime, displayedComponents: .hourAndMinute)
                .font(Typeface.body)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
                .frame(minHeight: Metric.headerButton)
            note("Applies to events you create from now on. Events you already have keep their alerts. Quiet hours still apply.")
        }
        if !eventAlertsOn {
            note("Event alerts are off. Turn them on above so new events ring.")
        }
    }

    private var allDayTime: Binding<Date> {
        Binding(
            get: {
                let minute = hub.preferences.calendarAlerts.allDayMinute
                return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
            },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                hub.preferences.calendarAlerts.allDayMinute = (parts.hour ?? 9) * 60 + (parts.minute ?? 0)
            }
        )
    }

    private func defaultAlerts(_ title: String, list: Binding<[Int]>, allDay: Bool) -> some View {
        let theme = Theme.current
        let hour = AlertOffset.clock(hub.preferences.calendarAlerts.allDayMinute)
        return group(title, isPart: true) {
            if list.wrappedValue.isEmpty {
                VStack(alignment: .leading, spacing: Space.hairline * 2) {
                    Text("None")
                        .font(Typeface.body)
                        .foregroundStyle(theme.textSecondary.color)
                    Text("New events won't ring")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
                .frame(minHeight: Metric.headerButton, alignment: .leading)
            }
            ForEach(AlertOffset.sorted(list.wrappedValue), id: \.self) { minutes in
                HStack(spacing: Space.s2) {
                    VStack(alignment: .leading, spacing: Space.hairline * 2) {
                        Text(AlertOffset.name(minutes, allDay: allDay))
                            .font(Typeface.body)
                            .foregroundStyle(theme.textPrimary.color)
                        if allDay {
                            Text("at \(hour)")
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    Spacer()
                    Button {
                        list.wrappedValue.removeAll { $0 == minutes }
                    } label: {
                        Image(systemName: "xmark")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .frame(minWidth: Metric.headerButton, minHeight: Metric.headerButton)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(AlertOffset.name(minutes, allDay: allDay))")
                }
                .padding(.horizontal, Space.s4)
            }
            if list.wrappedValue.count < AlertOffset.maxPerEvent {
                Menu {
                    ForEach(AlertOffset.presets(allDay: allDay).filter { !list.wrappedValue.contains($0) }, id: \.self) { minutes in
                        Button(AlertOffset.name(minutes, allDay: allDay)) {
                            list.wrappedValue = AlertOffset.adding(minutes, to: list.wrappedValue)
                        }
                    }
                } label: {
                    Label("Add default alert", systemImage: "plus")
                        .font(Typeface.callout)
                        .foregroundStyle(theme.accent.color)
                        .frame(minHeight: Metric.headerButton)
                }
                .padding(.horizontal, Space.s4)
            }
        }
    }

    private var permissionCard: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s2) {
            Text("Notifications are off for Totality")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("Allow notifications to receive alerts from the modules you enable below.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            Group {
                if permission == .notDetermined {
                    HeaderPill("Allow notifications", isProminent: true) {
                        Task {
                            await hub.askPermission()
                            permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                            await hub.updateBadge()
                        }
                    }
                } else {
                    #if canImport(UIKit)
                    HeaderPill("Open Settings", action: openSystemSettings)
                    #endif
                }
            }
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }

    #if canImport(UIKit)
    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
    #endif

    private func group<Content: View>(_ title: String, isPart: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if isPart {
                Text(title)
                    .font(Typeface.caption)
                    .foregroundStyle(Theme.current.textSecondary.color)
                    .accessibilityAddTraits(.isHeader)
            } else {
                SectionLabel(title)
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.vertical, Space.s1)
                .neumorphic(.subtle, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        }
    }

    private func toggle(_ title: String, detail: String?, isOn: Binding<Bool>) -> some View {
        let theme = Theme.current
        return Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: Space.hairline * 2) {
                Text(title)
                    .font(Typeface.body)
                    .foregroundStyle(theme.textPrimary.color)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        }
        .tint(theme.accent.color)
        .onChange(of: isOn.wrappedValue) { _, _ in Haptics.play(.toggle) }
        .padding(.horizontal, Space.s4)
        .padding(.vertical, Space.s2)
        .frame(minHeight: Metric.headerButton)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Typeface.caption)
            .foregroundStyle(Theme.current.textSecondary.color)
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s2)
    }

    private func timePicker(_ title: String, minutes: Binding<Int>) -> some View {
        let date = Binding<Date>(
            get: { Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                minutes.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
        return DateTimeField(title, selection: date, displayedComponents: .hourAndMinute)
            .font(Typeface.callout)
            .foregroundStyle(Theme.current.textSecondary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
