import SwiftUI
import TotalityCore

/// Pick a time to be reminded of an item (mockup screen 10). One sheet for every module.
public struct RemindMeSheet: View {
    let draft: RemindMeDraft
    /// When it changes an existing reminder's time instead of adding one.
    let editing: RemindMeItem?
    let onDone: () -> Void
    @State private var choice: Choice
    @State private var custom: Date
    @State private var problem: String?
    /// Tonight's time as it was when the sheet opened, so the choice never changes under the person.
    private let tonightAt: Date?
    private let tomorrowAt: Date

    enum Choice: String, CaseIterable, Identifiable {
        case tonight, tomorrow, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .tonight: "Tonight"
            case .tomorrow: "Tomorrow"
            case .custom: "Custom"
            }
        }
    }

    public init(draft: RemindMeDraft, editing: RemindMeItem? = nil, onDone: @escaping () -> Void) {
        self.draft = draft
        self.editing = editing
        self.onDone = onDone
        let now = Date()
        tonightAt = Self.tonight(after: now)
        tomorrowAt = Self.tomorrowMorning(after: now)
        let start = editing?.fireDate ?? Self.tomorrowMorning(after: now)
        _choice = State(initialValue: editing == nil ? (Self.tonight(after: now) == nil ? .tomorrow : .tonight) : .custom)
        _custom = State(initialValue: start)
    }

    /// 6 PM today, while that's still at least half an hour away.
    static func tonight(after now: Date, calendar: Calendar = .current) -> Date? {
        guard let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now),
              evening.timeIntervalSince(now) >= 1800 else { return nil }
        return evening
    }

    /// 9 AM tomorrow.
    static func tomorrowMorning(after now: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
    }

    private var choices: [Choice] {
        tonightAt == nil ? [.tomorrow, .custom] : [.tonight, .tomorrow, .custom]
    }

    private var fireDate: Date {
        switch choice {
        case .tonight: tonightAt ?? tomorrowAt
        case .tomorrow: tomorrowAt
        case .custom: custom
        }
    }

    public var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Remind me", backTitle: "Cancel", onBack: onDone) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(draft.title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                        Text(draft.source).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .itemCard()
                    VStack(alignment: .leading, spacing: Space.s3) {
                        FilterPills(choices, selection: $choice) { $0.title }
                        if choice == .custom {
                            DateTimeField("Date", selection: $custom, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: [.date])
                            DateTimeField("Time", selection: $custom, displayedComponents: [.hourAndMinute])
                        } else {
                            Text(fireDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().hour().minute()))
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textPrimary.color)
                        }
                    }
                    .font(Typeface.body)
                    .itemCard()
                    Text("The title and where it’s from show in the alert, including on the lock screen.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                    if fireDate <= Date() {
                        Text("Choose a time that hasn’t passed.")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    HeaderPill("Set reminder", isProminent: true, expands: true) { set() }
                        .disabled(fireDate <= Date())
                    HeaderPill("Cancel", expands: true, action: onDone)
                }
            }
            .scrollClipDisabled()
        }
        .padding(Space.s4)
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .task { await NotificationHub.shared.askPermission() }
    }

    private func set() {
        do {
            problem = nil
            if let editing {
                try RemindMe.shared.reschedule(editing.id, to: fireDate)
            } else {
                try RemindMe.shared.add(RemindMeItem(target: draft.target, title: draft.title, source: draft.source, fireDate: fireDate))
            }
            onDone()
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Upcoming reminders set with Remind me (mockup screen 11).
public struct SnoozedView: View {
    let onOpen: (NotificationTarget) -> Void
    @State private var changing: RemindMeItem?
    @State private var problem: String?

    public init(onOpen: @escaping (NotificationTarget) -> Void) {
        self.onOpen = onOpen
    }

    public var body: some View {
        // Redrawn each minute, so a reminder that has fired leaves the list.
        TimelineView(.periodic(from: .now, by: 60)) { _ in list }
            .sheet(item: $changing) { item in
                RemindMeSheet(draft: RemindMeDraft(target: item.target, title: item.title, source: item.source), editing: item) {
                    changing = nil
                }
            }
    }

    private var list: some View {
        let theme = Theme.current
        let remind = RemindMe.shared
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline) {
                Text("Snoozed").font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Spacer(minLength: 0)
                if !remind.upcoming.isEmpty {
                    Text("\(remind.upcoming.count) upcoming").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
            if let notice = remind.notice { StateBanner(notice, systemImage: "exclamationmark.circle") }
            switch remind.phase {
            case .failed:
                Text("Couldn’t load reminders").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .itemCard()
            case .closed:
                Text("Sign in to see reminders").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .itemCard()
            case .ready where remind.upcoming.isEmpty:
                Text("Nothing snoozed").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .itemCard()
            case .ready:
                ForEach(remind.upcoming) { item in
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Button { onOpen(item.target) } label: {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text(item.fireDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().hour().minute()))
                                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                                Text(item.title).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                                Text(item.source).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(SoftPress())
                        HStack(spacing: Space.s2) {
                            HeaderPill("Change time") { changing = item }
                            HeaderPill("Remove") {
                                do { try remind.remove(item.id) } catch { problem = error.localizedDescription }
                            }
                        }
                    }
                    .itemCard()
                }
            }
        }
    }
}
