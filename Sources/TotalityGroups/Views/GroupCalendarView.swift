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
                if events.hasUnreadable {
                    StateBanner("Some events couldn't be opened.", systemImage: "lock")
                }
                agenda(events)
                Toggle("Show in my calendar", isOn: Binding(
                    get: { model.visibleLayers.contains(group.room) },
                    set: { model.setVisible($0, group: group.room) }
                ))
                .font(Typeface.headline)
                .toggleStyle(GlassToggleStyle())
                .itemCard()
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

    @ViewBuilder private func agenda(_ events: GroupCalendar) -> some View {
        if let interval = calendar.dateInterval(of: .month, for: month) {
            let inMonth = events.items.values.filter {
                guard let start = $0.post.begins, let end = $0.post.ends else { return false }
                return start < interval.end && end > interval.start
            }.sorted { ($0.post.begins ?? .distantFuture, $0.id.uuidString) < ($1.post.begins ?? .distantFuture, $1.id.uuidString) }
            let items = day.flatMap { calendar.dateInterval(of: .day, for: $0) }.map { range in
                inMonth.filter { ($0.post.begins ?? .distantFuture) < range.end && ($0.post.ends ?? .distantPast) > range.start }
            } ?? inMonth
            monthCard(marked: Self.days(of: inMonth, in: interval, calendar: calendar))
            if items.isEmpty {
                EmptyCard("No events", systemImage: "calendar") {
                    if model.canPost(to: .calendar, in: group) { HeaderPill("New event", isProminent: true) { making = true } }
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { RowLine() }
                        Button { opened = item } label: {
                            GroupDocCardRow(item.post.title ?? "", subtitle: item.line(now: .now, calendar: calendar),
                                            systemImage: "calendar", color: Self.color(of: item.id))
                        }
                        .buttonStyle(SoftPress())
                    }
                }
                .docsCard()
            }
        }
    }

    private func monthCard(marked: Set<Date>) -> some View {
        let grid = MonthGrid(containing: month, calendar: calendar)
        let chosen = day ?? calendar.startOfDay(for: .now)
        return VStack(spacing: Space.s2) {
            HStack(spacing: Space.s2) {
                HeaderButton("Previous month", systemImage: "chevron.left") { move(-1) }
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(Typeface.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
                HeaderButton("Next month", systemImage: "chevron.right") { move(1) }
                if model.canPost(to: .calendar, in: group) { HeaderButton("New event", systemImage: "plus") { making = true } }
            }
            // At most six weeks, so nothing here needs to be lazy.
            Grid(horizontalSpacing: 0, verticalSpacing: Space.s1) {
                GridRow {
                    ForEach(Array(MonthGrid.weekdays(calendar).enumerated()), id: \.offset) { _, name in
                        Text(name).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                            .frame(maxWidth: .infinity)
                            .accessibilityHidden(true)
                    }
                }
                ForEach(0..<grid.days.count / 7, id: \.self) { week in
                    GridRow {
                        ForEach(0..<7, id: \.self) { weekday in
                            if let date = grid.days[week * 7 + weekday] {
                                dayButton(date, isChosen: date == chosen, isMarked: marked.contains(date))
                                    .frame(maxWidth: .infinity)
                            } else {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            }
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        // Seven columns can't hold the largest sizes. VoiceOver reads each day in full.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .itemCard()
    }

    private func dayButton(_ date: Date, isChosen: Bool, isMarked: Bool) -> some View {
        let theme = Theme.current
        return Button { day = day == date ? nil : date } label: {
            VStack(spacing: 2) {
                Text("\(calendar.component(.day, from: date))").font(Typeface.body).monospacedDigit()
                    .foregroundStyle(isChosen ? theme.accentOn.color : theme.textPrimary.color)
                Circle().fill(isMarked && !isChosen ? theme.gold.color : .clear).frame(width: 5, height: 5)
            }
            .frame(width: Metric.headerButton, height: Metric.headerButton)
            .background(isChosen ? theme.accent.color : .clear, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(SoftPress())
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted) + (isMarked ? ", has events" : ""))
        .accessibilityAddTraits(day == date ? .isSelected : [])
    }

    private static func color(of id: UUID) -> Color {
        let theme = Theme.current
        let colors = [theme.pine, theme.plum, theme.blue, theme.clay]
        return colors[Int(id.uuid.0) % colors.count].color
    }

    /// The days of a month that any of these events touches.
    static func days(of items: [GroupCalendar.Item], in month: DateInterval, calendar: Calendar) -> Set<Date> {
        var days = Set<Date>()
        for item in items {
            guard let start = item.post.begins, let end = item.post.ends else { continue }
            var day = calendar.startOfDay(for: max(start, month.start))
            while day < min(end, month.end) {
                days.insert(day)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        return days
    }

    private func move(_ step: Int) {
        day = nil
        month = calendar.date(byAdding: .month, value: step, to: month) ?? month
    }
}

extension GroupCalendar.Item {
    /// "Saturday 6:30 AM · 5 going". A day more than a week off is named by its date.
    func line(now: Date, calendar: Calendar) -> String {
        guard let start = post.begins, let end = post.ends else { return "" }
        let today = calendar.startOfDay(for: now)
        let soon = start >= today && start < (calendar.date(byAdding: .day, value: 7, to: today) ?? today)
        let name = soon ? start.formatted(.dateTime.weekday(.wide)) : start.formatted(.dateTime.month(.abbreviated).day())
        let time = calendar.component(.minute, from: start) == 0
            ? start.formatted(.dateTime.hour()) : start.formatted(.dateTime.hour().minute())
        var line = "\(name) \(time)"
        if post.allDay == true {
            line = calendar.isDate(start, inSameDayAs: end.addingTimeInterval(-1)) ? "\(name) · All day" : when
        }
        return post.askAnswers == true ? "\(line) · \(count(.going)) going" : line
    }

    /// The date line of the event's own page.
    var heading: String {
        guard let start = post.begins, let end = post.ends else { return "" }
        guard post.allDay != true, Calendar.current.isDate(start, inSameDayAs: end) else { return when }
        return start.formatted(.dateTime.weekday(.wide).month(.wide).day()) + " · "
            + (start..<end).formatted(.interval.hour().minute())
    }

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
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editing = false
    @State private var cancelling = false
    @State private var sending = false
    @State private var problem: String?

    var body: some View {
        let item = model.shownCalendar(of: group)?.items[id]
        VStack(spacing: Space.s4) {
            ModuleHeader(item?.post.title ?? "Event", subtitle: group.name, backTitle: "Back", onBack: { dismiss() }) {
                if let item, mayChange(item) {
                    HeaderMenu("More for this event", systemImage: "ellipsis") {
                        Button("Edit", systemImage: "pencil") { editing = true }
                        Button("Cancel event", systemImage: "trash", role: .destructive) { cancelling = true }
                    }
                    .disabled(sending || !model.canPost(to: .calendar, in: group))
                }
            }
            if let item {
                PageScroll {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(item.post.title ?? "").font(Typeface.display)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(item.heading)
                                if let place = item.post.place { Text(place) }
                            }
                            .foregroundStyle(Theme.current.textSecondary.color)
                        }
                        if isWaiting { WaitingMark() }
                        if item.post.askAnswers == true { answers(item) }
                        if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                        facts(item)
                        if let place = item.post.place, let start = item.post.begins, let end = item.post.ends,
                           let provider = model.placeForecaster?() {
                            GroupEventWeather(place: place, start: start, end: end, provider: provider)
                        }
                    }
                    .font(Typeface.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .topScrollFade()
                .sheet(isPresented: $editing) { GroupEventEditor(model: model, group: group, item: item) }
                .confirmationDialog("Cancel this event?", isPresented: $cancelling, titleVisibility: .visible) {
                    Button("Cancel event", role: .destructive) { send(CalendarPost(kind: .cancel, id: id)) }
                    Button("Keep event", role: .cancel) {}
                }
            } else {
                EmptyCard("Event unavailable", systemImage: "calendar") { HeaderPill("Back") { dismiss() } }
                Spacer(minLength: 0)
            }
        }
        .headerPageInsets()
        .foregroundStyle(Theme.current.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
    }

    private func mayChange(_ item: GroupCalendar.Item) -> Bool {
        item.author == model.ownUsername || model.ownRole(in: group)?.manages == true
    }

    private func answers(_ item: GroupCalendar.Item) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: Space.s2)) : AnyLayout(HStackLayout(spacing: Space.s2))
        return layout {
            ForEach(RSVP.allCases, id: \.self) { answer in
                let mine = model.myAnswer(to: item, in: group) == answer
                HeaderPill(answer.rawValue.capitalized, isProminent: mine, expands: true, primaryText: true) { respond(answer) }
                    .accessibilityAddTraits(mine ? .isSelected : [])
            }
        }
        .disabled(sending || !model.canWrite(.calendar, in: group))
    }

    private func facts(_ item: GroupCalendar.Item) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if item.post.askAnswers == true {
                SettingsRow("Going", value: "\(item.count(.going))", hasChevron: false)
                RowLine()
                SettingsRow("Maybe", value: "\(item.count(.maybe))", hasChevron: false)
                RowLine()
                if item.count(.no) > 0 {
                    SettingsRow("No", value: "\(item.count(.no))", hasChevron: false)
                    RowLine()
                }
            }
            if let ref = item.post.reference {
                let isChannel = ref.module == .messages
                Button {
                    if model.openReference?(ref, group.room) == true { dismiss() }
                    else { problem = "That link isn't available." }
                } label: {
                    SettingsRow(isChannel ? "Channel" : "Document",
                                value: isChannel ? String(ref.preview.title.drop { $0 == "#" }) : ref.preview.title,
                                hasChevron: false)
                }
                .buttonStyle(SoftPress())
                RowLine()
            }
            if let minutes = item.post.remindMinutes {
                SettingsRow("Reminder", value: AlertOffset.name(minutes, allDay: item.post.allDay == true), hasChevron: false)
                RowLine()
            }
            SettingsRow("Added by", value: "@\(item.author)", hasChevron: false)
        }
        .docsCard()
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
