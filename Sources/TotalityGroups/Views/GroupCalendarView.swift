import SwiftUI
import TotalityCore
import TotalityUI

struct GroupCalendarView: View {
    let model: GroupsModel
    let group: Group
    @State private var month = Date.now
    @State private var day: Date?
    @State private var making = false
    @State private var opened: GroupCalendar.Item?
    private let calendar = Calendar.current

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            if !group.channels.contains(where: { $0.kind == .calendar }) && !group.listingIncomplete {
                if model.ownRole(in: group) == .owner {
                    HeaderPill("Set up the calendar", isProminent: true) { Task { await model.setUpCalendar(in: group) } }
                        .disabled(model.isWorking)
                } else {
                    EmptyCard("The owner hasn't set up the calendar yet", systemImage: "calendar")
                }
            } else if let events = model.shownCalendar(of: group) {
                settings
                if events.hasUnreadable {
                    StateBanner("Some events couldn't be opened.", systemImage: "lock")
                }
                agenda(events)
            } else if model.calendarFailures.contains(group.room) || group.listingIncomplete || model.isSaved(group) {
                EmptyCard("Calendar couldn't load", systemImage: "exclamationmark.circle") {
                    HeaderPill("Try again") { Task { await model.load() } }
                }
            } else {
                LoadingCard("Calendar", status: "Opening events")
            }
        }
        .foregroundStyle(Theme.current.textPrimary.color)
        .sheet(item: $opened) { item in
            GroupEventDetail(model: model, group: group, id: item.id)
        }
        .sheet(isPresented: $making) {
            GroupEventEditor(model: model, group: group, date: day ?? month)
        }
        .onChange(of: model.requestedCalendarEvent?.event, initial: true) {
            guard let req = model.requestedCalendarEvent, req.group == group.room else { return }
            guard let item = model.shownCalendar(of: group)?.items.values.first(where: { $0.id.uuidString == req.event }) else { return }
            if let begins = item.post.begins { month = begins }
            opened = item
            model.requestedCalendarEvent = nil
        }
    }

    private var settings: some View {
        VStack(spacing: Space.s2) {
            Toggle("Show in my Calendar", isOn: Binding(
                get: { model.visibleLayers.contains(group.room) },
                set: { model.setVisible($0, group: group.room) }
            ))
            Toggle("Reminders", isOn: Binding(
                get: { !model.mutedLayers.contains(group.room) },
                set: { value in Task { await model.setReminders(value, group: group.room) } }
            ))
        }
        .font(Typeface.callout)
        .tint(Theme.current.accent.color)
        .itemCard()
    }

    @ViewBuilder private func agenda(_ events: GroupCalendar) -> some View {
        if let interval = calendar.dateInterval(of: .month, for: month) {
            let days = calendar.range(of: .day, in: .month, for: month) ?? 1..<1
            let range = day.flatMap { calendar.dateInterval(of: .day, for: $0) } ?? interval
            let items = events.items.values.filter {
                guard let start = $0.post.begins, let end = $0.post.ends else { return false }
                return start < range.end && end > range.start
            }.sorted { ($0.post.begins ?? .distantFuture) < ($1.post.begins ?? .distantFuture) }
            HStack(spacing: Space.s2) {
                HeaderButton("Previous month", systemImage: "chevron.left") { move(-1) }
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(Typeface.title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                HeaderButton("Next month", systemImage: "chevron.right") { move(1) }
                Spacer()
                if !items.isEmpty {
                    if model.canPost(to: .calendar, in: group) { HeaderButton("New event", systemImage: "plus") { making = true } }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            ScrollViewReader { strip in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.s2) {
                        FilterPill("All", isSelected: day == nil) { day = nil }
                        ForEach(days, id: \.self) { number in
                            if let date = calendar.date(byAdding: .day, value: number - 1, to: interval.start) {
                                FilterPill(date.formatted(.dateTime.weekday(.abbreviated).day()), isSelected: day == date) {
                                    day = day == date ? nil : date
                                }
                                .id(number)
                            }
                        }
                    }
                }
                .scrollClipDisabled()
                // This month opens at today, not at days that have gone by.
                .onChange(of: month, initial: true) {
                    guard calendar.isDate(month, equalTo: .now, toGranularity: .month) else { return }
                    strip.scrollTo(calendar.component(.day, from: .now), anchor: .center)
                }
            }
            if items.isEmpty {
                EmptyCard("No events", systemImage: "calendar") {
                    if model.canPost(to: .calendar, in: group) { HeaderPill("New event", isProminent: true) { making = true } }
                }
            }
            ForEach(items) { item in
                Button { opened = item } label: {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text(item.post.title ?? "").font(Typeface.headline)
                        Text(item.when).font(Typeface.caption)
                        if let place = item.post.place { Label(place, systemImage: "mappin") }
                        if item.post.askAnswers == true {
                            Text("\(item.count(.going)) going · \(item.count(.maybe)) maybe · \(item.count(.no)) no")
                                .foregroundStyle(Theme.current.textSecondary.color)
                        }
                    }
                    .font(Typeface.caption)
                    .multilineTextAlignment(.leading)
                    .itemCard()
                }
                .buttonStyle(SoftPress())
            }
        }
    }

    private func move(_ step: Int) {
        day = nil
        month = calendar.date(byAdding: .month, value: step, to: month) ?? month
    }
}

private extension GroupCalendar.Item {
    var when: String {
        guard let start = post.begins, let end = post.ends else { return "" }
        if post.allDay == true {
            let last = end.addingTimeInterval(-1)
            let dates = last <= start || Calendar.current.isDate(start, inSameDayAs: last)
                ? start.formatted(date: .abbreviated, time: .omitted)
                : (start..<last).formatted(Date.IntervalFormatStyle(date: .abbreviated))
            return "\(dates) · All day"
        }
        return EventConnectionTime.line(from: start, to: end, in: .current)
    }
}

struct GroupEventDetail: View {
    let model: GroupsModel
    let group: Group
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var cancelling = false
    @State private var sending = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: Space.s4) {
            ModuleHeader("Event", backTitle: "Close", onBack: { dismiss() }) { EmptyView() }
            if let item = model.shownCalendar(of: group)?.items[id] {
                PageScroll {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        Text(item.post.title ?? "").font(Typeface.title)
                        Label(item.when, systemImage: "calendar")
                        if let place = item.post.place { Label(place, systemImage: "mappin") }
                        Text("@\(item.author)").foregroundStyle(Theme.current.textSecondary.color)
                        if let minutes = item.post.remindMinutes {
                            Label(AlertOffset.name(minutes, allDay: item.post.allDay == true), systemImage: "bell")
                        }
                        if let ref = item.post.reference {
                            HeaderPill(ref.preview.title) {
                                if model.openReference?(ref, group.room) == true { dismiss() }
                                else { problem = "That link isn't available." }
                            }
                        }
                        if isWaiting { WaitingMark() }
                        if item.post.askAnswers == true {
                            HStack(spacing: Space.s2) {
                                ForEach(RSVP.allCases, id: \.self) { answer in
                                    FilterPill("\(answer.rawValue.capitalized) · \(item.count(answer))",
                                               isSelected: model.myAnswer(to: item, in: group) == answer) {
                                        respond(answer)
                                    }
                                }
                            }
                            .disabled(!model.canWrite(.calendar, in: group))
                        }
                        if item.author == model.ownUsername || model.ownRole(in: group)?.manages == true {
                            HStack(spacing: Space.s2) {
                                HeaderPill("Edit") { editing = true }
                                HeaderPill("Cancel event", isDestructive: true) { cancelling = true }
                            }
                            .disabled(!model.canPost(to: .calendar, in: group))
                        }
                        if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                    }
                    .font(Typeface.body)
                    .itemCard()
                    .disabled(sending)
                }
                .topScrollFade()
                .sheet(isPresented: $editing) { GroupEventEditor(model: model, group: group, item: item) }
                .confirmationDialog("Cancel this event?", isPresented: $cancelling, titleVisibility: .visible) {
                    Button("Cancel event", role: .destructive) { send(CalendarPost(kind: .cancel, id: id)) }
                    Button("Keep event", role: .cancel) {}
                }
            } else {
                EmptyCard("Event unavailable", systemImage: "calendar") { HeaderPill("Back") { dismiss() } }
            }
        }
        .headerPageInsets()
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
    }

    private var isWaiting: Bool { model.isWaitingAnswer(id, in: group) }

    private func respond(_ answer: RSVP) {
        sending = true
        Task {
            defer { sending = false }
            do {
                try await model.answerEvent(answer, to: id, in: group)
                problem = nil
            } catch { problem = GroupsModel.describe(error) }
        }
    }

    private func send(_ post: CalendarPost) {
        sending = true
        Task {
            defer { sending = false }
            do {
                try await model.send(post, in: group)
                problem = nil
                if post.kind == .cancel { dismiss() }
            } catch { problem = GroupsModel.describe(error) }
        }
    }
}
