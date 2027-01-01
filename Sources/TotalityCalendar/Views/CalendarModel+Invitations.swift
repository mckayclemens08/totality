import Foundation
import TotalityCore

/// Where an opened invitation stands against what's saved.
enum InvitationState: Equatable {
    case new
    case saved(CalendarEntry)
    /// The organizer changed an event saved from their invitation. It stays until the person says.
    case changed(CalendarEntry)
    case older(CalendarEntry)
    case cancelled(CalendarEntry?)
    /// A guest's answer to the person's own invitation, not yet noted.
    case reply(EventGuest)
    /// An answer that didn't come from that guest's address, so there's nothing to save.
    case replyFromOther(EventGuest)
    case replyNoted
}

extension CalendarModel {
    func invitationState(_ invite: CalendarInvite, from sender: CalendarFileSender) async throws -> InvitationState {
        if invite.method == .reply {
            guard let (_, guest) = try await answered(by: invite) else { return .replyNoted }
            return sender.isFrom(guest.address) ? .reply(guest) : .replyFromOther(guest)
        }
        let match = try await inviteDuplicate(invite)
        // Only an event saved from this organizer's invitation can be changed by them.
        let theirs: CalendarEvent? = if case .own(let occurrence)? = match?.source,
            occurrence.event.inviteUID == invite.uid, let organizer = occurrence.event.organizer,
            organizer == invite.organizer?.address { occurrence.event } else { nil }
        if invite.isCancelled {
            guard let theirs, invite.sequence >= theirs.inviteSequence ?? 0 else { return .cancelled(nil) }
            return .cancelled(match)
        }
        guard let match else { return .new }
        guard let theirs else { return .saved(match) }
        if invite.sequence < theirs.inviteSequence ?? 0 { return .older(match) }
        return invite.sequence > theirs.inviteSequence ?? 0 ? .changed(match) : .saved(match)
    }

    /// Changes and cancellations match by the event, whoever sent the file. The sheet says who did.
    private func matchState(_ invite: CalendarInvite) async throws -> InvitationState {
        try await invitationState(invite, from: CalendarFileSender(address: nil))
    }

    /// The person's own event and the guest whose answer this carries, when there's something new to note.
    private func answered(by reply: CalendarInvite) async throws -> (CalendarEvent, EventGuest)? {
        guard let from = reply.attendees.first, reply.attendees.count == 1, let answer = from.answer,
              let event = try await vault.list().events.first(where: {
                  $0.inviteUID == nil && InvitationFile.uid(for: $0) == reply.uid
              }),
              let organizer = event.organizer, organizer == reply.organizer?.address,
              reply.sequence >= event.inviteSequence ?? 0,
              var guest = event.guests?.first(where: { $0.address == from.address && $0.invited }),
              guest.answer != answer else { return nil }
        guest.answer = answer
        return (event, guest)
    }

    /// Notes a guest's answer. Only the person's tap calls this.
    func noteReply(_ reply: CalendarInvite, from sender: CalendarFileSender) async -> Bool {
        guard let (original, guest) = try? await answered(by: reply), sender.isFrom(guest.address) else { return false }
        var event = original
        event.guests = event.guests?.map { $0.address == guest.address ? guest : $0 }
        event.updatedAt = currentDate
        return await commit(saving: [event], basedOn: original, needsReminders: false)
    }

    /// The person's address this invitation was sent to, so an answer only ever goes from it.
    func answeringAddress(_ invite: CalendarInvite) -> String? {
        guard invite.method == .request, !invite.isCancelled, let organizer = invite.organizer?.address else { return nil }
        let mine = invitationMailer?.ownAddresses ?? []
        return mine.first { address in
            address.lowercased() != organizer && invite.attendees.contains { $0.address == address.lowercased() }
        }
    }

    /// Sends Yes, Maybe or No to the organizer named in the invitation. It saves nothing.
    /// Returns what went wrong, in words for the person.
    func answer(_ invite: CalendarInvite, _ answer: EventGuest.Answer) async -> String? {
        guard let mailer = invitationMailer, let from = answeringAddress(invite), let organizer = invite.organizer?.address else {
            return "Open Mail first, with the address this invitation was sent to."
        }
        let key = "\(invite.uid) \(invite.sequence) \(invite.originalStart?.timeIntervalSince1970 ?? 0)"
        guard !sentAnswers.contains("\(key) \(answer.rawValue)"), sendingInvitations.insert(key).inserted else { return nil }
        defer { sendingInvitations.remove(key) }
        let title = invite.title.isEmpty ? "Untitled event" : invite.title
        let file = InvitationFile.text(.init(
            method: "REPLY", uid: invite.uid, sequence: invite.sequence, title: invite.title, start: invite.start,
            end: invite.end, isAllDay: invite.isAllDay, zone: invite.zone, recurrenceID: invite.recurrenceID,
            organizer: organizer, attendees: [(from.lowercased(), answer)]
        ), stamp: currentDate)
        let sent = await mailer.send(InvitationMail(
            from: from, to: [organizer], subject: "\(answer.rawValue.capitalized): \(title)",
            body: "\(answer.rawValue.capitalized) to \(title).", calendar: file
        ))
        guard !sent.isEmpty else { return "Your answer didn't send. Try again." }
        sentAnswers = sentAnswers.filter { !$0.hasPrefix("\(key) ") }
        sentAnswers.insert("\(key) \(answer.rawValue)")
        return nil
    }

    func answerSent(_ invite: CalendarInvite) -> EventGuest.Answer? {
        let key = "\(invite.uid) \(invite.sequence) \(invite.originalStart?.timeIntervalSince1970 ?? 0)"
        return [EventGuest.Answer.yes, .maybe, .no].first { sentAnswers.contains("\(key) \($0.rawValue)") }
    }

    /// Replaces a saved event with its organizer's changed one, keeping the person's alerts and attachments.
    func applyChange(_ invite: CalendarInvite, to entry: CalendarEntry) async -> Bool {
        guard case .changed(let match) = try? await matchState(invite), match.id == entry.id,
              case .own(let occurrence) = match.source else { return false }
        var draft = invite.draft(in: display, alerts: occurrence.event.alerts)
        draft.attachments = occurrence.event.attachments
        draft.callRoomID = occurrence.event.callRoomID
        draft.cameFrom = occurrence.event.cameFrom
        draft.inviteUID = occurrence.event.inviteUID
        return await update(occurrence, with: draft, scope: invite.recurrenceID == nil ? .allOccurrences : .thisOccurrence)
    }

    func removeCancelled(_ invite: CalendarInvite) async -> Bool {
        guard case .cancelled(let match?) = try? await matchState(invite),
              case .own(let occurrence) = match.source else { return false }
        await delete(occurrence, scope: invite.recurrenceID == nil ? .allOccurrences : .thisOccurrence)
        return true
    }

    // MARK: Guests

    /// Saved contacts matching what's typed, through the registry.
    func guestSuggestions(_ typed: String) -> [KnownPerson] {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return [] }
        return registry?.people?.people(matching: typed, limit: 5).filter { !$0.emails.isEmpty } ?? []
    }

    /// Who'd be told if this event went: guests already invited to one of the person's own events.
    static func invitedGuests(_ event: CalendarEvent) -> [String] {
        event.inviteUID == nil ? (event.guests ?? []).filter(\.invited).map(\.address) : []
    }

    private var invitationSender: (mine: [String], mailer: (any InvitationMailer)?) {
        (invitationMailer?.ownAddresses.map { $0.lowercased() } ?? [], invitationMailer)
    }

    /// Deletes after telling the invited guests. Only the person's tap calls this. Nothing is deleted
    /// when nobody could be told. Returns what went wrong, in words for the person.
    func deleteTellingGuests(_ occurrence: EventOccurrence, scope: EditScope) async -> String? {
        let id = occurrence.event.id
        guard sendingInvitations.insert(id.uuidString).inserted else { return nil }
        defer { sendingInvitations.remove(id.uuidString) }
        guard let event = await storedEvent(id), event.updatedAt == occurrence.event.updatedAt else {
            await load()
            return "This event changed on another device. Open it again to see the latest."
        }
        let recipients = Self.invitedGuests(event)
        let (mine, mailer) = invitationSender
        guard let mailer, let from = event.organizer.flatMap({ mine.contains($0) ? $0 : nil }) ?? mine.first else {
            return "Open Mail first, to tell the guests. Nothing was deleted."
        }
        let one = scope == .thisOccurrence && event.repeatRule != nil
        // "This and later" leaves the earlier ones, so guests get the shorter series instead.
        let later = scope == .thisAndLater && event.repeatRule != nil && occurrence.start > event.start
        let sequence = (event.inviteSequence ?? 0) + 1
        var lastDay = event.repeatRule?.until
        if later {
            let own = event.ownCalendar
            lastDay = CalendarDay(occurrence.start, in: own).adding(days: -1, in: own)
        }
        let file = InvitationFile.text(.init(
            method: later ? "REQUEST" : "CANCEL", uid: InvitationFile.uid(for: event), sequence: sequence,
            title: event.displayTitle, location: event.location, start: one ? occurrence.start : event.start,
            end: one ? occurrence.end : event.end, isAllDay: event.isAllDay, zone: event.ownCalendar.timeZone,
            frequency: one ? nil : event.repeatRule?.frequency, spacing: event.repeatRule?.spacing ?? RepeatSpacing(), lastDay: one ? nil : lastDay,
            recurrenceID: one ? occurrence.start : nil, skipped: one ? [] : event.skipped, organizer: from,
            attendees: recipients.map { ($0, nil) }
        ), stamp: currentDate)
        let subject = "\(later ? "Updated" : "Cancelled"): \(event.displayTitle)"
        let sent = await mailer.send(InvitationMail(from: from, to: recipients, subject: subject, body: subject, calendar: file))
        guard !sent.isEmpty else { return "The guests weren’t told, so nothing was deleted. Try again." }
        await delete(occurrence, scope: scope)
        // What's left of a series remembers the number, so a later update counts as newer.
        if one || later, let kept = await storedEvent(id) {
            var next = kept
            next.inviteSequence = sequence
            next.updatedAt = currentDate
            _ = await commit(saving: [next], basedOn: kept, needsReminders: false)
        }
        return sent.count < recipients.count ? "Some guests weren’t told." : nil
    }

    func storedEvent(_ id: UUID) async -> CalendarEvent? {
        try? await vault.list().events.first { $0.id == id }
    }

    /// Keeps the guest list. Nothing is sent.
    func setGuests(_ guests: [EventGuest], for id: UUID) async -> Bool {
        guard let original = await storedEvent(id), original.inviteUID == nil else { return false }
        var event = original
        event.guests = guests.isEmpty ? nil : Array(guests.prefix(EventGuest.maxPerEvent))
        event.updatedAt = currentDate
        return await commit(saving: [event], basedOn: original, needsReminders: false)
    }

    /// Mails the guests who haven't been invited, or an update to everyone when all have. Only the
    /// person's tap calls this. Returns what went wrong, in words for the person.
    func sendInvitations(for id: UUID) async -> String? {
        let key = id.uuidString
        guard sendingInvitations.insert(key).inserted else { return nil }
        defer { sendingInvitations.remove(key) }
        guard let original = await storedEvent(id), original.inviteUID == nil, let guests = original.guests, !guests.isEmpty else {
            return "Add a guest first."
        }
        let mine = invitationMailer?.ownAddresses.map { $0.lowercased() } ?? []
        guard let mailer = invitationMailer, let from = original.organizer.flatMap({ mine.contains($0) ? $0 : nil }) ?? mine.first else {
            return "Open Mail first, to send invitations."
        }
        let pending = guests.filter { !$0.invited }
        let recipients = (pending.isEmpty ? guests : pending).map(\.address)
        let sequence = original.inviteSequence.map { $0 + (pending.isEmpty ? 1 : 0) } ?? 0
        let file = InvitationFile.text(.init(
            method: "REQUEST", uid: InvitationFile.uid(for: original), sequence: sequence, title: original.displayTitle,
            location: original.location, start: original.start, end: original.end, isAllDay: original.isAllDay,
            zone: original.ownCalendar.timeZone, frequency: original.repeatRule?.frequency,
            spacing: original.repeatRule?.spacing ?? RepeatSpacing(),
            lastDay: original.repeatRule?.until, skipped: original.skipped, organizer: from,
            attendees: guests.map { ($0.address, pending.isEmpty ? nil : $0.answer) }
        ), stamp: currentDate)
        let when = original.isAllDay
            ? original.start.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt))
            : original.start.formatted(Date.FormatStyle(date: .long, time: .shortened, timeZone: original.ownCalendar.timeZone))
        let sent = Set(await mailer.send(InvitationMail(
            from: from, to: recipients, subject: "Invitation: \(original.displayTitle)",
            body: [original.displayTitle, when, original.location].filter { !$0.isEmpty }.joined(separator: "\n"),
            calendar: file
        )).map { $0.lowercased() })
        guard !sent.isEmpty else { return "The invitations didn't send. Try again." }
        // Read again: the event may have changed while the mail was going.
        guard let latest = await storedEvent(id) else { return nil }
        var event = latest
        event.organizer = from
        event.inviteSequence = sequence
        event.guests = event.guests?.map { guest in
            var guest = guest
            if sent.contains(guest.address) {
                guest.invited = true
                if pending.isEmpty { guest.answer = nil }
            }
            return guest
        }
        event.updatedAt = currentDate
        guard await commit(saving: [event], basedOn: latest, needsReminders: false) else {
            return "Sent, but the guest list couldn't be saved."
        }
        return sent.count < recipients.count ? "Some invitations didn't send. Try again." : nil
    }
}
