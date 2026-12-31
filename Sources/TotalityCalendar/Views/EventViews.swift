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
    @State private var confirmingGoogleDelete = false
    @State private var googleProblem: String?
    @State private var alarmDraft: AlarmDraft?
    @State private var alarmSet: String?
    @State private var taskDraft: TaskDraft?
    @State private var connectionNotice: String?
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
                    if !entry.location.isEmpty {
                        GlassGroup {
                            Label(entry.location, systemImage: "mappin.and.ellipse")
                                .padding(.vertical, Space.s2)
                        }
                    }
                    if let roomID = occurrence?.event.callRoomID { EventCallCard(occurrenceID: entry.id, roomID: roomID) }
                    details
                    if let source = occurrence?.event.appointmentSource {
                        GlassGroup {
                            Button("From Messages · \(source.title)", systemImage: "bubble.left") {
                                if calendarHandoffs.openAppointmentSource?(source) != true {
                                    connectionNotice = "This chat isn’t available."
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, Space.s2)
                        }
                    }
                    notesCard
                    if let occurrence, !occurrence.event.attachments.isEmpty {
                        textCard("Attachments") {
                            ForEach(occurrence.event.attachments, id: \.id) { ref in
                                AttachmentRow(ref: ref, model: model, onOpen: onOpen)
                            }
                        }
                    }
                    actions
                    if chatSharePresenter != nil, calendarName != nil {
                        HeaderPill("Send in a chat", systemImage: "bubble.left", expands: true) {
                            chatShare = entry.messageShare(date: dateLine, time: timeLine, zone: model.display.timeZone)
                        }
                    }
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
        .confirmationDialog(
            "Delete \u{201C}\(entry.title)\u{201D} from Google Calendar?", isPresented: $confirmingGoogleDelete, titleVisibility: .visible
        ) {
            if let google {
                if google.repeats {
                    Button("This event", role: .destructive) { deleteGoogle(google, .thisOccurrence) }
                    Button("This and later", role: .destructive) { deleteGoogle(google, .thisAndLater) }
                    Button("All", role: .destructive) { deleteGoogle(google, .allOccurrences) }
                } else {
                    Button("Delete", role: .destructive) { deleteGoogle(google, .thisOccurrence) }
                }
            }
        } message: {
            Text(GoogleCalendarWording.deleteDetail)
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
        .confirmationDialog("Delete this event?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            if let occurrence {
                if occurrence.event.repeatRule != nil {
                    Button("This event", role: .destructive) { delete(occurrence, .thisOccurrence) }
                    Button("This and later", role: .destructive) { delete(occurrence, .thisAndLater) }
                    Button("All", role: .destructive) { delete(occurrence, .allOccurrences) }
                    if !CalendarModel.invitedGuests(occurrence.event).isEmpty {
                        Button("This event, and tell guests", role: .destructive) { deleteAndTell(occurrence, .thisOccurrence) }
                        Button("This and later, and tell guests", role: .destructive) { deleteAndTell(occurrence, .thisAndLater) }
                        Button("All, and tell guests", role: .destructive) { deleteAndTell(occurrence, .allOccurrences) }
                    }
                } else if CalendarModel.invitedGuests(occurrence.event).isEmpty {
                    Button("Delete", role: .destructive) { delete(occurrence, .allOccurrences) }
                } else {
                    Button("Delete and tell guests", role: .destructive) { deleteAndTell(occurrence, .allOccurrences) }
                    Button("Delete", role: .destructive) { delete(occurrence, .allOccurrences) }
                }
            }
        }
    }

    private var header: some View {
        let canSetAlarm = alarmOffer != nil
        return HStack(spacing: Space.s2) {
            HeaderButton("Back", systemImage: "chevron.left") { dismiss() }
            Spacer(minLength: 0)
            if (askTotality != nil && entry.isAvailableToAsk) || canSetAlarm || (calendarName != nil && (model.taskMaker != nil || calendarHandoffs.composeEventEmail != nil)) {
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
                }
            }
        }
    }

    private var summary: some View {
        let time = timeLine
        return VStack(alignment: .leading, spacing: Space.s3) {
            if let calendarName {
                GlassChip(calendarName)
            }
            ScreenTitle(entry.title)
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(dateLine)
                    .font(Typeface.body)
                if entry.isAllDay {
                    timeText(time)
                } else {
                    SwiftUI.TimelineView(.everyMinute) { context in
                        let countdown = EventTiming.countdown(to: entry.start, from: context.date)
                        timeText(countdown.map { "\(time) · \($0)" } ?? time)
                    }
                }
            }
        }
    }

    private func timeText(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(Theme.current.textSecondary.color)
    }

    @ViewBuilder private var details: some View {
        if calendarName != nil || alarmSet != nil {
            GlassGroup {
                if let occurrence, occurrence.event.inviteUID == nil, model.invitationMailer != nil {
                    let count = occurrence.event.guests?.count ?? 0
                    Button { invitingGuests = true } label: {
                        SettingsRow("Guests", value: count == 0 ? "None" : "\(count)", hasChevron: true)
                    }
                    .buttonStyle(.plain)
                }
                if occurrence != nil || google != nil {
                    let alerts = alertNames
                    detailRow("Alerts", alerts.isEmpty ? (google == nil ? "None" : "None set here") : alerts.joined(separator: ", "))
                }
                if let occurrence {
                    detailRow("Repeat", occurrence.event.repeatRule?.description(in: model.display) ?? "Never")
                    detailRow("Calendar", "Totality · encrypted")
                } else if case .device(let event) = entry.source {
                    deviceDetails(event)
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

    private func detailRow(_ label: String, _ value: String) -> some View {
        SettingsRow(label, value: value, hasChevron: false)
    }

    @ViewBuilder private func deviceDetails(_ event: DeviceEvent) -> some View {
        switch event.origin {
        case .device:
            detailRow("Calendar", "Read-only here. Totality doesn't encrypt this event.")
        case .google(let account, let link):
            if let google {
                detailRow("Repeat", google.repeats ? "Repeats in Google Calendar" : "Never")
            }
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

    @ViewBuilder private var actions: some View {
        if occurrence != nil || google?.canEdit == true {
            HStack(spacing: Space.s2) {
                HeaderPill("Edit", isProminent: true, expands: true) {
                    if occurrence != nil { editing = true } else { editingGoogle = true }
                }
                HeaderPill("Delete…", expands: true) {
                    if occurrence != nil { confirmingDelete = true } else { confirmingGoogleDelete = true }
                }
                .disabled(occurrence == nil && model.isSendingToGoogle)
            }
        }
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
                    Label(current.preview.title, systemImage: current.kind == .note ? "note.text" : "doc")
                        .foregroundStyle(theme.accent.color)
                }
                .buttonStyle(TextPress())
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

extension RepeatRule {
    func description(in display: Calendar) -> String {
        guard let until else { return frequency.name }
        return "\(frequency.name) until \(until.start(in: display).formatted(date: .abbreviated, time: .omitted))"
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
    @State private var attaching = false
    @State private var showingNotes = false
    /// The notes, with their mention links, from before a new event was moved to Google.
    @State private var notesBeforeGoogle: String?
    @State private var choosingCallChat = false
    @State private var addingGuests = false
    @State private var confirmedTime = false
    @State private var savingAppointment = false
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
    }

    var body: some View {
        let theme = Theme.current
        return VStack(spacing: 0) {
            ModuleHeader(occurrence == nil && google == nil ? "New event" : "Edit event", backTitle: "Cancel", isBackDisabled: savingAppointment, onBack: onCancel) {
                if savingAppointment {
                    ProgressView("Saving event…").labelsHidden()
                } else {
                    HeaderPill("Save", isProminent: true, action: save)
                        .disabled(appointment?.needsTimeConfirmation == true && !confirmedTime)
                }
            }
            .padding(.horizontal, Space.s4)
            .padding(.top, Space.s2)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if appointment != nil {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            GlassGroup {
                                LabeledContent("Calendar", value: "Totality").frame(minHeight: Metric.headerButton)
                            }
                            Text("Kept in Totality, encrypted with your key.")
                                .font(Typeface.caption)
                                .foregroundStyle(Theme.current.textSecondary.color)
                        }
                    } else if occurrence == nil, google == nil, !model.googleTargets.isEmpty {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            GlassGroup {
                                VStack(alignment: .leading, spacing: Space.s3) {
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
                                }
                            }
                            Text(isGoogle ? GoogleCalendarWording.savedToGoogle : "Kept in Totality, encrypted with your key.")
                                .font(Typeface.caption)
                                .foregroundStyle(Theme.current.textSecondary.color)
                        }
                    }
                    if let google {
                        VStack(alignment: .leading, spacing: Space.s2) {
                            GlassGroup {
                                Label("\(google.calendarTitle) (\(google.account))", systemImage: "calendar")
                                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                            }
                            Text(GoogleCalendarWording.savedToGoogle)
                                .font(Typeface.caption)
                                .foregroundStyle(Theme.current.textSecondary.color)
                        }
                    }
                    GlassGroup {
                        VStack(alignment: .leading, spacing: Space.s3) {
                            TextField("Title", text: $draft.title, prompt: .prompt("Title"))
                                .font(Typeface.title)
                                .focused($typingTitle)
                                .raisedField()
                            TextField("Location", text: $draft.location, prompt: .prompt("Location"))
                                .raisedField()
                        }
                        .padding(.vertical, Space.s2)
                    }
                    VStack(alignment: .leading, spacing: Space.s2) {
                        GlassGroup {
                            VStack(alignment: .leading, spacing: Space.s3) {
                                EventTimeFields(allDay: $draft.isAllDay, start: $draft.start, end: $draft.end) {
                                    if appointment != nil { confirmedTime = true }
                                }
                                if appointment?.needsTimeConfirmation == true, !confirmedTime {
                                    HeaderPill("Use these times") { confirmedTime = true }
                                }
                            }
                            .padding(.vertical, Space.s2)
                        }
                        if let appointment, !appointment.timeNote.isEmpty {
                            Text(appointment.timeNote)
                                .font(Typeface.caption)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .environment(\.timeZone, appointment == nil ? editorTimeZone : model.display.timeZone)
                    if google != nil {
                        if google?.repeats == true {
                            GlassGroup {
                                Text(GoogleCalendarWording.repeatStaysGoogle)
                                    .font(Typeface.callout)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                    } else {
                        GlassGroup {
                            VStack(alignment: .leading, spacing: Space.s3) {
                                PickerRow("Repeat", selection: $draft.frequency) {
                                    Text("Never").tag(RepeatRule.Frequency?.none)
                                    ForEach(RepeatRule.Frequency.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
                                }
                                if draft.frequency != nil {
                                    Toggle("Ends", isOn: repeatEnds)
                                    if let until = draft.until {
                                        DateTimeField("Last day", selection: Binding(get: { until }, set: { draft.until = $0 }), displayedComponents: [.date])
                                    }
                                }
                            }
                        }
                    }
                    if let source = draft.appointmentSource { appointmentBacklink(source) }
                    if target == nil {
                        AlertsSection(
                            alerts: $draft.alerts, isAllDay: draft.isAllDay, start: draft.start, display: model.display,
                            allDayMinute: model.alertDefaults().allDayMinute,
                            footer: google != nil
                                ? "Google keeps its own alerts. Ones you set here are encrypted, sync across your Totality devices, and aren't sent to Google."
                                : ReminderPlanner.alertPrivacy
                        )
                    }
                    GlassGroup {
                        VStack(alignment: .leading, spacing: Space.s3) {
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
                            ForEach(draft.attachments, id: \.id) { ref in
                                HStack(spacing: Space.s2) {
                                    Text(ref.preview.title).lineLimit(1)
                                    Spacer()
                                    Button("Remove", systemImage: "xmark") { draft.attachments.removeAll { $0.id == ref.id } }
                                        .labelStyle(.iconOnly)
                                        .buttonStyle(TextPress())
                                }
                            }
                            if occurrence == nil, google == nil, draft.inviteUID == nil, model.invitationMailer != nil {
                                if target == nil {
                                    Button(draft.guests.isEmpty ? "Add guests" : "Guests: \(draft.guests.count)",
                                           systemImage: "person.badge.plus") { addingGuests = true }
                                } else if !draft.guests.isEmpty {
                                    Text("Guests aren’t added to a Google event from here.")
                                }
                            }
                            if !isGoogle {
                                Button(.reader) { attaching = true }
                                if calendarCalls != nil || draft.callRoomID != nil {
                                    Button(draft.callRoomID == nil ? "Link a 1:1 chat" : "Change linked 1:1 chat", systemImage: "phone") {
                                        choosingCallChat = true
                                    }
                                }
                            }
                        }
                        .labelStyle(RowLabel())
                        .padding(.vertical, Space.s2)
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(Theme.current.textPrimary.color)
                .pickerStyle(.menu)
                .padding(Space.s4)
            }
            .topScrollFade()
        }
        .background(Backdrop())
        .tint(Theme.current.accent.color)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task { typingTitle = occurrence == nil && appointment == nil }
        .onChange(of: draft.isAllDay) { _, allDay in
            // A new event's alerts follow the kind of event, as long as they're still the starting ones.
            if occurrence == nil, google == nil { draft.alerts = model.alertsAfterSwitching(draft.alerts, toAllDay: allDay) }
        }
        .interactiveDismissDisabled(savingAppointment)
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
            let saved = if let occurrence {
                await model.update(occurrence, with: draft, scope: scope)
            } else {
                await model.create(draft)
            }
            if saved { onDone() }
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
                                    LabeledContent("Repeats", value: change.body.repeatRule.map { $0.frequency.name } ?? "No")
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
