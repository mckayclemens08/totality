import Foundation
import SwiftUI
import TotalityCore
import TotalityUI

/// The attachment is parsed and compared locally. The Add button is the only path to a write.
public struct CalendarInviteSheet: View {
    private let data: Data
    private let model: CalendarModel
    private let onClose: () -> Void
    private let onOpen: (CalendarEntry) -> Void
    @State private var invite: CalendarInvite?
    @State private var duplicate: CalendarEntry?
    @State private var loading = true
    @State private var saving = false
    @State private var problem: String?

    public init(data: Data, model: CalendarModel, onClose: @escaping () -> Void, onOpen: @escaping (CalendarEntry) -> Void) {
        self.data = data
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
                    } else if let duplicate {
                        duplicateCard(duplicate)
                    } else if let invite {
                        preview(invite)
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
            .navigationTitle("Add invite")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onClose).disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView("Adding invite…").labelsHidden()
                    } else if invite != nil, duplicate == nil, !loading {
                        HeaderPill("Add", isProminent: true) { Task { await add(copyAnyway: false) } }
                    }
                }
            }
        }
        .tint(Theme.current.accent.color)
        .interactiveDismissDisabled(saving)
        .task { await load() }
    }

    private func preview(_ invite: CalendarInvite) -> some View {
        let draft = invite.draft(in: model.display, alerts: [15])
        var original = model.display
        original.timeZone = invite.zone
        return Group {
            card {
                GlassChip("TOTALITY · ENCRYPTED")
                Text(draft.title.isEmpty ? "Untitled event" : draft.title).font(Typeface.title)
                Text(when(draft, in: model.display)).font(Typeface.tileRow)
                if !invite.isAllDay {
                    let line = EventConnectionTime.line(from: invite.start, to: invite.end, in: original, includeDate: false)
                    let zoneParts = invite.zone.identifier.split(separator: "/")
                    let city = zoneParts.count > 1 ? zoneParts.last?.replacingOccurrences(of: "_", with: " ") : nil
                    caption("Invite sent as \(line)\(city.map { " (\($0))" } ?? "")")
                }
            }
            GlassGroup {
                let location = inviteLocation(draft)
                row("Location", location)
                row("Calendar", "Totality (local copy)")
                row("Alert", AlertOffset.name(15, allDay: invite.isAllDay))
                if let frequency = draft.frequency { row("Repeat", frequency.name) }
            }
            caption("Adds a private encrypted copy to your Calendar. No RSVP is sent.")
            caption(ReminderPlanner.alertPrivacy)
        }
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

    private func duplicateCard(_ entry: CalendarEntry) -> some View {
        let source = entry.sourceCalendarName ?? "Calendar"
        let calendarTitle: String
        if case .device(let event) = entry.source, event.google != nil { calendarTitle = "Google Calendar (“\(source)”)" }
        else { calendarTitle = source }
        let reason = if let invite, invite.uid == CalendarInvite.uid(of: entry) {
            invite.originalStart == nil ? "UID" : "UID and original occurrence"
        } else {
            "title and time"
        }
        return Group {
            card {
                Label("Already in your Calendar", systemImage: "exclamationmark.triangle")
                    .font(Typeface.headline)
                caption("Proposed \(reason) match found on \(calendarTitle).")
            }
            card {
                Text("EXISTING EVENT").font(Typeface.tileLabel).foregroundStyle(Theme.current.textSecondary.color)
                Text(entry.title).font(Typeface.headline)
                if entry.isAllDay, let days = entry.connectionDays(in: model.display) {
                    let first = model.written(days.first, Date.FormatStyle(date: .abbreviated, time: .omitted))
                    let last = model.written(days.last, Date.FormatStyle(date: .abbreviated, time: .omitted))
                    caption(days.first == days.last ? "\(first) · All day · \(source)" : "\(first) – \(last) · All day · \(source)")
                } else {
                    caption("\(EventConnectionTime.line(from: entry.start, to: entry.end, in: model.display)) · \(source)")
                }
            }
            HeaderPill("Open existing event", isProminent: true, expands: true) { onOpen(entry) }
                .disabled(saving)
            caption(ReminderPlanner.alertPrivacy)
            HeaderPill("Add a copy anyway", expands: true) { Task { await add(copyAnyway: true) } }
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
                try CalendarInvite(data, in: display)
            }
            let parsed = try await withTaskCancellationHandler {
                try await parser.value
            } onCancel: {
                parser.cancel()
            }
            try Task.checkCancellation()
            duplicate = try await model.inviteDuplicate(parsed)
            invite = parsed
        } catch CalendarInvite.Problem.unsupportedRepeat {
            problem = "This invite uses a repeat pattern Calendar can’t copy."
        } catch {
            if !Task.isCancelled { problem = "This calendar invite couldn’t be opened or checked. Try the attachment again." }
        }
    }

    private func add(copyAnyway: Bool) async {
        guard !saving, let invite, !model.connectionsClosed else { return }
        saving = true
        problem = nil
        defer { saving = false }
        do {
            if !copyAnyway, let match = try await model.inviteDuplicate(invite) {
                duplicate = match
                return
            }
            if await model.create(invite.draft(in: model.display, alerts: [15])) { onClose() }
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
