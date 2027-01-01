import Foundation
import SwiftUI
import TotalityCore
import TotalityUI

/// The attachment is parsed and compared locally. The Add button is the only path to a write.
public struct CalendarInviteSheet: View {
    private let data: Data
    private let sender: CalendarFileSender
    private let model: CalendarModel
    private let onClose: () -> Void
    private let onOpen: (CalendarEntry) -> Void
    @State private var invite: CalendarInvite?
    @State private var events: [CalendarInvite] = []
    @State private var unreadable = 0
    @State private var target: GoogleTarget?
    @State private var pending: GoogleChange?
    @State private var state = InvitationState.new
    @State private var overlap: String?
    @State private var answer: EventGuest.Answer?
    @State private var loading = true
    @State private var saving = false
    @State private var problem: String?

    public init(data: Data, sender: CalendarFileSender, model: CalendarModel, onClose: @escaping () -> Void, onOpen: @escaping (CalendarEntry) -> Void) {
        self.data = data
        self.sender = sender
        self.model = model
        self.onClose = onClose
        self.onOpen = onOpen
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    if loading {
                        ProgressView("Checking invite…")
                    } else if let invite {
                        if events.count > 1 {
                            HeaderPill("All events", systemImage: "chevron.left") { self.invite = nil }.disabled(saving)
                        }
                        preview(invite)
                    } else if events.count > 1 {
                        eventList
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(Typeface.caption)
                            .foregroundStyle(Theme.current.danger.color)
                    }
                }
                .padding(Space.s4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Backdrop())
            .sheetHeader("Invitation", close: "Close", isCloseDisabled: saving, onClose: onClose) {
                if saving {
                    ProgressView("Adding invite…").labelsHidden()
                } else if invite != nil, state == .new, !loading {
                    HeaderPill("Add", isProminent: true) { Task { await add(copyAnyway: false) } }
                }
            }
        }
        .tint(Theme.current.accent.color)
        .interactiveDismissDisabled(saving)
        .task { await load() }
        .sheet(item: $pending) { change in
            NavigationStack {
                GoogleConfirmSheet(model: model, change: change) {
                    pending = nil
                    finished()
                } onCancel: {
                    pending = nil
                }
            }
            .tint(Theme.current.accent.color)
        }
    }

    @ViewBuilder private var eventList: some View {
        GlassGroup {
            ForEach(events.indices, id: \.self) { index in
                let one = events[index]
                Button { Task { await select(one) } } label: {
                    VStack(alignment: .leading, spacing: Space.s1) {
                        Text(one.title.isEmpty ? "Untitled event" : one.title).font(Typeface.tileRow)
                        caption(when(one.draft(in: model.display, alerts: []), in: model.display))
                    }
                    .frame(maxWidth: .infinity, minHeight: Metric.headerButton, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        if unreadable > 0 { caption("\(unreadable) in this file couldn’t be read.") }
    }

    /// One of several goes back to the list, for the next.
    /// Remembers the message the file came in.
    private func draftToAdd(_ invite: CalendarInvite) -> EventDraft {
        var draft = invite.draft(in: model.display, alerts: [15])
        draft.cameFrom = sender.source
        return draft
    }

    private func finished() {
        if events.count > 1 { invite = nil } else { onClose() }
    }

    @ViewBuilder private func preview(_ invite: CalendarInvite) -> some View {
        let draft = invite.draft(in: model.display, alerts: [15])
        let original = { var calendar = model.display; calendar.timeZone = invite.zone; return calendar }()
        ScreenTitle(draft.title.isEmpty ? "Untitled event" : draft.title)
        VStack(alignment: .leading, spacing: Space.s1) {
            Text(when(draft, in: model.display)).font(Typeface.tileRow)
            if !invite.isAllDay, original.timeZone != model.display.timeZone {
                let line = EventConnectionTime.line(from: invite.start, to: invite.end, in: original, includeDate: false)
                let zoneParts = invite.zone.identifier.split(separator: "/")
                let city = zoneParts.count > 1 ? zoneParts.last?.replacingOccurrences(of: "_", with: " ") : nil
                caption("Invite sent as \(line)\(city.map { " (\($0))" } ?? "")")
            }
            if let organizer = invite.organizer, invite.method != .reply {
                if sender.isFrom(organizer.address) {
                    caption("From \(organizer.name.isEmpty ? organizer.address : organizer.name), by email")
                } else {
                    caption("Organizer: \(organizer.address)")
                }
            }
        }
        if invite.organizer.map({ !sender.isFrom($0.address) }) ?? true, invite.method != .reply {
            Label(sender.line, systemImage: "exclamationmark.triangle").font(Typeface.tileRow)
        }
        if invite.oddRepeat {
            Label("Only the first date will be saved. Calendar can’t copy this repeat.", systemImage: "exclamationmark.triangle")
                .font(Typeface.tileRow)
        }
        stateCard(invite)
        if overlap != nil || skippedLine(invite) != nil {
            GlassGroup {
                if let overlap { Label("Overlaps with \(overlap)", systemImage: "exclamationmark.triangle").font(Typeface.tileRow).frame(minHeight: Metric.headerButton) }
                if let skipped = skippedLine(invite) { row(skipped, "") }
            }
        }
        if model.answeringAddress(invite) != nil, let organizer = invite.organizer?.address {
            caption("Your answer goes to \(organizer)")
            HStack(spacing: Space.s2) {
                ForEach([EventGuest.Answer.yes, .maybe, .no], id: \.self) { choice in
                    HeaderPill(choice.rawValue.capitalized, isProminent: (answer ?? .yes) == choice, expands: true) {
                        Task { await send(choice) }
                    }
                }
            }
            .disabled(saving)
            if let answer { caption("You said \(answer.rawValue).") }
        }
        GlassGroup {
            let location = inviteLocation(draft)
            if !location.isEmpty { row("Location", location) }
            // A Google event made here can't leave dates out, so those stay a local copy.
            if state == .new, !model.googleTargets.isEmpty, invite.skipped.isEmpty {
                PickerRow("Calendar", selection: $target) {
                    Text("Totality (local copy)").tag(GoogleTarget?.none)
                    ForEach(model.googleTargets) { target in
                        Text("\(target.title) (\(target.account))").tag(Optional(target))
                    }
                }
                .pickerStyle(.menu)
            } else if state == .new {
                row("Calendar", "Totality (local copy)")
            }
            if state == .new, target == nil {
                row("Alert", AlertOffset.name(15, allDay: invite.isAllDay))
            }
            if let frequency = draft.frequency { row("Repeat", RepeatRule(frequency: frequency, spacing: draft.spacing).words) }
        }
        if state == .new { caption(ReminderPlanner.alertPrivacy) }
    }

    @ViewBuilder private func stateCard(_ invite: CalendarInvite) -> some View {
        switch state {
        case .new: EmptyView()
        case .saved(let entry):
            duplicateCard(entry, "Already in your Calendar")
            HeaderPill("Add a copy anyway", expands: true) { Task { await add(copyAnyway: true) } }.disabled(saving)
        case .changed(let entry):
            duplicateCard(entry, "The organizer changed this event")
            HeaderPill("Update my event", isProminent: true, expands: true) {
                Task { await apply { await model.applyChange(invite, to: entry) } }
            }.disabled(saving)
        case .older(let entry):
            duplicateCard(entry, "An older version of an event you have")
        case .cancelled(let entry):
            if let entry {
                duplicateCard(entry, "Cancelled by the organizer")
                HeaderPill("Remove from Calendar", expands: true) {
                    Task { await apply { await model.removeCancelled(invite) } }
                }.disabled(saving)
            } else {
                card { Label("Cancelled by the organizer", systemImage: "xmark.circle").font(Typeface.headline) }
            }
        case .reply(let guest):
            card { Text("\(guest.address) said \(guest.answer?.rawValue ?? "")").font(Typeface.headline) }
            HeaderPill("Save answer", isProminent: true, expands: true) {
                Task { await apply { await model.noteReply(invite, from: sender) } }
            }.disabled(saving)
        case .replyFromOther(let guest):
            card {
                Text("\(guest.address) said \(guest.answer?.rawValue ?? "")").font(Typeface.headline)
                Label(sender.line, systemImage: "exclamationmark.triangle").font(Typeface.tileRow)
            }
        case .replyNoted:
            card { Text("Nothing to change").font(Typeface.headline) }
        }
    }

    private func skippedLine(_ invite: CalendarInvite) -> String? {
        let days = invite.skipped.sorted().prefix(3)
        guard !days.isEmpty else { return nil }
        let names = days.map { model.written($0, Date.FormatStyle().month(.wide).day()) }
        let more = invite.skipped.count - names.count
        return "Skips \(names.joined(separator: ", "))" + (more > 0 ? " and \(more) more" : "")
    }

    private func inviteLocation(_ draft: EventDraft) -> String {
        if !draft.location.isEmpty { return draft.location }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return "None" }
        let links = detector.matches(in: draft.notes, range: NSRange(draft.notes.startIndex..., in: draft.notes)).compactMap(\.url)
        let videoHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "webex.com", "whereby.com"]
        if links.contains(where: { url in
            guard let host = url.host?.lowercased() else { return false }
            return videoHosts.contains { host == $0 || host.hasSuffix(".\($0)") }
        }) { return "Video call link in notes" }
        return links.contains { $0.scheme == "https" || $0.scheme == "http" } ? "Link in notes" : "None"
    }

    private func duplicateCard(_ entry: CalendarEntry, _ title: String) -> some View {
        let source = entry.sourceCalendarName ?? "Calendar"
        return card {
            Label(title, systemImage: "exclamationmark.triangle")
                .font(Typeface.headline)
            Text(entry.title).font(Typeface.tileRow)
            if entry.isAllDay, let days = entry.connectionDays(in: model.display) {
                let first = model.written(days.first, Date.FormatStyle(date: .abbreviated, time: .omitted))
                let last = model.written(days.last, Date.FormatStyle(date: .abbreviated, time: .omitted))
                caption(days.first == days.last ? "\(first) · All day · \(source)" : "\(first) – \(last) · All day · \(source)")
            } else {
                caption("\(EventConnectionTime.line(from: entry.start, to: entry.end, in: model.display)) · \(source)")
            }
            HeaderPill("Open existing event", expands: true) { onOpen(entry) }
                .disabled(saving)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Space.s2, content: content)
            .padding(Space.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .neumorphic(.raised, in: RoundedRectangle(cornerRadius: Radius.md))
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Typeface.caption).foregroundStyle(Theme.current.textSecondary.color)
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(spacing: Space.s3) {
            Text(name).font(Typeface.tileRow)
            Spacer()
            caption(value)
        }
        .frame(minHeight: Metric.headerButton)
    }

    private func when(_ draft: EventDraft, in display: Calendar) -> String {
        if !draft.isAllDay { return EventConnectionTime.line(from: draft.start, to: draft.end, in: display, includeYear: false) }
        let first = model.written(draft.start, Date.FormatStyle(date: .abbreviated, time: .omitted))
        let last = model.written(draft.end, Date.FormatStyle(date: .abbreviated, time: .omitted))
        return first == last ? "\(first) · All day" : "\(first) – \(last) · All day"
    }

    private func load() async {
        defer { loading = false }
        do {
            let display = model.display
            let parser = Task.detached(priority: .userInitiated) { [data] in
                try CalendarInvite.all(data, in: display)
            }
            let file = try await withTaskCancellationHandler {
                try await parser.value
            } onCancel: {
                parser.cancel()
            }
            try Task.checkCancellation()
            events = file.invites
            unreadable = file.unreadable
            if file.invites.count == 1, let only = file.invites.first { await select(only) }
        } catch CalendarInvite.Problem.unsupportedRepeat {
            problem = "This invite uses a repeat pattern Calendar can’t copy."
        } catch {
            if !Task.isCancelled { problem = "This calendar invite couldn’t be opened or checked. Try the attachment again." }
        }
    }

    private func select(_ parsed: CalendarInvite) async {
        problem = nil
        overlap = nil
        do {
            let display = model.display
            state = try await model.invitationState(parsed, from: sender)
            answer = model.answerSent(parsed)
            if state == .new, !parsed.isAllDay {
                let day = CalendarDay(parsed.start, in: display)
                overlap = await model.connectionEntries(on: day).first {
                    !$0.isAllDay && $0.start < parsed.end && $0.end > parsed.start
                }?.title
            }
            invite = parsed
        } catch {
            if !Task.isCancelled { problem = "This calendar invite couldn’t be opened or checked. Try the attachment again." }
        }
    }

    private func send(_ choice: EventGuest.Answer) async {
        guard !saving, let invite, !model.connectionsClosed else { return }
        saving = true
        defer { saving = false }
        problem = await model.answer(invite, choice)
        answer = model.answerSent(invite)
    }

    private func apply(_ change: () async -> Bool) async {
        guard !saving, !model.connectionsClosed else { return }
        saving = true
        problem = nil
        defer { saving = false }
        if await change() { finished() }
        else { problem = model.notice ?? "That couldn’t be saved. Try again." }
    }

    private func add(copyAnyway: Bool) async {
        guard !saving, let invite, !model.connectionsClosed else { return }
        saving = true
        problem = nil
        defer { saving = false }
        do {
            if !copyAnyway {
                let current = try await model.invitationState(invite, from: sender)
                if current != .new {
                    state = current
                    return
                }
            }
            if let target, invite.skipped.isEmpty {
                pending = model.googleChange(draftToAdd(invite), to: target)
                if pending == nil { problem = model.notice ?? "The invite couldn’t be added. Try again." }
                return
            }
            if await model.create(draftToAdd(invite)) { finished() }
            else { problem = model.notice ?? "The invite couldn’t be added. Try again." }
        } catch {
            problem = "Calendar couldn’t check for duplicates. Try again."
        }
    }
}

public struct CalendarAppointmentSheet: View {
    private let model: CalendarModel
    private let appointment: AppointmentDraft
    private let onClose: () -> Void

    public init(model: CalendarModel, text: String, source: AppointmentSource, onClose: @escaping () -> Void) {
        self.model = model
        self.appointment = AppointmentDraft(text: text, source: source, base: model.newDraft(), display: model.display, now: model.currentDate)
        self.onClose = onClose
    }

    public var body: some View {
        NavigationStack {
            EventEditorView(model: model, draft: appointment.event, occurrence: nil, appointment: appointment,
                            onDone: onClose, onCancel: onClose)
        }
        .tint(Theme.current.accent.color)
    }
}
