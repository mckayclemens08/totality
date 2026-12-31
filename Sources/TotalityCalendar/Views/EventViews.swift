import SwiftUI
import TotalityCore
import TotalityUI

/// One event, with edit and delete actions for Totality events and editable Google events.
struct EventDetailView: View {
    @State private var invitingGuests = false
    @State private var guestProblem: String?
    let entry: CalendarEntry
    let model: CalendarModel
    let onOpen: (ContentRef) -> Void
    let onChanged: () -> Void
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var editingGoogle = false
    @State private var googleProblem: String?
    @State private var alarmDraft: AlarmDraft?
    @State private var alarmSet: String?
    @State private var taskDraft: TaskDraft?
    @State private var connectionNotice: String?
    @State private var mailLine: String?
    @Environment(\.calendarHandoffs) private var calendarHandoffs
    @State private var chatShare: ShareRequest?
    @Environment(\.chatSharePresenter) private var chatSharePresenter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.askTotality) private var askTotality
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    /// An hour before a timed event that's still ahead, through the Clock (issue 204).
    private var alarmOffer: AlarmDraft? {
        let now = model.currentDate
        guard model.alarmMaker != nil, !entry.isAllDay, entry.start > now else { return nil }
        let early = entry.start.addingTimeInterval(-3600)
        return AlarmDraft(
            label: entry.title, fireDate: early > now ? early : entry.start,
            source: TaskSource(module: .calendar, itemID: entry.id, title: entry.title)
        )
    }

    private var google: GoogleEventKey? {
        if case .device(let event) = entry.source { event.google } else { nil }
    }

    private var occurrence: EventOccurrence? {
        if case .own(let occurrence) = entry.source { occurrence } else { nil }
    }

    /// Every alert, as the editor names them. Google's are the ones kept on this iPhone.
    private var alertNames: [String] {
        if let occurrence {
            return occurrence.event.alerts.map { AlertOffset.name($0, allDay: occurrence.event.isAllDay) }
        }
        if let google { return model.deviceAlerts(for: google).map { AlertOffset.name($0, allDay: entry.isAllDay) } }
        return []
    }

    private var dateLine: String {
        let timing = Date.FormatStyle(date: .complete, time: .omitted)
        if entry.isAllDay, occurrence != nil || google != nil {
            let (first, last) = entry.dayBounds(in: model.display)
            let start = model.written(first, timing)
            return first == last ? start : "\(start) to \(model.written(last, timing))"
        }
        return model.written(entry.start, timing)
    }

    private var timeLine: String {
        if entry.isAllDay { return "All day" }
        let time = Date.FormatStyle(date: .omitted, time: .shortened)
        let start = model.written(entry.start, time)
        if entry.start == entry.end { return start }
        if model.display.isDate(entry.start, inSameDayAs: entry.end) {
            if entry.end > entry.start {
                let interval = Date.IntervalFormatStyle(
                    time: .shortened, calendar: model.display, timeZone: model.display.timeZone
                )
                return (entry.start..<entry.end).formatted(interval)
            }
            return "\(start) – \(model.written(entry.end, time))"
        }
        let end = model.written(entry.end, Date.FormatStyle(date: .complete, time: .shortened))
        return "\(start) to \(end)"
    }

    private var calendarName: String? {
        switch entry.source {
        case .own:
            "Totality"
        case .device(let event):
            event.calendarTitle.isEmpty ? (google == nil ? "Device calendar" : "Google Calendar") : event.calendarTitle
        case .linked:
            nil
        }
    }

    private var notes: String { entry.notes }

    var body: some View {
        VStack(spacing: Space.s3) {
            header
                .padding(.horizontal, Space.s4)
                .padding(.top, Space.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: Metric.tileGap) {
                    summary
                    if let occurrence, !entry.isAllDay, !entry.location.isEmpty {
                        EventTravelCard(occurrence: occurrence, place: entry.location, model: model)
                    }
                    if let roomID = occurrence?.event.callRoomID { EventCallCard(occurrenceID: entry.id, roomID: roomID) }
                    details
                    calendarCard
                    if !notes.isEmpty { notesCard }
                }
                .font(Typeface.tileRow)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s4)
            }
        }
        .background(Backdrop())
        .edgeSwipeBack { dismiss() }
        .navigationBarBackButtonHidden()
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .addToTasksSheet($taskDraft, maker: model.taskMaker) { made in connectionNotice = made.line }
        .alert("Calendar", isPresented: Binding(get: { connectionNotice != nil }, set: { if !$0 { connectionNotice = nil } })) {
            Button("OK", role: .cancel) { connectionNotice = nil }
        } message: {
            Text(connectionNotice ?? "")
        }
        .setAlarmSheet($alarmDraft, maker: model.alarmMaker) { made in alarmSet = made.line }
        .chatShareSheet(item: $chatShare)
        .sheet(isPresented: $editingGoogle) {
            if let google {
                NavigationStack {
                    EventEditorView(model: model, draft: model.draft(for: google), occurrence: nil, google: google, onDone: {
                        editingGoogle = false
                        onChanged()
                    }, onCancel: { editingGoogle = false })
                }
                .tint(Theme.current.accent.color)
            }
        }
        .alert("Google Calendar", isPresented: googleProblemShown) {
            Button("OK", role: .cancel) { googleProblem = nil }
        } message: {
            Text(googleProblem ?? "")
        }
        .sheet(isPresented: $invitingGuests) {
            if let occurrence {
                CalendarGuestsSheet(model: model, eventID: occurrence.event.id) { invitingGuests = false }
            }
        }
        .sheet(isPresented: $editing) {
            if let occurrence {
                NavigationStack {
                    EventEditorView(model: model, draft: model.draft(for: occurrence), occurrence: occurrence, onDone: {
                        editing = false
                        onChanged()
                    }, onCancel: { editing = false })
                }
                .tint(Theme.current.accent.color)
            }
        }
        .alert("Guests", isPresented: Binding(get: { guestProblem != nil }, set: { if !$0 { guestProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(guestProblem ?? "")
        }
        .sheet(isPresented: $confirmingDelete) {
            CalendarDeleteSheet(
                title: entry.title,
                repeats: occurrence?.event.repeatRule != nil || google?.repeats == true,
                hasGuests: occurrence.map { !CalendarModel.invitedGuests($0.event).isEmpty } ?? false,
                detail: google == nil ? nil : GoogleCalendarWording.deleteDetail,
                onDelete: { scope, tellGuests in
                    confirmingDelete = false
                    if let occurrence {
                        if tellGuests { deleteAndTell(occurrence, scope) } else { delete(occurrence, scope) }
                    } else if let google {
                        deleteGoogle(google, scope)
                    }
                },
                onClose: { confirmingDelete = false }
            )
        }
        #if DEBUG
        .task {
            switch model.debugRoute {
            case "cal-del": confirmingDelete = true
            case "guests": invitingGuests = true
            case "m-repeat": editing = true
            default: break
            }
        }
        #endif
    }

    private var canChange: Bool { occurrence != nil || google?.canEdit == true }

    private var header: some View {
        let canSetAlarm = alarmOffer != nil
        return HStack(spacing: Space.s2) {
            HeaderButton("Back", systemImage: "chevron.left") { dismiss() }
            Spacer(minLength: 0)
            if canChange {
                HeaderButton("Edit", systemImage: "square.and.pencil") {
                    if occurrence != nil { editing = true } else { editingGoogle = true }
                }
            }
            if canChange || (askTotality != nil && entry.isAvailableToAsk) || canSetAlarm
                || (calendarName != nil && (chatSharePresenter != nil || model.taskMaker != nil || calendarHandoffs.composeEventEmail != nil)) {
                HeaderMenu("More", systemImage: "ellipsis") {
                    if entry.isAvailableToAsk {
                        AskTotalityMenuButton(context: AIAskContext(id: entry.id, module: .calendar))
                    }
                    if canSetAlarm {
                        Button("Set an alarm", systemImage: "alarm") { alarmDraft = alarmOffer }
                    }
                    if calendarName != nil, model.taskMaker != nil {
                        Button("Add to Tasks", systemImage: "checkmark.circle") {
                            taskDraft = entry.taskDraft(in: model.display)
                        }
                    }
                    if calendarName != nil, let compose = calendarHandoffs.composeEventEmail {
                        Button("Email details…", systemImage: "envelope") {
                            Task {
                                guard let current = await model.currentConnectionEntry(entry),
                                      let draft = current.emailDraft(in: model.display) else {
                                    connectionNotice = "This event isn’t available."
                                    return
                                }
                                if !compose(draft) { connectionNotice = "Mail isn’t available right now." }
                            }
                        }
                    }
                    if chatSharePresenter != nil, calendarName != nil {
                        Button("Send in a chat", systemImage: "bubble.left") {
                            chatShare = entry.messageShare(date: dateLine, time: timeLine, zone: model.display.timeZone)
                        }
                    }
                    if canChange {
                        Button("Delete…", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                            .disabled(occurrence == nil && model.isSendingToGoogle)
                    }
                }
            }
        }
    }

    private var summary: some View {
        let time = timeLine
        return VStack(alignment: .leading, spacing: Space.s2) {
            ScreenTitle(entry.title)
            VStack(alignment: .leading, spacing: Space.s1) {
                if entry.isAllDay {
                    timeText("\(dateLine) · \(time)")
                } else {
                    SwiftUI.TimelineView(.everyMinute) { context in
                        let countdown = EventTiming.countdown(to: entry.start, from: context.date)
                        timeText(["\(dateLine) · \(time)", countdown].compactMap(\.self).joined(separator: " · "))
                    }
                }
                if !entry.location.isEmpty { timeText(entry.location) }
            }
        }
    }

    /// What the event came from and what's attached to it.
    @ViewBuilder private var links: some View {
        let event = occurrence?.event
        if let source = event?.appointmentSource ?? event?.cameFrom?.chat {
            Button {
                if calendarHandoffs.openAppointmentSource?(source) != true {
                    connectionNotice = "This chat isn’t available."
                }
            } label: {
                LinkTileRow("From Messages · \(source.title)", systemImage: "bubble.left", tint: Theme.current.pine)
            }
            .buttonStyle(.plain)
        }
        if case .mail(let ref) = event?.cameFrom {
            Button {
                Task {
                    if let open = calendarHandoffs.openMail { mailLine = await open(ref) }
                    else { mailLine = "Mail isn’t available right now." }
                }
            } label: {
                LinkTileRow(ref.preview.title, detail: mailLine ?? "The mail this came from", systemImage: "envelope", tint: Theme.current.blue)
            }
            .buttonStyle(.plain)
        }
        ForEach(event?.attachments ?? [], id: \.id) { ref in
            AttachmentRow(ref: ref, model: model, onOpen: onOpen)
        }
    }

    private var hasLinks: Bool {
        let event = occurrence?.event
        return event?.appointmentSource != nil || event?.cameFrom != nil || event?.attachments.isEmpty == false
    }

    private func timeText(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(Theme.current.textSecondary.color)
    }

    @ViewBuilder private var details: some View {
        if occurrence != nil || google != nil || alarmSet != nil {
            GlassGroup {
                if hasLinks { links }
                if let occurrence, occurrence.event.inviteUID == nil, model.invitationMailer != nil {
                    let count = occurrence.event.guests?.count ?? 0
                    Button { invitingGuests = true } label: {
                        SettingsRow("Guests", value: count == 0 ? "None" : "\(count)", hasChevron: true)
                    }
                    .buttonStyle(.plain)
                }
                if occurrence != nil || google != nil {
                    let alerts = alertNames
                    detailRow("Alert", alerts.isEmpty ? (google == nil ? "None" : "None set here") : alerts.joined(separator: ", "))
                }
                if let occurrence {
                    detailRow("Repeats", occurrence.event.repeatRule?.description(in: model.display) ?? "Never")
                } else if let google {
                    detailRow("Repeats", google.repeats ? "In Google Calendar" : "Never")
                }
                if let alarmSet {
                    Text(alarmSet)
                        .font(Typeface.caption)
                        .foregroundStyle(Theme.current.textSecondary.color)
                        .padding(.vertical, Space.s2)
                }
            }
        }
    }

    @ViewBuilder private var calendarCard: some View {
        if calendarName != nil {
            GlassGroup {
                if occurrence != nil {
                    detailRow("Calendar", "Totality · encrypted")
                } else if case .device(let event) = entry.source {
                    deviceDetails(event)
                }
            }
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        SettingsRow(label, value: value, hasChevron: false)
    }

    @ViewBuilder private func deviceDetails(_ event: DeviceEvent) -> some View {
        switch event.origin {
        case .device:
            detailRow("Calendar", "Read-only here. Totality doesn't encrypt this event.")
        case .google(let account, let link):
            detailRow("Calendar", GoogleCalendarWording.origin(event.calendarTitle, canEdit: event.google?.canEdit == true))
            if event.google?.canAllowEditing == true || link != nil {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if event.google?.canAllowEditing == true {
                        Text(GoogleCalendarWording.allowEditing)
                            .font(Typeface.caption)
                            .foregroundStyle(Theme.current.textSecondary.color)
                        HeaderPill("Allow editing for \(account)", expands: true) {
                            let session = webAuthenticationSession
                            Task {
                                await model.allowGoogleEditing(account) { page, scheme in
                                    try await session.authenticate(using: page, callbackURLScheme: scheme, preferredBrowserSession: .shared)
                                }
                            }
                        }
                        .disabled(model.isConnectingGoogle)
                        if model.isConnectingGoogle {
                            ProgressView("Connecting to Google")
                        }
                    }
                    if let link {
                        Link(destination: link) {
                            Label("Open in Google Calendar", systemImage: "arrow.up.right.square")
                        }
                    }
                }
                .padding(.vertical, Space.s2)
                .tint(Theme.current.accent.color)
            }
        }
    }

    private var notesCard: some View {
        textCard("Notes") {
            if notes.isEmpty {
                Text("No notes yet.")
                    .foregroundStyle(Theme.current.textSecondary.color)
            } else {
                InlineMarkdown.text(MentionText.markdownLinked(notes))
                    .textSelection(.enabled)
            }
        }
    }

    private func textCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(title.uppercased())
                .font(Typeface.tileLabel)
                .tracking(Typeface.tileLabelTracking)
                .foregroundStyle(Theme.current.textSecondary.color)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }

    private func delete(_ occurrence: EventOccurrence, _ scope: EditScope) {
        Task {
            await model.delete(occurrence, scope: scope)
            onChanged()
        }
    }

    private func deleteAndTell(_ occurrence: EventOccurrence, _ scope: EditScope) {
        Task {
            guestProblem = await model.deleteTellingGuests(occurrence, scope: scope)
            onChanged()
        }
    }

    private func deleteGoogle(_ key: GoogleEventKey, _ scope: EditScope) {
        Task {
            if let problem = await model.deleteGoogle(key, scope: scope) {
                googleProblem = GoogleCalendarWording.notSaved(problem)
            } else {
                onChanged()
            }
        }
    }

    private var googleProblemShown: Binding<Bool> {
        Binding(get: { googleProblem != nil }, set: { if !$0 { googleProblem = nil } })
    }
}

/// Something an event links to: a colored tile for its kind, its name and a chevron.
private struct LinkTileRow: View {
    let title: String
    let detail: String?
    let systemImage: String
    let tint: ColorToken

    init(_ title: String, detail: String? = nil, systemImage: String, tint: ColorToken) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.tint = tint
    }

    var body: some View {
        HStack(spacing: Space.s3) {
            TileIconSquare(systemImage, color: tint.color)
            SettingsRow(title, detail: detail, hasChevron: true)
        }
    }
}

private struct AttachmentRow: View {
    let ref: ContentRef
    let model: CalendarModel
    let onOpen: (ContentRef) -> Void
    @State private var state: CalendarModel.AttachmentState?
    @State private var actionLookup: Task<Void, Never>?

    var body: some View {
        let theme = Theme.current
        Group {
            switch state {
            case .available(let current):
                Button {
                    startLookup(open: true)
                } label: {
                    LinkTileRow(current.preview.title, systemImage: current.kind == .note ? "note.text" : "doc.text", tint: theme.clay)
                }
                .buttonStyle(SoftPress())
            case .missing:
                Label("\(ref.preview.title) is no longer here.", systemImage: "questionmark.folder")
                    .foregroundStyle(theme.textSecondary.color)
            case .unavailable:
                Button {
                    startLookup(open: false)
                } label: {
                    Label("\(ref.preview.title) couldn’t open. Unlock and try again.", systemImage: "lock.slash")
                        .foregroundStyle(theme.accent.color)
                }
                .buttonStyle(TextPress())
            case .unsupported:
                Label(ref.preview.title, systemImage: "doc")
                    .foregroundStyle(theme.textSecondary.color)
            case nil:
                ProgressView("Checking \(ref.preview.title)…")
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .padding(.top, Space.s1)
        .task(id: ref) { await check() }
        .onDisappear { actionLookup?.cancel() }
    }

    private func startLookup(open: Bool) {
        actionLookup?.cancel()
        actionLookup = Task { await check(open: open) }
    }

    private func check(open: Bool = false) async {
        guard !Task.isCancelled else { return }
        state = nil
        let result = await model.attachmentState(ref)
        guard !Task.isCancelled else { return }
        state = result
        if open, case .available(let current) = result { onOpen(current) }
    }
}

extension CalendarFileSource {
    var chat: AppointmentSource? {
        if case .chat(let source) = self { source } else { nil }
    }
}

extension RepeatRule {
    func description(in display: Calendar) -> String {
        guard let until else { return words }
        return "\(words) until \(until.start(in: display).formatted(date: .abbreviated, time: .omitted))"
    }
}

/// Creating an event and editing one are the same form. Saving a repeating event asks how far it goes.
/// A Google event, or a new one on a Google calendar, goes through a confirm sheet first, and only its
/// press sends anything (issue 88).
struct EventEditorView: View {
    let model: CalendarModel
    let occurrence: EventOccurrence?
    /// The Google event being edited, or nil.
    let google: GoogleEventKey?
    let appointment: AppointmentDraft?
    let onDone: () -> Void
    let onCancel: () -> Void
    @State private var draft: EventDraft
    /// Where a new event goes. Nil is Totality's own calendar, the default (issue 88, decision 9).
    @State private var target: GoogleTarget?
    @State private var pending: GoogleChange?
    /// Waiting for Continue, when later changed occurrences would be set back.
    @State private var reverting: GoogleChange?
    @State private var countingLater = false
    @State private var choosingGoogleScope = false
    @State private var choosingScope = false
    /// The guest the typed line added, so changing the line can take them back.
    @State private var guestFromLine: String?
    @State private var attaching = false
    @State private var showingNotes = false
    /// The notes, with their mention links, from before a new event was moved to Google.
    @State private var notesBeforeGoogle: String?
    @State private var choosingCallChat = false
    @State private var addingGuests = false
    @State private var confirmedTime = false
    @State private var savingAppointment = false
    /// The one line a new event is typed in.
    @State private var line = ""
    @State private var read: EventLine?
    /// Once a time was set by hand, the line no longer changes it.
    @State private var timeByHand = false
    @State private var showingTimes: Bool
    @State private var showingAlerts = false
    @State private var showingMore = false
    /// Fields under More that had a value when the form opened, shown on the page instead.
    @State private var onPage: [Field]
    @State private var callName: String?
    @State private var choosingRepeat = false
    @State private var saved = false
    @State private var began = false
    @Environment(\.locale) private var locale
    private let base: EventDraft
    @Environment(\.timeZone) private var editorTimeZone
    @Environment(\.calendarCalls) private var calendarCalls
    @FocusState private var typingTitle: Bool

    init(
        model: CalendarModel, draft: EventDraft, occurrence: EventOccurrence?, google: GoogleEventKey? = nil,
        appointment: AppointmentDraft? = nil, onDone: @escaping () -> Void, onCancel: (() -> Void)? = nil
    ) {
        self.model = model
        self.occurrence = occurrence
        self.google = google
        self.appointment = appointment
        self.onDone = onDone
        self.onCancel = onCancel ?? onDone
        _draft = State(initialValue: draft)
        base = draft
        let isNew = occurrence == nil && google == nil
        _showingTimes = State(initialValue: !isNew || appointment != nil)
        _onPage = State(initialValue: Self.filled(draft))
    }

    /// A new event typed from nothing, which is read as one line.
    private var typesOneLine: Bool { occurrence == nil && google == nil && appointment == nil }

    var body: some View {
        let theme = Theme.current
        return VStack(spacing: 0) {
            ModuleHeader(occurrence == nil && google == nil ? "New event" : "Edit event",
                         backTitle: occurrence == nil && google == nil ? "Back" : "Cancel", isBackDisabled: savingAppointment, onBack: onCancel) {
                if savingAppointment { ProgressView("Saving event…").labelsHidden() }
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if let google {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            GlassGroup {
                                Label("\(google.calendarTitle) (\(google.account))", systemImage: "calendar")
                                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                            }
                            caption(GoogleCalendarWording.savedToGoogle)
                        }
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        titleCard
                        if let appointment, !appointment.timeNote.isEmpty { caption(appointment.timeNote) }
                    }
                    rows
                    if target == nil, showingAlerts {
                        AlertsSection(
                            alerts: $draft.alerts, isAllDay: draft.isAllDay, start: draft.start, display: model.display,
                            allDayMinute: model.alertDefaults().allDayMinute,
                            footer: google != nil
                                ? "Google keeps its own alerts. Ones you set here are encrypted, sync across your Totality devices, and aren't sent to Google."
                                : ReminderPlanner.alertPrivacy
                        )
                    }
                    if let source = draft.appointmentSource { appointmentBacklink(source) }
                    if google?.repeats == true {
                        GlassGroup {
                            Text(GoogleCalendarWording.repeatStaysGoogle)
                                .font(Typeface.callout)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    more
                    // Where it will be kept, when that isn't only here.
                    if isGoogle, google == nil { caption(GoogleCalendarWording.savedToGoogle) }
                }
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .pickerStyle(.menu)
                .padding(Space.s4)
            }
            .topScrollFade()
            HeaderPill(occurrence == nil && google == nil ? "Add" : "Save", isProminent: true, expands: true, action: save)
                .disabled(savingAppointment || (appointment?.needsTimeConfirmation == true && !confirmedTime))
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s2)
        }
        .background(Backdrop())
        .tint(Theme.current.accent.color)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task { begin() }
        .onChange(of: line) { readLine() }
        .onDisappear(perform: keep)
        .onChange(of: draft.isAllDay) { _, allDay in
            // A new event's alerts follow the kind of event, as long as they're still the starting ones.
            if occurrence == nil, google == nil { draft.alerts = model.alertsAfterSwitching(draft.alerts, toAllDay: allDay) }
        }
        .interactiveDismissDisabled(savingAppointment)
        .edgeSwipeBack(occurrence == nil && google == nil && !savingAppointment ? onCancel : nil)
        .sheet(isPresented: $addingGuests) {
            CalendarGuestsSheet(model: model, draftGuests: $draft.guests) { addingGuests = false }
        }
        .sheet(isPresented: $choosingCallChat) {
            CalendarCallPicker(selection: draft.callRoomID) { room in
                draft.callRoomID = room
                choosingCallChat = false
            }
        }
        .sheet(isPresented: $attaching) {
            NavigationStack {
                AttachmentPicker(model: model, chosen: draft.attachments) { ref in
                    draft.attachments.append(ref)
                    attaching = false
                } onCancel: {
                    attaching = false
                }
            }
            .tint(theme.accent.color)
        }
        .confirmationDialog("Change which events?", isPresented: $choosingScope, titleVisibility: .visible) {
            Button("This event") { finish(.thisOccurrence) }
            Button("This and later") { finish(.thisAndLater) }
            Button("All") { finish(.allOccurrences) }
        }
        .confirmationDialog("Change which events?", isPresented: $choosingGoogleScope, titleVisibility: .visible) {
            Button("This event") { askGoogle(.thisOccurrence) }
            Button("This and later") { askGoogle(.thisAndLater) }
            Button("All") { askGoogle(.allOccurrences) }
        }
        .alert(GoogleCalendarProblem.revertWarning(reverting?.reverting ?? 0), isPresented: Binding(
            get: { reverting != nil }, set: { if !$0 { reverting = nil } }
        ), presenting: reverting) { change in
            Button("Continue") { pending = change }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $pending) { change in
            NavigationStack {
                GoogleConfirmSheet(model: model, change: change) {
                    pending = nil
                    saved = true
                    model.keptNewEvent = nil
                    if let google { Task { await model.setDeviceAlerts(draft.alerts, for: google) } }
                    onDone()
                } onCancel: {
                    pending = nil
                }
            }
            .tint(theme.accent.color)
        }
        .alert("Calendar", isPresented: noticeShown) {
            Button("OK", role: .cancel) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
        .fullSheet()
    }

    private var titleCard: some View {
        GlassGroup {
            VStack(alignment: .leading, spacing: Space.s3) {
                TextField("Title", text: typesOneLine ? $line : $draft.title, prompt: .prompt("Title"))
                    .font(Typeface.title)
                    .focused($typingTitle)
                    .raisedField()
                // What was understood, before anything is saved. Each opens the times to change them.
                SideBySide {
                    HeaderPill(dayChip) { showingTimes.toggle() }
                    HeaderPill(timeChip) { showingTimes.toggle() }
                    if typesOneLine, read?.hasPassed == true, !timeByHand {
                        Label("Already passed", systemImage: "exclamationmark.triangle").font(Typeface.caption)
                    }
                }
                if showingTimes {
                    EventTimeFields(allDay: byHand(\.isAllDay), start: byHand(\.start), end: byHand(\.end)) {
                        if appointment != nil { confirmedTime = true }
                    }
                }
                if appointment?.needsTimeConfirmation == true, !confirmedTime {
                    HeaderPill("Use these times") { confirmedTime = true }
                }
            }
            .padding(.vertical, Space.s2)
        }
        .environment(\.timeZone, appointment == nil ? editorTimeZone : model.display.timeZone)
    }

    /// A time field's binding: using it takes the time over from the line.
    private func byHand<Value: Equatable>(_ field: WritableKeyPath<EventDraft, Value>) -> Binding<Value> {
        Binding(get: { draft[keyPath: field] }, set: {
            guard draft[keyPath: field] != $0 else { return }
            timeByHand = true
            draft[keyPath: field] = $0
        })
    }

    private var dayChip: String {
        let style = Date.FormatStyle().weekday(.wide).month(.abbreviated).day()
        let first = model.written(draft.start, style)
        return model.display.isDate(draft.start, inSameDayAs: draft.end) ? first : "\(first) to \(model.written(draft.end, style))"
    }

    private var timeChip: String {
        if draft.isAllDay { return "All day" }
        let style = Date.FormatStyle(date: .omitted, time: .shortened)
        return "\(model.written(draft.start, style)) to \(model.written(draft.end, style))"
    }

    private var rows: some View {
        GlassGroup {
            // A row like the others, not a field set into the card.
            HStack(spacing: Space.s3) {
                Image(systemName: "mappin")
                    .foregroundStyle(Theme.current.clay.color)
                    .frame(width: Space.s5)
                    .fixedIcon()
                    .accessibilityHidden(true)
                // Drawn like the rows under it: the pale field prompt made the row look switched off.
                TextField("Place", text: $draft.location, prompt: Text("Place").foregroundStyle(Theme.current.textPrimary.color))
                    .textFieldStyle(.plain)
            }
            .frame(minHeight: Metric.headerButton)
            if occurrence == nil, google == nil, draft.inviteUID == nil, model.invitationMailer != nil {
                if target == nil {
                    row("Guests", guestLine, "person.2", Theme.current.plum) { addingGuests = true }
                } else if !draft.guests.isEmpty {
                    Text("Guests aren’t added to a Google event from here.")
                }
            }
            if !isGoogle, calendarCalls != nil || draft.callRoomID != nil {
                row("Call in this chat", draft.callRoomID == nil ? "" : callName ?? "Linked", "phone", Theme.current.pine) { choosingCallChat = true }
                    .task(id: draft.callRoomID) {
                        callName = nil
                        if let room = draft.callRoomID { callName = await calendarCalls?.check(room).person }
                    }
            }
            if target == nil {
                row("Alert", alertLine, "bell", Theme.current.gold) { showingAlerts.toggle() }
            }
            if shows(.calendar) { valued { calendarField } }
            if shows(.repeats) { valued { repeatFields } }
            if shows(.notes) { valued { notesField } }
            if shows(.attach) { valued { attachFields } }
        }
        .sheet(isPresented: $choosingRepeat) {
            RepeatElseSheet(draft: $draft, weekday: startWeekday) { choosingRepeat = false }
        }
    }

    private enum Field { case calendar, repeats, notes, attach }

    /// What the draft opened with stays on the page even if cleared, so nothing jumps while editing.
    private static func filled(_ draft: EventDraft) -> [Field] {
        [draft.frequency != nil ? Field.repeats : nil, draft.notes.isEmpty ? nil : .notes, draft.attachments.isEmpty ? nil : .attach]
            .compactMap(\.self)
    }

    private func shows(_ field: Field) -> Bool {
        switch field {
        case .calendar: target != nil || onPage.contains(field)
        case .repeats: google == nil && (draft.frequency != nil || onPage.contains(field))
        case .notes: !draft.notes.isEmpty || onPage.contains(field)
        case .attach: !draft.attachments.isEmpty || onPage.contains(field)
        }
    }

    private func valued<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.s3, content: content)
            .labelStyle(RowLabel())
            .padding(.vertical, Space.s2)
    }

    private var startWeekday: Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = occurrence.flatMap { draft.isAllDay ? nil : $0.event.ownCalendar.timeZone } ?? model.display.timeZone
        return calendar.component(.weekday, from: draft.start)
    }

    private var guestLine: String {
        switch draft.guests.count {
        case 0: ""
        case 1: draft.guests[0].name.isEmpty ? draft.guests[0].address : draft.guests[0].name
        default: "\(draft.guests.count)"
        }
    }

    private var alertLine: String {
        draft.alerts.isEmpty ? "None" : draft.alerts.map { AlertOffset.name($0, allDay: draft.isAllDay) }.joined(separator: ", ")
    }

    private func row(_ name: String, _ value: String, _ icon: String, _ tint: ColorToken, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SettingsRow(name, value: value, systemImage: icon, iconColor: tint.color, hasChevron: false)
        }
        .buttonStyle(.plain)
    }

    /// What's rarely changed: the calendar, repeating, notes and attachments.
    private var more: some View {
        GlassGroup {
            Button { showingMore.toggle() } label: {
                SettingsRow("More", systemImage: showingMore ? "chevron.down" : "chevron.right", hasChevron: false)
            }
            .buttonStyle(.plain)
            if showingMore {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if !shows(.calendar) { calendarField }
                    if !shows(.repeats) { repeatFields }
                    if !shows(.notes) { notesField }
                    if !shows(.attach) { attachFields }
                    if typesOneLine, !line.isEmpty {
                        Button("Clear", systemImage: "xmark") { clear() }
                    }
                }
                .labelStyle(RowLabel())
                .padding(.vertical, Space.s2)
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
    }

    /// Puts back a new event that was closed without being saved.
    private func begin() {
        guard !began else { return }
        began = true
        #if DEBUG
        if model.debugRoute == "m-repeat" { showingMore = true }
        #endif
        guard typesOneLine else { return }
        typingTitle = true
        guard let kept = model.keptNewEvent else { return }
        var restored = kept.draft
        if !kept.timeByHand {
            restored.start = base.start
            restored.end = base.end
            restored.isAllDay = base.isAllDay
        }
        draft = restored
        timeByHand = kept.timeByHand
        line = kept.line
    }

    private func readLine() {
        guard typesOneLine else { return }
        let found = EventLine(line, now: model.currentDate, calendar: model.display, locale: locale)
        read = found
        // Open time fields would move the end again when the line moves the start.
        if !timeByHand, found.readSomething { showingTimes = false }
        draft.title = found.title
        guard !timeByHand else { return }
        draft = found.applied(to: draft, base: base, now: model.currentDate, calendar: model.display)
        readGuest(from: found.title)
    }

    /// Who the line says it is with, when exactly one contact answers to that name. Naming a guest sends
    /// nothing: an invitation still waits for its own tap.
    private func readGuest(from title: String) {
        guard occurrence == nil, google == nil, target == nil, draft.inviteUID == nil, model.invitationMailer != nil else { return }
        let name = EventLine.companion(in: title)
        let match = name.flatMap { name in
            let people = model.guestSuggestions(name).filter { EventLine.answers($0, to: name) }
            return people.count == 1 ? people[0] : nil
        }
        let address = match?.emails.first.flatMap { EventGuest.isAddress($0) ? $0 : nil }
        guard address != guestFromLine else { return }
        // Only the guest the line itself added is taken back; one picked by hand stays.
        if let before = guestFromLine { draft.guests.removeAll { $0.address == before } }
        guestFromLine = nil
        if let match, let address, !draft.guests.contains(where: { $0.address == address }),
           draft.guests.count < EventGuest.maxPerEvent {
            draft.guests.append(EventGuest(address: address, name: match.shownName))
            guestFromLine = address
        }
    }

    private func keep() {
        guard typesOneLine, !saved else { return }
        let typed = !line.isEmpty || !draft.location.isEmpty || !draft.notes.isEmpty || !draft.guests.isEmpty || !draft.attachments.isEmpty
        model.keptNewEvent = typed ? KeptNewEvent(line: line, draft: draft, timeByHand: timeByHand) : nil
    }

    private func clear() {
        model.keptNewEvent = nil
        draft = base
        timeByHand = false
        line = ""
    }

    private func appointmentBacklink(_ source: AppointmentSource) -> some View {
        GlassGroup {
            Label {
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("From Messages · \(source.title)")
                    if appointment?.isSharedEvent != true {
                        Text("Chat text isn’t copied.").font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
                    }
                }
            } icon: {
                Image(systemName: "bubble.left")
            }
            .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
        }
    }

    private var noticeShown: Binding<Bool> {
        Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })
    }

    @ViewBuilder private var calendarField: some View {
                    if appointment != nil {
                        LabeledContent("Calendar", value: "Totality").frame(minHeight: Metric.headerButton)
                        caption("Kept in Totality, encrypted with your key.")
                    } else if occurrence == nil, google == nil, !model.googleTargets.isEmpty {
                        PickerRow("Calendar", selection: $target) {
                            Text("Totality").tag(GoogleTarget?.none)
                            ForEach(model.googleTargets) { target in
                                Text("\(target.title) (\(target.account))").tag(Optional(target))
                            }
                        }
                        .onChange(of: target) { old, new in
                            // Moving to Google: mentions become plain words before anything is sent there.
                            // Moving back before saving puts the links back, if the words weren't changed.
                            if old == nil, new != nil {
                                notesBeforeGoogle = draft.notes
                                draft.notes = MentionText.unlinked(draft.notes)
                            } else if new == nil, let before = notesBeforeGoogle {
                                if draft.notes == MentionText.unlinked(before) { draft.notes = before }
                                notesBeforeGoogle = nil
                            }
                        }
                        if !isGoogle { caption("Kept in Totality, encrypted with your key.") }
                    }
    }

    private enum RepeatChoice: Hashable {
        case every(RepeatRule.Frequency?), current, other
    }

    private var repeatChoice: Binding<RepeatChoice> {
        Binding(
            get: { draft.frequency != nil && !draft.spacing.isPlain ? .current : .every(draft.frequency) },
            set: { choice in
                switch choice {
                case .every(let frequency):
                    draft.frequency = frequency
                    draft.spacing = RepeatSpacing()
                case .current: break
                case .other: choosingRepeat = true
                }
            }
        )
    }

    @ViewBuilder private var repeatFields: some View {
        if google == nil {
            PickerRow("Repeat", selection: repeatChoice) {
                Text("Never").tag(RepeatChoice.every(nil))
                ForEach(RepeatRule.Frequency.allCases, id: \.self) { Text($0.name).tag(RepeatChoice.every($0)) }
                if let frequency = draft.frequency, !draft.spacing.isPlain {
                    Text(RepeatRule(frequency: frequency, spacing: draft.spacing).words).tag(RepeatChoice.current)
                }
                Text("Something else").tag(RepeatChoice.other)
            }
            if draft.frequency != nil {
                Toggle("Ends", isOn: repeatEnds)
                if let until = draft.until {
                    DateTimeField("Last day", selection: Binding(get: { until }, set: { draft.until = $0 }), displayedComponents: [.date])
                }
            }
        }
    }

    @ViewBuilder private var notesField: some View {
                    if showingNotes || !draft.notes.isEmpty {
                        if google == nil && target == nil {
                            MentionEditor(text: $draft.notes, active: true) { notes in
                                TextField("Notes", text: notes, prompt: .prompt("Notes"), axis: .vertical)
                                    .lineLimit(3...8)
                                    .raisedField(.block)
                            }
                        } else {
                            // Google's events get plain words, never Totality's link codes.
                            TextField("Notes", text: $draft.notes, prompt: .prompt("Notes"), axis: .vertical)
                                .lineLimit(3...8)
                                .raisedField(.block)
                        }
                    } else {
                        Button("Add notes", systemImage: "text.alignleft") { showingNotes = true }
                    }
    }

    @ViewBuilder private var attachFields: some View {
                    ForEach(draft.attachments, id: \.id) { ref in
                        HStack(spacing: Space.s2) {
                            Text(ref.preview.title).lineLimit(1)
                            Spacer()
                            Button("Remove", systemImage: "xmark") { draft.attachments.removeAll { $0.id == ref.id } }
                                .labelStyle(.iconOnly)
                                .buttonStyle(TextPress())
                        }
                    }
                    if !isGoogle {
                        Button(.reader) { attaching = true }
                    }
    }

    private var repeatEnds: Binding<Bool> {
        Binding(
            get: { draft.until != nil },
            set: { draft.until = $0 ? draft.start : nil }
        )
    }

    private var isGoogle: Bool { google != nil || target != nil }

    private func save() {
        if let google {
            if google.repeats { choosingGoogleScope = true } else { askGoogle(.thisOccurrence) }
            return
        }
        if let target {
            pending = model.googleChange(draft, to: target)
            return
        }
        if occurrence?.event.repeatRule != nil {
            choosingScope = true
        } else {
            finish(.allOccurrences)
        }
    }

    /// Shows the confirm sheet. Nothing is sent from here.
    private func askGoogle(_ scope: EditScope) {
        guard let google else { return }
        // After Google said the event changed, the newer version is the one to save over.
        let key = model.latest(google)
        guard var change = model.googleChange(draft, editing: key, scope: scope) else { return }
        guard scope == .thisAndLater else {
            pending = change
            return
        }
        guard !countingLater else { return }
        countingLater = true
        Task {
            change.reverting = await model.changedLater(key)
            countingLater = false
            if change.reverting > 0 { reverting = change } else { pending = change }
        }
    }

    private func finish(_ scope: EditScope) {
        if appointment != nil {
            guard !savingAppointment, !model.connectionsClosed else { return }
            savingAppointment = true
        }
        Task {
            defer { savingAppointment = false }
            let ok = if let occurrence {
                await model.update(occurrence, with: draft, scope: scope)
            } else {
                await model.create(draft)
            }
            if ok {
                saved = true
                if typesOneLine { model.keptNewEvent = nil }
                onDone()
            }
        }
    }
}

private struct AttachmentPicker: View {
    let model: CalendarModel
    let chosen: [ContentRef]
    let onPick: (ContentRef) -> Void
    let onCancel: () -> Void
    @State private var available: [ContentRef]?
    @State private var lookup: Task<Void, Never>?
    @State private var problem: String?

    var body: some View {
        let theme = Theme.current
        Group {
            if let available {
                let options = available.filter { option in !chosen.contains { $0.id == option.id } }
                if options.isEmpty {
                    CalendarMessage(systemImage: "book", title: "Nothing to attach")
                } else {
                    List(Array(options.enumerated()), id: \.element.id) { index, ref in
                        Button {
                            pick(ref)
                        } label: {
                            Label(ref.preview.title, systemImage: ref.kind == .note ? "note.text" : "doc")
                                .foregroundStyle(theme.textPrimary.color)
                        }
                        .glassGroupRow(GlassGroupPosition(index: index, count: options.count))
                        .disabled(lookup != nil)
                    }
                    .contentMargins(.top, Space.s4, for: .scrollContent)
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Backdrop())
        .sheetHeader("Attach", close: "Cancel", onClose: onCancel)
        .task { available = await model.attachableContent() }
        .onDisappear { lookup?.cancel() }
        .alert("Attach", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .fullSheet()
    }

    private func pick(_ ref: ContentRef) {
        guard lookup == nil else { return }
        lookup = Task {
            defer { lookup = nil }
            let state = await model.attachmentState(ref)
            guard !Task.isCancelled else { return }
            switch state {
            case .available(let current): onPick(current)
            case .unavailable: problem = "\(ref.preview.title) couldn’t open. Unlock and try again."
            case .missing, .unsupported:
                available?.removeAll { $0.id == ref.id }
                problem = "\(ref.preview.title) is no longer here."
            }
        }
    }
}

/// Exactly what goes to Google, and the one press that sends it (issue 88, decision 2). Cancelling sends
/// nothing, and a problem leaves the editor and what was typed as they were.
struct GoogleConfirmSheet: View {
    let model: CalendarModel
    let change: GoogleChange
    let onSent: () -> Void
    let onCancel: () -> Void
    @State private var problem: String?

    private var heading: String {
        switch change.action {
        case .create: "Add to Google Calendar?"
        case .update(_, .allOccurrences): "Change every occurrence in Google Calendar?"
        case .update: "Change this event in Google Calendar?"
        }
    }

    private var when: String {
        let body = change.body
        if body.isAllDay {
            let style = Date.FormatStyle(date: .complete, time: .omitted, timeZone: .gmt)
            let first = body.start.formatted(style), last = body.end.formatted(style)
            return first == last ? "\(first), all day" : "\(first) to \(last), all day"
        }
        return "\(body.start.formatted(date: .complete, time: .shortened)) to \(body.end.formatted(date: .omitted, time: .shortened))"
    }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: 0) {
            ModuleHeader("Google Calendar", backTitle: "Cancel", onBack: onCancel) {
                if model.isSendingToGoogle {
                    ProgressView()
                } else {
                    HeaderPill("Save to Google", isProminent: true, action: send)
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    VStack(alignment: .leading, spacing: Space.s2) {
                        GlassGroup {
                            VStack(alignment: .leading, spacing: Space.s3) {
                                Text(heading).font(Typeface.title)
                                LabeledContent("Account", value: change.account)
                                LabeledContent("Calendar", value: change.calendarTitle)
                                LabeledContent("Title", value: change.body.title.isEmpty ? "Untitled event" : change.body.title)
                                LabeledContent("When", value: when)
                                if case .create = change.action {
                                    LabeledContent("Repeats", value: change.body.repeatRule?.words ?? "No")
                                }
                                if !change.body.location.isEmpty { LabeledContent("Location", value: change.body.location) }
                                if !change.body.notes.isEmpty { LabeledContent("Notes", value: change.body.notes) }
                            }
                            .padding(.vertical, Space.s2)
                        }
                        VStack(alignment: .leading, spacing: Space.s2) {
                            Text(GoogleCalendarWording.savedToGoogle)
                            if change.hasGuests { Text(GoogleCalendarWording.guestsUntouched) }
                        }
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    }
                    if let problem {
                        GlassGroup {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(theme.danger.color)
                        }
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .padding(Space.s4)
            }
            .topScrollFade()
        }
        .background(Backdrop())
        .tint(Theme.current.accent.color)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .interactiveDismissDisabled(model.isSendingToGoogle)
    }

    private func send() {
        Task {
            if let found = await model.send(change) {
                problem = GoogleCalendarWording.notSaved(found)
            } else {
                onSent()
            }
        }
    }
}
