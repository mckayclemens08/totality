import SwiftUI
import TotalityCore
import TotalityUI

/// The Agents tab: free/busy searches this person started, requests waiting for their answer, and what Ask may
/// share from this phone.
struct GroupAgentsView: View {
    let model: GroupsModel
    let group: Group
    @State private var sheet: Sheet?
    @State private var problem: String?
    @State private var busyJob: UUID?

    enum Sheet: Identifiable {
        case newJob(AgentDraft?), job(UUID), permissions, activity, newUpdate, update(UUID), reply(UpdateJob), ask
        var id: String {
            switch self {
            case .newJob: "new"
            case .job(let id): id.uuidString
            case .newUpdate: "new-update"
            case .ask: "ask"
            case .update(let id): "update-" + id.uuidString
            case .reply(let job): "reply-" + job.id.uuidString
            case .permissions: "permissions"
            case .activity: "activity"
            }
        }
    }

    var body: some View {
        let theme = Theme.current
        let requests = model.agentRequests(in: group)
        let jobs = model.agentJobs(in: group)
        let updateRequests = model.updateRequests(in: group)
        let updates = model.updateJobs(in: group)
        VStack(alignment: .leading, spacing: Space.s4) {
            if let problem { StateBanner(problem, systemImage: "exclamationmark.circle").onTapGesture { self.problem = nil } }
            if !requests.isEmpty || !updateRequests.isEmpty {
                SectionLabel("Requests for you")
                ForEach(updateRequests) { job in
                    UpdateRequestCard(job: job, isBusy: busyJob == job.id, onReview: { sheet = .reply(job) }) {
                        Task { await decline(job) }
                    }
                }
                ForEach(requests) { job in
                    AgentRequestCard(job: job, group: group, isBusy: busyJob == job.id) { answer in
                        Task { await respond(job, answer) }
                    }
                }
            }
            SideBySide(alignment: .center, spacing: Space.s2) {
                SectionLabel("Jobs")
                if model.askOn.contains(group.room) {
                    PillMenu("New job", systemImage: "plus") {
                        Button("Find a time") { sheet = .newJob(nil) }
                        Button("Ask for an update") { sheet = .newUpdate }
                    }
                }
            }
            if jobs.isEmpty && updates.isEmpty {
                Text("No jobs yet")
                    .font(Typeface.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .itemCard()
            } else {
                ForEach(updates) { job in
                    Button { sheet = .update(job.id) } label: { updateRow(job) }
                        .buttonStyle(SoftPress())
                }
                ForEach(jobs) { job in
                    Button { sheet = .job(job.id) } label: { jobRow(job) }
                        .buttonStyle(SoftPress())
                }
            }
            if !model.askOn.contains(group.room) {
                HeaderPill("Use Ask in this group", expands: true) {
                    Task { await model.setAskOn(true, in: group) }
                }
            }
            if model.askOn.contains(group.room) {
                Button { sheet = .ask } label: {
                    navRow("Ask with sources", detail: "Your question stays on this phone")
                }
                .buttonStyle(SoftPress())
            }
            Button { sheet = .permissions } label: {
                navRow("My permissions", detail: model.grant(for: group) == nil ? "Nothing shared" : "Free/busy · Always share")
            }
            .buttonStyle(SoftPress())
            Button { sheet = .activity } label: {
                navRow("Ask activity", detail: model.agentActivity.first.map { $0.summary } ?? "No activity yet")
            }
            .buttonStyle(SoftPress())
        }
        .task(id: model.privateMessageRevision) { await model.reloadAgents(in: group) }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newJob(let draft):
                NewAgentJobSheet(model: model, group: group, draft: draft) { self.sheet = nil }
            case .job(let id):
                AgentJobSheet(model: model, group: group, id: id, onEdit: { draft in
                    self.sheet = nil
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        self.sheet = .newJob(draft)
                    }
                }, onClose: { self.sheet = nil })
            case .permissions:
                AgentPermissionsSheet(model: model) { self.sheet = nil }
            case .activity:
                AgentActivitySheet(model: model) { self.sheet = nil }
            case .newUpdate:
                NewUpdateSheet(model: model, group: group) { self.sheet = nil }
            case .update(let id):
                UpdateJobSheet(model: model, group: group, id: id) { self.sheet = nil }
            case .reply(let job):
                UpdateReplySheet(model: model, group: group, job: job) { self.sheet = nil }
            case .ask:
                GroupAskView(model: model, group: group) { self.sheet = nil }
            }
        }
    }

    private func respond(_ job: AgentJob, _ answer: GroupsModel.AgentAnswer) async {
        busyJob = job.id
        defer { busyJob = nil }
        do {
            problem = nil
            try await model.answer(job, with: answer, in: group)
        } catch {
            problem = GroupsModel.describe(error)
        }
    }

    private func decline(_ job: UpdateJob) async {
        busyJob = job.id
        defer { busyJob = nil }
        do {
            problem = nil
            try await model.decline(job, in: group)
        } catch {
            problem = GroupsModel.describe(error)
        }
    }

    private func updateRow(_ job: UpdateJob) -> some View {
        let theme = Theme.current
        let answered = job.to.filter { job.hasAnswered($0) }.count
        return HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(job.question).font(Typeface.headline).foregroundStyle(theme.textPrimary.color).lineLimit(2)
                Text("Update").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
            Text("\(answered) of \(job.to.count)")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textTertiary.color)
        }
        .itemCard()
    }

    private func jobRow(_ job: AgentJob) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(job.title).font(Typeface.headline).foregroundStyle(theme.textPrimary.color)
                Text(AgentText.window(job.window)).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                Text(AgentText.status(job, model: model)).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textTertiary.color)
        }
        .itemCard()
    }

    private func navRow(_ title: String, detail: String) -> some View {
        let theme = Theme.current
        return HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text(title).font(Typeface.callout).foregroundStyle(theme.textPrimary.color)
                Text(detail).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(Typeface.caption).foregroundStyle(theme.textTertiary.color)
        }
        .itemCard()
    }
}

/// What a new job starts with when the asker edits one that stalled.
struct AgentDraft: Equatable {
    var title: String
    var people: Set<String>
    var day: Date
    var from: Date
    var to: Date
    var minutes: Int
    /// The stalled search this edits; it stops only once the new one is sent.
    var replacing: UUID?
}

enum AgentText {
    static func window(_ window: DateInterval) -> String {
        let day = window.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return "\(day) · \(slot(window))"
    }

    /// The hours, then the short name of the zone they're in, such as "1:00 – 5:00 PM MST".
    static func slot(_ slot: DateInterval) -> String {
        [hours(slot), TimeZone.current.abbreviation(for: slot.start)].compactMap { $0 }.joined(separator: " ")
    }

    static func hours(_ slot: DateInterval) -> String {
        (slot.start..<slot.end).formatted(.interval.hour().minute())
    }

    static func people(_ names: [String]) -> String {
        let handles = names.map { "@\($0)" }
        switch handles.count {
        case 0: return ""
        case 1: return handles[0]
        default: return handles.dropLast().joined(separator: ", ") + " and " + handles.last!
        }
    }

    @MainActor static func status(_ job: AgentJob, model: GroupsModel, now: Date = Date()) -> String {
        if let invited = job.invited { return (job.author == model.ownUsername ? "Invite sent · " : "Invited · ") + invited.formatted(date: .omitted, time: .shortened) }
        if !job.isOpen(at: now) { return "Closed" }
        let waiting = model.waitingOn(job).count
        if waiting > 0 { return "\(model.answeredCount(job)) of \(job.to.count) replies" }
        if !model.declinedIn(job).isEmpty { return "Declined" }
        return model.opening(for: job) == nil ? "No shared time" : "Time found"
    }

    static let freeBusyOnly = "Only free and busy times. No event names, locations, notes or guests."
}

/// A request waiting for this person (mockup screen 6).
struct AgentRequestCard: View {
    let job: AgentJob
    let group: Group
    let isBusy: Bool
    let onAnswer: (GroupsModel.AgentAnswer) -> Void

    var body: some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s3) {
                PersonFace(photo: nil, name: job.author, diameter: Metric.headerButton)
                VStack(alignment: .leading, spacing: Space.s1) {
                    Text("@\(job.author)").font(Typeface.callout.weight(.semibold)).foregroundStyle(theme.textPrimary.color)
                    Text(job.title).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            Text("Share free/busy with \(group.name)?")
                .font(Typeface.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text(AgentText.window(job.window))
                .font(Typeface.callout)
                .foregroundStyle(theme.textPrimary.color)
            Text(AgentText.freeBusyOnly)
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HeaderPill("Allow once", isProminent: true, expands: true) { onAnswer(.once) }
                .disabled(isBusy)
            HeaderPill("Always share free/busy with this group", expands: true) { onAnswer(.always) }
                .disabled(isBusy)
            HeaderPill("Deny", expands: true) { onAnswer(.deny) }
                .disabled(isBusy)
        }
        .itemCard()
    }
}

/// Choose people and time, then approve the request (mockup screens 3–4).
struct NewAgentJobSheet: View {
    let model: GroupsModel
    let group: Group
    let onDone: () -> Void
    @State private var title: String
    @State private var people: Set<String>
    @State private var day: Date
    @State private var from: Date
    @State private var to: Date
    @State private var minutes: Int
    @State private var includeMe = true
    @State private var reviewing = false
    @State private var sending = false
    @State private var problem: String?
    private let replacing: UUID?

    init(model: GroupsModel, group: Group, draft: AgentDraft?, onDone: @escaping () -> Void) {
        self.model = model
        self.group = group
        self.onDone = onDone
        replacing = draft?.replacing
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) ?? Date()
        _title = State(initialValue: draft?.title ?? "")
        _people = State(initialValue: draft?.people ?? [])
        _day = State(initialValue: draft?.day ?? tomorrow)
        _from = State(initialValue: draft?.from ?? calendar.date(bySettingHour: 13, minute: 0, second: 0, of: tomorrow) ?? tomorrow)
        _to = State(initialValue: draft?.to ?? calendar.date(bySettingHour: 17, minute: 0, second: 0, of: tomorrow) ?? tomorrow)
        _minutes = State(initialValue: draft?.minutes ?? 30)
    }

    private var others: [GroupMember] {
        group.members.filter { !$0.isInvited && $0.role >= .member && $0.username != model.ownUsername }
            .sorted { $0.username < $1.username }
    }

    /// The day with the chosen times on it.
    private var window: DateInterval? {
        let calendar = Calendar.current
        func on(_ time: Date) -> Date? {
            let parts = calendar.dateComponents([.hour, .minute], from: time)
            return calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: day)
        }
        guard let start = on(from), let end = on(to), end > start,
              end.timeIntervalSince(start) >= TimeInterval(minutes * 60), start > Date() else { return nil }
        return DateInterval(start: start, end: end)
    }

    private var chosen: [String] { others.map(\.username).filter { people.contains($0) } }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader(reviewing ? "Review request" : "New job", backTitle: reviewing ? "Edit" : "Cancel", onBack: {
                if reviewing { reviewing = false } else { onDone() }
            }) {
                if !reviewing {
                    HeaderPill("Review request", isProminent: true) { reviewing = true }
                        .disabled(window == nil || chosen.isEmpty)
                }
            }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                    if reviewing, let window { review(window) } else { form }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .interactiveDismissDisabled(sending)
    }

    private var form: some View {
        let theme = Theme.current
        return VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("What should Ask do?").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                TextField("", text: $title, prompt: placeholder("Find a time for the launch review"))
                    .font(Typeface.headline)
                    .raisedField()
            }
            .itemCard()
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("Ask for availability").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                if others.isEmpty {
                    Text("No one else is in \(group.name) yet").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                }
                ForEach(others) { member in
                    Toggle(isOn: Binding(get: { people.contains(member.username) }, set: { on in
                        if on { people.insert(member.username) } else { people.remove(member.username) }
                    })) {
                        HStack(spacing: Space.s3) {
                            PersonFace(photo: nil, name: member.username, diameter: Metric.headerButton)
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text("@\(member.username)").font(Typeface.callout)
                                Text("Free/busy only").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                        }
                    }
                    .disabled(!people.contains(member.username) && people.count >= AgentPost.maxPeople)
                }
            }
            .itemCard()
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("When").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                DateTimeField("Day", selection: $day, in: Calendar.current.startOfDay(for: Date())..., displayedComponents: [.date])
                DateTimeField("From", selection: $from, displayedComponents: [.hourAndMinute])
                DateTimeField("To", selection: $to, displayedComponents: [.hourAndMinute])
                FilterPills([15, 30, 60], selection: $minutes) { "\($0) min" }
                Toggle("Include my free/busy", isOn: $includeMe)
            }
            .font(Typeface.body)
            .itemCard()
        }
    }

    private func review(_ window: DateInterval) -> some View {
        let theme = Theme.current
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Find a time" : title
        return VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(name).font(Typeface.headline)
                Text(AgentText.window(window)).font(Typeface.callout)
                Text("\(minutes) minutes").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            .itemCard()
            VStack(alignment: .leading, spacing: Space.s3) {
                Text("Send to \(AgentText.people(chosen))?").font(Typeface.headline)
                Text("When are you free for \(minutes) minutes on \(AgentText.window(window))?")
                    .font(Typeface.callout)
                Text("Their phones can reply with free/busy times only. Everyone in \(group.name) can see the replies.")
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
                if includeMe {
                    Text("Your free/busy for this time goes with it.")
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                HeaderPill(sending ? "Sending…" : "Approve and send", isProminent: true, expands: true) {
                    Task { await send(name, window) }
                }
                .disabled(sending)
                HeaderPill("Edit request", expands: true) { reviewing = false }
                    .disabled(sending)
            }
            .itemCard()
        }
    }

    private func send(_ name: String, _ window: DateInterval) async {
        sending = true
        defer { sending = false }
        do {
            problem = nil
            try await model.startAgentJob(title: name, window: window, minutes: minutes, people: chosen,
                                          includeMe: includeMe, replacing: replacing, in: group)
            onDone()
        } catch {
            problem = GroupsModel.describe(error)
        }
    }
}

/// One search from the asker's side (mockup screens 5, 7 and 13–16).
struct AgentJobSheet: View {
    let model: GroupsModel
    let group: Group
    let id: UUID
    let onEdit: (AgentDraft) -> Void
    let onClose: () -> Void
    @State private var working = false
    @State private var problem: String?
    @State private var confirmingInvite = false
    /// The invitation as the person changed it. Kept while this sheet is open; nothing is sent until approved.
    @State private var edited: AgentInviteDraft?
    @State private var editing: AgentInviteDraft?

    private var job: AgentJob? { model.agentBoards[group.room]?.jobs[id] }

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader(job?.title ?? "Job", backTitle: "Done", onBack: onClose) { EmptyView() }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    if let problem { StateBanner(problem, systemImage: "exclamationmark.circle") }
                    if let job { content(job) } else {
                        Text("This job is no longer here").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .tint(theme.accent.color)
        .background(Backdrop().ignoresSafeArea())
        .interactiveDismissDisabled(working)
        .sheet(item: $editing) { draft in
            AgentInviteDraftSheet(draft: draft) { edited = $0 }
        }
    }

    @ViewBuilder private func content(_ job: AgentJob) -> some View {
        let theme = Theme.current
        VStack(alignment: .leading, spacing: Space.s2) {
            Text(AgentText.window(job.window)).font(Typeface.callout)
            Text("\(job.minutes) minutes").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            Text(AgentText.people([job.author] + job.to)).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
        }
        .itemCard()
        if let slot = job.invitedSlot {
            stateCard(job.author == model.ownUsername ? "Invite sent" : "You’re invited", AgentText.slot(slot))
        } else if !job.isOpen(at: Date()) {
            stateCard("This search closed", "The requested time has started.")
        } else if !model.waitingOn(job).isEmpty {
            let waiting = model.waitingOn(job)
            stateCard("\(model.answeredCount(job)) of \(job.to.count) replies", nil)
            people(job)
            ForEach(waiting, id: \.self) { name in
                HeaderPill("Continue without @\(name)", expands: true) { model.skip(name, in: job) }
            }
            cancelButton(job)
        } else if !model.declinedIn(job).isEmpty {
            let declined = model.declinedIn(job)
            stateCard("\(AgentText.people(declined)) declined", "Ask won’t try again.")
            people(job)
            ForEach(declined, id: \.self) { name in
                HeaderPill("Continue without @\(name)", expands: true) { model.skip(name, in: job) }
            }
            HeaderPill("Edit participants", expands: true) { edit(job) }
            cancelButton(job)
        } else if let slot = model.opening(for: job) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Text("First time everyone is free").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                Text(AgentText.hours(slot)).font(Typeface.statNumber)
                Text(slot.start.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            .itemCard()
            inviteCard(job, slot)
        } else {
            stateCard("No shared \(job.minutes) minutes", "Try a wider time range or a shorter meeting.")
            people(job)
            HeaderPill("Edit time or duration", isProminent: true, expands: true) { edit(job) }
            cancelButton(job)
        }
    }

    private func inviteCard(_ job: AgentJob, _ slot: DateInterval) -> some View {
        let theme = Theme.current
        let guests = Array(model.counted(in: job).keys).filter { $0 != job.author }.sorted()
        let draft = edited ?? AgentInviteDraft(title: job.title, slot: slot)
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text("Send this invite?").font(Typeface.headline)
            Text(draft.title).font(Typeface.callout)
            Text("\(draft.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · \(AgentText.slot(draft.slot))")
                .font(Typeface.callout)
            if !draft.place.isEmpty { Text(draft.place).font(Typeface.callout) }
            if !draft.note.isEmpty { Text(draft.note).font(Typeface.callout) }
            if !model.isFree(draft.slot, for: job) {
                Label("Not everyone shared that they’re free then", systemImage: "exclamationmark.triangle")
                    .labelStyle(.snug)
                    .font(Typeface.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if !guests.isEmpty {
                Text("With \(AgentText.people(guests))").font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
            }
            Text(guests.count == 1
                 ? "Sends an encrypted invitation in Messages only to @\(guests[0]). Nobody else in \(group.name) sees it."
                 : "Sends an encrypted invitation in a small-group Messages chat with \(AgentText.people(guests)). Nobody else in \(group.name) sees it.")
                .font(Typeface.caption)
                .foregroundStyle(theme.textSecondary.color)
            HeaderPill(working ? "Sending…" : "Approve and send invite", isProminent: true, expands: true) {
                Task { await run { try await model.sendAgentInvite(job, slot: slot, draft: draft, in: group) } }
            }
            .disabled(working || !draft.isReady(at: Date()))
            HeaderPill("Edit draft", expands: true) { editing = draft }
                .disabled(working)
            HeaderPill("Don’t send", expands: true) { onClose() }
                .disabled(working)
        }
        .itemCard()
    }

    private func people(_ job: AgentJob) -> some View {
        let theme = Theme.current
        let skipped = model.skippedAgentPeople[job.id] ?? []
        return VStack(alignment: .leading, spacing: Space.s3) {
            ForEach(job.to, id: \.self) { name in
                HStack(spacing: Space.s3) {
                    PersonFace(photo: nil, name: name, diameter: Metric.headerButton)
                    Text("@\(name)").font(Typeface.callout)
                    Spacer(minLength: 0)
                    if model.deliveryFailed(job.id, to: name, in: group) {
                        AgentRetryButton(model: model, group: group, id: job.id, name: name)
                    } else {
                        Text(skipped.contains(name) ? "Left out" : job.replies[name] != nil ? "Availability received"
                             : job.declined.contains(name) ? "Declined" : "No reply yet")
                            .font(Typeface.caption)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
        }
        .itemCard()
    }

    private func stateCard(_ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(title).font(Typeface.headline)
            if let detail {
                Text(detail).font(Typeface.callout).foregroundStyle(Theme.current.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .itemCard()
    }

    private func cancelButton(_ job: AgentJob) -> some View {
        HeaderPill("Cancel search", expands: true) {
            Task {
                await run { try await model.cancelAgentJob(job, in: group) }
                if problem == nil { onClose() }
            }
        }
        .disabled(working)
    }

    /// Opens a new request to change; this search keeps going until that one is sent.
    private func edit(_ job: AgentJob) {
        onEdit(AgentDraft(title: job.title, people: Set(job.to), day: job.start, from: job.start, to: job.end,
                          minutes: job.minutes, replacing: job.id))
    }

    private func run(_ action: () async throws -> Void) async {
        working = true
        defer { working = false }
        do {
            problem = nil
            try await action()
        } catch {
            problem = GroupsModel.describe(error)
        }
    }
}

extension AgentInviteDraft: Identifiable {
    public var id: String { "\(title)\(start)" }
}

/// Changes an invitation before it's sent (approved mockup X74).
private struct AgentInviteDraftSheet: View {
    @State var draft: AgentInviteDraft
    let onSave: (AgentInviteDraft) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let theme = Theme.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s4) {
                    field("Title", $draft.title, limit: AgentInviteDraft.maxTitle)
                    VStack(alignment: .leading, spacing: Space.s3) {
                        DateTimeField("Starts", selection: $draft.start, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                            .onChange(of: draft.start) { old, new in
                                // Moving the start keeps the length.
                                draft.end = new.addingTimeInterval(max(0, draft.end.timeIntervalSince(old)))
                            }
                        DateTimeField("Ends", selection: $draft.end, in: draft.start..., displayedComponents: [.date, .hourAndMinute])
                    }
                    .font(Typeface.body)
                    .itemCard()
                    field("Place", $draft.place, limit: AgentInviteDraft.maxPlace)
                    field("Note", $draft.note, limit: AgentInviteDraft.maxNote)
                    Label("Updates this draft only. No new availability poll is sent.", systemImage: "lock")
                        .labelStyle(.snug)
                        .font(Typeface.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .padding(Space.s4)
            }
            .background(Backdrop().ignoresSafeArea())
            .sheetHeader("Edit draft", close: "Cancel", onClose: { dismiss() }) {
                HeaderPill("Save draft", isProminent: true) {
                    onSave(draft)
                    dismiss()
                }
                .disabled(!draft.isReady(at: Date()))
            }
        }
        .foregroundStyle(theme.textPrimary.color)
    }

    private func field(_ name: String, _ text: Binding<String>, limit: Int) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            SectionLabel(name)
            TextField("", text: Binding(get: { text.wrappedValue }, set: { text.wrappedValue = String($0.prefix(limit)) }), axis: .vertical)
                .font(Typeface.body)
                .lineLimit(1...4)
                .raisedField()
                .accessibilityLabel(name)
        }
    }
}

/// Groups this phone always shares free/busy with (mockup screens 9–10).
struct AgentPermissionsSheet: View {
    let model: GroupsModel
    let onDone: () -> Void
    @State private var revoking: AgentGrant?

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Sharing permissions", backTitle: "Done", onBack: onDone) { EmptyView() }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text("Always share").font(Typeface.headline)
                    if model.agentGrants.isEmpty {
                        Text("Nothing shared").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .itemCard()
                    }
                    ForEach(model.agentGrants) { grant in
                        HStack(spacing: Space.s3) {
                            VStack(alignment: .leading, spacing: Space.s1) {
                                Text(grant.groupName).font(Typeface.callout)
                                Text("Free/busy · Since \(grant.since.formatted(.dateTime.month(.abbreviated).day()))")
                                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                            Spacer(minLength: 0)
                            HeaderPill("Revoke") { revoking = grant }
                        }
                        .itemCard()
                    }
                    Text(AgentText.freeBusyOnly).font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                    Text("Sending, posting, paying and deleting always need your approval.")
                        .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
        .confirmationDialog("Stop sharing free/busy?", isPresented: Binding(
            get: { revoking != nil }, set: { if !$0 { revoking = nil } }
        ), titleVisibility: .visible, presenting: revoking) { grant in
            Button("Revoke access", role: .destructive) { model.revokeGrant(grant.group) }
            Button("Keep sharing", role: .cancel) {}
        } message: { grant in
            Text("\(grant.groupName) will need your permission for each new request.")
        }
    }
}

/// What Ask did for group requests on this phone (mockup screen 8).
struct AgentActivitySheet: View {
    let model: GroupsModel
    let onDone: () -> Void

    var body: some View {
        let theme = Theme.current
        VStack(spacing: Space.s3) {
            ModuleHeader("Ask activity", backTitle: "Done", onBack: onDone) { EmptyView() }
            .padding(.bottom, Space.s1)
            PageScroll {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if model.agentActivity.isEmpty {
                        Text("No activity yet").font(Typeface.callout).foregroundStyle(theme.textSecondary.color)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .itemCard()
                    }
                    ForEach(model.agentActivity) { entry in
                        VStack(alignment: .leading, spacing: Space.s1) {
                            Text(entry.summary).font(Typeface.callout)
                            Text("\(entry.date.formatted(date: .abbreviated, time: .shortened)) · \(entry.groupName)")
                                .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            if let person = entry.person {
                                Text(entry.kind == .requested || entry.kind == .invited ? "To \(person)" : "For \(person)")
                                    .font(Typeface.caption).foregroundStyle(theme.textSecondary.color)
                            }
                            if let sent = entry.sent {
                                Text(sent).font(Typeface.callout).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .itemCard()
                    }
                }
            }
            .topScrollFade()
        }
        .headerPageInsets()
        .foregroundStyle(theme.textPrimary.color)
        .background(Backdrop().ignoresSafeArea())
    }
}

struct AgentRetryButton: View {
    let model: GroupsModel
    let group: Group
    let id: UUID
    let name: String
    @State private var reviewing = false
    @State private var problem: String?

    var body: some View {
        HeaderPill("Failed · Try again") { reviewing = true }
            .confirmationDialog("Send this request again to @\(name)?", isPresented: $reviewing, titleVisibility: .visible) {
                Button("Send again") {
                    Task {
                        do { try await model.retryRequest(id, to: name, in: group) }
                        catch { problem = GroupsModel.describe(error) }
                    }
                }
            }
        if let problem { Text(problem).font(Typeface.caption) }
    }
}
