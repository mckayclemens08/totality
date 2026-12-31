import Foundation
import TotalityCore

/// Whether someone in a group is busy, free or focusing right now, and nothing about why (approved mockup X12).
public enum GroupAvailability: Equatable, Sendable {
    /// `until` is when that stops being known: the end of the busy time, the focus session, or a free stretch.
    case busy(until: Date), focusing(until: Date), free(until: Date)
    case hidden

    static let words = ["busy", "focusing", "free", "hidden"]

    init?(word: String?, until: Date?) {
        switch (word, until) {
        case ("hidden", _): self = .hidden
        case ("busy", let until?): self = .busy(until: until)
        case ("focusing", let until?): self = .focusing(until: until)
        case ("free", let until?): self = .free(until: until)
        default: return nil
        }
    }

    var word: String {
        switch self {
        case .busy: "busy"
        case .focusing: "focusing"
        case .free: "free"
        case .hidden: "hidden"
        }
    }

    var until: Date? {
        switch self {
        case .busy(let until), .focusing(let until), .free(let until): until
        case .hidden: nil
        }
    }

    /// What to show at `now`. A status past its end is no longer known, so it's hidden rather than guessed.
    public func current(at now: Date) -> GroupAvailability {
        until.map { $0 > now } == false ? .hidden : self
    }

    public func label(at now: Date) -> String {
        switch current(at: now) {
        case .busy(let until): "Busy until \(until.formatted(date: Calendar.current.isDate(until, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened))"
        case .focusing(let until): "Focusing · \(max(1, Int((until.timeIntervalSince(now) / 60).rounded(.up))))m left"
        case .free: "Free"
        case .hidden: "Hidden"
        }
    }

    /// How far ahead the calendar is read, and so the longest a "free" can stand without this phone saying it again.
    static let reach: TimeInterval = 4 * 3_600

    /// The one word to share. `busy` is nil when the calendar isn't shared.
    static func now(_ now: Date, focusingUntil: Date?, busy: [DateInterval]?) -> GroupAvailability {
        if let focusingUntil, focusingUntil > now { return .focusing(until: focusingUntil) }
        guard let busy else { return .hidden }
        let window = DateInterval(start: now, duration: reach)
        let spans = FreeBusy.merged(busy, within: window)
        guard let first = spans.first else { return .free(until: window.end) }
        return first.start <= now ? .busy(until: first.end) : .free(until: first.start)
    }

    /// Whether this says something others don't already have. A "free" is said again only once half of it has
    /// passed, so an open app doesn't post every time it looks.
    func isNews(after last: GroupAvailability?, at now: Date) -> Bool {
        guard let last else { return self != .hidden }
        let known = last.current(at: now)
        guard word == known.word else { return true }
        guard let until, let before = known.until else { return false }
        if case .free = self { return until < before || before.timeIntervalSince(now) < Self.reach / 2 && until > before }
        return abs(until.timeIntervalSince(before)) >= 60
    }
}

/// What one person shares with one group. Kept only on this phone, and off until they turn it on.
public struct AvailabilitySharing: Codable, Equatable, Sendable {
    public var calendar = true
    public var focus = true
    public init(calendar: Bool = true, focus: Bool = true) {
        self.calendar = calendar
        self.focus = focus
    }
}

extension GroupsModel {
    public func sharing(in group: Group) -> AvailabilitySharing? { availabilitySharing[group.room] }

    /// Everyone who has joined, you first, with what they share right now.
    public func availability(in group: Group, at now: Date = Date()) -> [(member: GroupMember, status: GroupAvailability)] {
        let statuses = agentBoards[group.room]?.statuses ?? [:]
        return group.members.filter { !$0.isInvited && $0.role >= .member }
            .sorted { ($0.username == ownUsername ? 0 : 1, $0.username) < ($1.username == ownUsername ? 0 : 1, $1.username) }
            .map { ($0, (statuses[$0.username] ?? .hidden).current(at: now)) }
    }

    /// Turns sharing on, off or changes what it reads. Off tells the group "hidden" first, so an old status never
    /// stays up; if that can't be sent, sharing stays on and this returns false.
    @discardableResult
    public func setSharing(_ sharing: AvailabilitySharing?, in shown: Group, now: Date = Date()) async -> Bool {
        guard let group = group(shown.room) else { return false }
        guard let sharing else { return await stopSharing(in: group, now: now) }
        guard agentsAvailable(in: group) else { return false }
        let before = availabilitySharing[group.room]
        availabilitySharing[group.room] = sharing
        do {
            try await postAvailability(in: group, now: now)
            agentStore.saveAvailability(availabilitySharing)
            oweHidden(group.room, false)
            availabilityFailed.remove(group.room)
            availabilityWanted[group.room] = nil
            return true
        } catch {
            availabilitySharing[group.room] = before
            availabilityFailed.insert(group.room)
            availabilityWanted[group.room] = .some(sharing)
            return false
        }
    }

    /// Taking it back works at once: nothing more is read or shared from this moment, whatever the network does.
    /// Telling the group "hidden" is remembered until it has gone out.
    private func stopSharing(in group: Group, now: Date) async -> Bool {
        let room = group.room
        if availabilitySharing.removeValue(forKey: room) != nil {
            agentStore.saveAvailability(availabilitySharing)
            oweHidden(room, true)
        }
        availabilityWanted[room] = nil
        do {
            try await postAvailability(in: group, now: now)
            oweHidden(room, false)
            availabilityFailed.remove(room)
            return true
        } catch {
            availabilityFailed.insert(room)
            return false
        }
    }

    private func oweHidden(_ room: String, _ owed: Bool) {
        if owed { availabilityOwed.insert(room) } else { availabilityOwed.remove(room) }
        agentStore.saveAvailabilityOwed(availabilityOwed)
    }

    /// Nothing stays on for a group this account is out of, so being let back in starts with everything off.
    func endSharingWhereLeft() {
        let rooms = Set(agentGrants.map(\.group)).union(availabilitySharing.keys).union(availabilityOwed)
        for room in rooms where self.rooms.membership(in: room) == .left {
            revokeGrant(room)
            if availabilitySharing.removeValue(forKey: room) != nil { agentStore.saveAvailability(availabilitySharing) }
            oweHidden(room, false)
        }
    }

    /// Tries the choice that didn't go through again, which may have been to stop sharing.
    @discardableResult
    public func retrySharing(in group: Group) async -> Bool {
        await setSharing(availabilityWanted[group.room] ?? sharing(in: group), in: group)
    }

    /// Says again how things stand in each group this person shares with, when it has changed. Called as groups load.
    func refreshAvailability(now: Date = Date()) async {
        for room in Set(availabilitySharing.keys).union(availabilityOwed).sorted() {
            guard !closed else { return }
            guard let group = group(room), agentsAvailable(in: group), agentBoards[room] != nil else { continue }
            do {
                try await postAvailability(in: group, now: now)
                if availabilitySharing[room] == nil { oweHidden(room, false) }
                if availabilityWanted[room] == nil { availabilityFailed.remove(room) }
            } catch { availabilityFailed.insert(room) }
        }
    }

    /// One at a time for each group, so a status read before sharing was turned off can't go out after it.
    private func postAvailability(in group: Group, now: Date) async throws {
        let earlier = availabilityPosts[group.room]
        let post = Task {
            _ = await earlier?.result
            try await sendAvailability(in: group, now: now)
        }
        availabilityPosts[group.room] = post
        defer { if availabilityPosts[group.room] == post { availabilityPosts[group.room] = nil } }
        try await post.value
    }

    private func sendAvailability(in group: Group, now: Date) async throws {
        guard let own = ownUsername else { throw SharedRoomError.notAllowed }
        let sharing = availabilitySharing[group.room]
        let status = try await ownAvailability(sharing, now: now)
        // Reading the calendar takes a moment. What was chosen meanwhile is posted by its own turn.
        guard !closed, sharing == availabilitySharing[group.room] else { return }
        // An owed "hidden" goes out whatever this phone last read: a status it can't see may still be up.
        let owed = sharing == nil && availabilityOwed.contains(group.room)
        guard owed || status.isNews(after: agentBoards[group.room]?.statuses[own], at: now) else { return }
        let post = AgentPost(kind: .availability, end: status.until, text: status.word)
        try await postAgent(post, in: group)
        // Settled here, so a load running behind this one doesn't say it again.
        if sharing == nil { oweHidden(group.room, false) }
        applyOwn(post, in: group)
    }

    private func ownAvailability(_ sharing: AvailabilitySharing?, now: Date) async throws -> GroupAvailability {
        guard let sharing else { return .hidden }
        var busy: [DateInterval]?
        if sharing.calendar {
            // A calendar that can't be read stops the update, so it never claims someone is free.
            guard let times = await busyTimes?(now, now.addingTimeInterval(GroupAvailability.reach)) else {
                throw SharedRoomError.failed("Couldn’t read your calendar.")
            }
            busy = times
        }
        return .now(now, focusingUntil: sharing.focus ? focusingUntil?() : nil, busy: busy)
    }
}
