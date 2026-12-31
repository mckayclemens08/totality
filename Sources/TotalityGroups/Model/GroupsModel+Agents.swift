import Foundation
import TotalityCore

/// Group agents: free/busy searches that ask each person's phone, which answers only with their approval or a
/// standing grant they gave this group. Written replies and invitations travel through private Messages.
extension GroupsModel {
    /// Whether the group can run agent jobs here: it needs a Calendar tab this account is in.
    public func agentsAvailable(in group: Group) -> Bool {
        guard let role = ownRole(in: group), role >= .member else { return false }
        return channels(of: group).contains { $0.kind == .calendar && canPost(in: $0, of: group) }
    }

    /// Show the Agents tab: someone turned on Ask here, or a request is waiting for this person.
    public func showsAgents(in group: Group) -> Bool {
        guard agentsAvailable(in: group) else { return false }
        return agentBoards[group.room]?.enabled == true || askOn.contains(group.room) || !agentRequests(in: group).isEmpty
            || !updateRequests(in: group).isEmpty
    }

    /// Jobs this person started or was asked to answer, newest first.
    public func agentJobs(in group: Group) -> [AgentJob] {
        guard let own = ownUsername, let board = agentBoards[group.room] else { return [] }
        return board.jobs.values
            .filter { !$0.cancelled && ($0.author == own || ($0.invited != nil && $0.to.contains(own))) }
            .sorted { $0.created > $1.created }
    }

    /// Requests waiting for this person's answer.
    public func agentRequests(in group: Group, now: Date = Date()) -> [AgentJob] {
        guard let own = ownUsername, let board = agentBoards[group.room] else { return [] }
        return board.jobs.values
            .filter { $0.isOpen(at: now) && $0.to.contains(own) && !$0.hasAnswered(own) }
            .sorted { $0.created < $1.created }
    }

    /// Written questions this person asked, newest first.
    public func updateJobs(in group: Group) -> [UpdateJob] {
        guard let own = ownUsername, let board = agentBoards[group.room] else { return [] }
        return board.updates.values.filter { !$0.cancelled && $0.author == own }.sorted { $0.created > $1.created }
    }

    /// Written questions waiting for this person's reply.
    public func updateRequests(in group: Group, now: Date = Date()) -> [UpdateJob] {
        guard let own = ownUsername, let board = agentBoards[group.room] else { return [] }
        return board.updates.values
            .filter { $0.isOpen(at: now) && $0.to.contains(own) && !$0.hasAnswered(own) }
            .sorted { $0.created < $1.created }
    }

    public func grant(for group: Group) -> AgentGrant? { agentGrants.first { $0.group == group.room } }

    // MARK: Turning Ask on

    public func setAskOn(_ on: Bool, in shown: Group) async {
        guard let group = group(shown.room), agentsAvailable(in: group) else { return }
        if on { askOn.insert(group.room) } else { askOn.remove(group.room) }
        agentStore.setAskOn(askOn)
        guard on, agentBoards[group.room]?.enabled != true else { return }
        do {
            try await postAgent(AgentPost(kind: .agentsOn), in: group)
        } catch {
            notice = "Couldn’t add the Agents tab for \(group.name). Try again."
        }
    }

    // MARK: Asking

    /// Sends a free/busy request to `people`, after the person approved it. With `includeMe`, this person's own busy
    /// times go with it, so the search can count them.
    /// With `replacing`, the earlier search it edits is stopped once this one has gone out.
    public func startAgentJob(title: String, window: DateInterval, minutes: Int, people: [String], includeMe: Bool,
                              replacing: UUID? = nil, in shown: Group, now: Date = Date()) async throws {
        guard let group = group(shown.room), agentsAvailable(in: group), let own = ownUsername else {
            throw SharedRoomError.notAllowed
        }
        guard window.start > now else { throw SharedRoomError.failed("Choose a time that hasn’t started yet.") }
        let members = Set(group.members.filter { !$0.isInvited && $0.role >= .member }.map(\.username))
        let to = people.filter { $0 != own && members.contains($0) }
        guard !to.isEmpty else { throw SharedRoomError.failed("Choose at least one person in \(group.name).") }
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let request = AgentPost.request(title: trimmed.isEmpty ? "Find a time" : trimmed, start: window.start,
                                        end: window.end, minutes: minutes, to: to)
        _ = try request.encoded()
        var ownBusy: [DateInterval]?
        if includeMe {
            guard let busy = await busyTimes?(window.start, window.end) else {
                throw SharedRoomError.failed("Couldn’t read your calendar. Turn off Include my free/busy or try again.")
            }
            ownBusy = busy
        }
        try await deliverRequest(request, in: group, needsInitialPost: ownBusy != nil || replacing != nil)
        record(AgentActivity(date: Date(), kind: .requested, group: group.room, groupName: group.name,
                             person: to.map { "@\($0)" }.joined(separator: ", "), title: request.title, window: window))
        if let ownBusy, let id = request.id {
            do {
                try await postAgent(reply(id, busy: ownBusy, within: window), in: group)
            } catch {
                // Without the asker's own times the search could pick one they're busy for, so it stops.
                try? await postAgent(AgentPost(kind: .fbCancel, id: id), in: group)
                await reloadAgents(in: group)
                throw SharedRoomError.failed("Couldn’t send your free/busy, so the request was stopped. Try again.")
            }
        }
        if let replacing, let old = agentBoards[group.room]?.jobs[replacing], old.author == own, old.invited == nil {
            try? await postAgent(AgentPost(kind: .fbCancel, id: replacing), in: group)
        }
        await reloadAgents(in: group)
    }

    /// Asks `people` a written question, after the person approved it. Replies are open for `days`.
    public func askForUpdate(_ question: String, people: [String], days: Int = 7, in shown: Group,
                             now: Date = Date()) async throws {
        guard let group = group(shown.room), agentsAvailable(in: group), let own = ownUsername else {
            throw SharedRoomError.notAllowed
        }
        let words = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw SharedRoomError.failed("Write a question first.") }
        guard words.count <= AgentPost.maxQuestion else {
            throw SharedRoomError.failed("Keep the question under \(AgentPost.maxQuestion) characters.")
        }
        let members = Set(group.members.filter { !$0.isInvited && $0.role >= .member }.map(\.username))
        let to = people.filter { $0 != own && members.contains($0) }
        guard !to.isEmpty else { throw SharedRoomError.failed("Choose at least one person in \(group.name).") }
        let due = now.addingTimeInterval(TimeInterval(min(max(days, 1), 14)) * 86_400)
        let post = AgentPost(kind: .upRequest, id: UUID(), end: due, to: to, text: words)
        try await deliverRequest(post, in: group)
        record(AgentActivity(date: Date(), kind: .askedUpdate, group: group.room, groupName: group.name,
                             person: to.map { "@\($0)" }.joined(separator: ", "), title: words))
        await reloadAgents(in: group)
    }

    public func cancelUpdate(_ job: UpdateJob, in shown: Group) async throws {
        guard let group = group(shown.room), job.author == ownUsername else { throw SharedRoomError.notAllowed }
        if failedAgentRequests[group.room]?[job.id]?.count != job.to.count {
            try await postAgent(AgentPost(kind: .upCancel, id: job.id), in: group)
        }
        failedAgentRequests[group.room]?[job.id] = nil
        await reloadAgents(in: group)
    }

    /// Sends this person's written answer, after they approved it. Only this text leaves the phone.
    public func reply(to asked: UpdateJob, with text: String, in shown: Group) async throws {
        // The live request, not the copy on screen, decides whether a reply is still allowed.
        guard let group = group(shown.room), let job = agentBoards[group.room]?.updates[asked.id],
              let own = ownUsername, job.to.contains(own), !job.hasAnswered(own),
              job.isOpen(at: Date()) else { throw SharedRoomError.notAllowed }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { throw SharedRoomError.failed("Write a reply first.") }
        guard words.count <= AgentPost.maxReply else {
            throw SharedRoomError.failed("Keep the reply under \(AgentPost.maxReply) characters.")
        }
        let post = AgentPost(kind: .upReply, id: job.id, text: words)
        let body = "Update reply (\(group.name))\nRe: \(job.question)\n\n\(words)"
        // Decision A1 (X1): route private replies only through an encrypted one-to-one Messages chat.
        try await rooms.sendPrivateMessage(PrivatePost.body(body, group: group.room, post: post.encoded()), to: [job.author], title: nil)
        record(AgentActivity(date: Date(), kind: .replied, group: group.room, groupName: group.name,
                             person: "@\(job.author)", title: job.question, sent: words))
        localPrivateReplies[job.id] = words
        var savedReplies = agentStore.privateReplies()
        savedReplies[job.id] = words
        agentStore.savePrivateReplies(savedReplies)
        applyOwn(post, in: group)
    }

    public func decline(_ asked: UpdateJob, in shown: Group) async throws {
        guard let group = group(shown.room), let job = agentBoards[group.room]?.updates[asked.id],
              let own = ownUsername, job.to.contains(own), !job.hasAnswered(own) else {
            throw SharedRoomError.notAllowed
        }
        let post = AgentPost(kind: .upDecline, id: job.id)
        try await postAgent(post, in: group)
        record(AgentActivity(date: Date(), kind: .declined, group: group.room, groupName: group.name,
                             person: "@\(job.author)", title: job.question))
        applyOwn(post, in: group)
        await reloadAgents(in: group)
    }

    func applyOwn(_ post: AgentPost, in group: Group) {
        if var board = agentBoards[group.room], let own = ownUsername {
            board.apply(post, from: own, at: Date())
            agentBoards[group.room] = board
        }
    }

    public func cancelAgentJob(_ job: AgentJob, in shown: Group) async throws {
        guard let group = group(shown.room), job.author == ownUsername else { throw SharedRoomError.notAllowed }
        if failedAgentRequests[group.room]?[job.id]?.count != job.to.count {
            try await postAgent(AgentPost(kind: .fbCancel, id: job.id), in: group)
        }
        failedAgentRequests[group.room]?[job.id] = nil
        await reloadAgents(in: group)
    }

    /// Leaves someone out of this search, on this phone.
    public func skip(_ username: String, in job: AgentJob) {
        skippedAgentPeople[job.id, default: []].insert(username)
    }

    /// Everyone counted in the search: those who replied, less anyone left out.
    public func counted(in job: AgentJob) -> [String: [DateInterval]] {
        let skipped = skippedAgentPeople[job.id] ?? []
        return job.replies.filter { !skipped.contains($0.key) }
    }

    /// How many of those asked have replied or declined.
    public func answeredCount(_ job: AgentJob) -> Int {
        job.to.filter { job.hasAnswered($0) }.count
    }

    /// Who the search still waits on, less anyone left out.
    public func waitingOn(_ job: AgentJob) -> [String] {
        let skipped = skippedAgentPeople[job.id] ?? []
        return job.waiting.filter { !skipped.contains($0) }
    }

    public func declinedIn(_ job: AgentJob) -> [String] {
        let skipped = skippedAgentPeople[job.id] ?? []
        return job.to.filter { job.declined.contains($0) && !skipped.contains($0) }
    }

    /// The first time everyone counted is free, once nobody is left to wait for.
    public func opening(for job: AgentJob) -> DateInterval? {
        guard waitingOn(job).isEmpty, declinedIn(job).isEmpty, !counted(in: job).isEmpty else { return nil }
        return FreeBusy.firstOpening(in: job.window, minutes: job.minutes, busy: counted(in: job).values.flatMap { $0 })
    }

    /// Whether everyone who answered is free then, from the busy times they shared. Outside the times that were
    /// asked about, nobody's answer covers it.
    public func isFree(_ slot: DateInterval, for job: AgentJob) -> Bool {
        job.window.start <= slot.start && slot.end <= job.window.end
            && !counted(in: job).values.contains { $0.contains { $0.start < slot.end && slot.start < $0.end } }
    }

    /// Sends the meeting invitation through an encrypted one-to-one or small-group Messages chat containing
    /// only the invited people (Decision A1, X2), never to the whole group calendar.
    /// `draft` is what the person approved: the first opening as it was found, or their own changes to it.
    public func sendAgentInvite(_ job: AgentJob, slot: DateInterval, draft: AgentInviteDraft? = nil, in shown: Group) async throws {
        guard let group = group(shown.room), let own = ownUsername, job.author == own, job.invited == nil, !job.cancelled,
              job.window.contains(slot.start) else { throw SharedRoomError.notAllowed }
        guard !closed, let current = agentBoards[group.room]?.jobs[job.id], current == job,
              current.isOpen(at: Date()), opening(for: current) == slot else { throw SharedRoomError.notAllowed }
        let recipients = Array(counted(in: job).keys).filter { $0 != own }.sorted()
        guard !recipients.isEmpty else { throw SharedRoomError.failed("Choose at least one person to invite.") }
        let draft = draft ?? AgentInviteDraft(title: job.title, slot: slot)
        guard draft.isReady(at: Date()) else { throw SharedRoomError.failed("Choose a title and a time that hasn’t passed.") }
        let slot = draft.slot
        let message = draft.message(group: group.name)
        guard recipients.allSatisfy({ group.role(of: $0).map { $0 >= .member } == true }) else {
            throw SharedRoomError.notAllowed
        }
        let invite = AgentPost(kind: .fbDone, id: job.id, title: draft.cleanTitle, minutes: draft.minutes, to: recipients, slot: slot.start)
        try await rooms.sendPrivateMessage(PrivatePost.body(message, group: group.room, post: invite.encoded()), to: recipients, title: nil)
        let sent = SentInvite(start: slot.start, title: draft.cleanTitle, minutes: draft.minutes)
        localPrivateInvites[job.id] = sent
        var savedInvites = agentStore.privateInvites()
        savedInvites[job.id] = sent
        agentStore.savePrivateInvites(savedInvites)
        if var board = agentBoards[group.room] {
            sent.apply(to: &board.jobs[job.id])
            agentBoards[group.room] = board
        }
        record(AgentActivity(date: Date(), kind: .invited, group: group.room, groupName: group.name,
                             person: recipients.map { "@\($0)" }.joined(separator: ", "), title: draft.title, window: slot))
    }

    // MARK: Answering

    public enum AgentAnswer: Sendable { case once, always, deny }

    /// Answers a request on this phone. Only busy times inside the window leave it: no titles, places, notes or guests.
    public func answer(_ job: AgentJob, with answer: AgentAnswer, in shown: Group) async throws {
        guard let group = group(shown.room), let own = ownUsername, job.to.contains(own), !job.hasAnswered(own),
              job.isOpen(at: Date()) else { throw SharedRoomError.notAllowed }
        // A second tap, or the standing answer running at the same time, must not send twice.
        guard answeringAgentJobs.insert(job.id).inserted else { return }
        defer { answeringAgentJobs.remove(job.id) }
        if answer == .deny {
            try await postAgent(AgentPost(kind: .fbDecline, id: job.id), in: group)
            record(AgentActivity(date: Date(), kind: .declined, group: group.room, groupName: group.name,
                                 person: "@\(job.author)", title: job.title, window: job.window))
            await reloadAgents(in: group)
            return
        }
        try await shareBusy(for: job, in: group)
        if answer == .always, grant(for: group) == nil {
            agentGrants.append(AgentGrant(group: group.room, groupName: group.name, since: Date()))
            agentStore.saveGrants(agentGrants)
            record(AgentActivity(date: Date(), kind: .allowedFuture, group: group.room, groupName: group.name))
        }
        await reloadAgents(in: group)
    }

    /// The group's own switch for "always share my free and busy". Turning it on is the consent; it answers what's
    /// already waiting, and turning it off stops any answer that hasn't left yet.
    public func setStandingShare(_ on: Bool, in shown: Group) async {
        guard on else { return revokeGrant(shown.room) }
        guard let group = group(shown.room), agentsAvailable(in: group), grant(for: group) == nil else { return }
        agentGrants.append(AgentGrant(group: group.room, groupName: group.name, since: Date()))
        agentStore.saveGrants(agentGrants)
        record(AgentActivity(date: Date(), kind: .allowedFuture, group: group.room, groupName: group.name))
        await answerStandingAgentRequests()
    }

    /// The times in a search's window when most of the people counted are free, best first and not overlapping.
    public func openings(for job: AgentJob, limit: Int = 3, now: Date = Date()) -> [AgentOpening] {
        let people = counted(in: job)
        guard !people.isEmpty else { return [] }
        let length = TimeInterval(job.minutes * 60)
        var found: [AgentOpening] = []
        var start = FreeBusy.quarterHour(atOrAfter: max(job.window.start, now))
        while start.addingTimeInterval(length) <= job.window.end {
            let slot = DateInterval(start: start, duration: length)
            let free = people.values.filter { spans in !spans.contains { $0.start < slot.end && slot.start < $0.end } }.count
            if free > 0 { found.append(AgentOpening(slot: slot, free: free, total: people.count)) }
            start += 900
        }
        var picked: [AgentOpening] = []
        for next in found.sorted(by: { ($0.free, $1.slot.start) > ($1.free, $0.slot.start) }) {
            // Far enough apart to be a different choice.
            if picked.allSatisfy({ abs($0.slot.start.timeIntervalSince(next.slot.start)) >= max(length, 3 * 3600) }) {
                picked.append(next)
            }
            if picked.count == limit { break }
        }
        return picked
    }

    public func revokeGrant(_ room: String) {
        guard let grant = agentGrants.first(where: { $0.group == room }) else { return }
        agentGrants.removeAll { $0.group == room }
        agentStore.saveGrants(agentGrants)
        record(AgentActivity(date: Date(), kind: .revoked, group: room, groupName: grant.groupName))
    }

    public func revokeAllGrants() {
        for grant in agentGrants { revokeGrant(grant.group) }
    }

    /// Answers requests from groups this person always shares with. Runs after each load.
    func answerStandingAgentRequests() async {
        guard !closed, !agentGrants.isEmpty else { return }
        for grant in agentGrants {
            guard let group = group(grant.group) else { continue }
            for job in agentRequests(in: group) where !answeringAgentJobs.contains(job.id) && reserveStandingAnswer(job, in: group) {
                answeringAgentJobs.insert(job.id)
                defer { answeringAgentJobs.remove(job.id) }
                // A failure leaves the request waiting; the next load tries again.
                try? await shareBusy(for: job, in: group, standing: grant)
                guard !closed else { return }
            }
        }
    }

    /// Whether a standing grant may answer this one by itself; any other waits for a tap. The place is taken
    /// before the calendar is read, so two loads at once can't pass the limit, and trying the same request
    /// again after a failure takes no second place.
    private func reserveStandingAnswer(_ job: AgentJob, in group: Group, now: Date = Date()) -> Bool {
        guard job.window.end <= now.addingTimeInterval(StandingAnswer.furthest) else { return false }
        standingAnswers.removeAll { now.timeIntervalSince($0.date) >= 86_400 }
        // The sender picks the id, so the window is part of what makes a request the same one.
        let request = "\(group.room)|\(job.id)|\(job.start.timeIntervalSince1970)|\(job.end.timeIntervalSince1970)"
        if standingAnswers.contains(where: { $0.request == request && $0.from == job.author }) { return true }
        guard standingAnswers.filter({ $0.from == job.author }).count < StandingAnswer.perDay else { return false }
        standingAnswers.append(StandingAnswer(request: request, from: job.author, date: now))
        agentStore.saveStandingAnswers(standingAnswers)
        return true
    }

    private func shareBusy(for job: AgentJob, in group: Group, standing: AgentGrant? = nil) async throws {
        guard let busy = await busyTimes?(job.start, job.end) else {
            throw SharedRoomError.failed("Couldn’t read your calendar, so nothing was shared. Try again.")
        }
        // Reading the calendar takes a while. Access, the request and the grant are checked again before sending.
        if let standing {
            guard !closed, !Task.isCancelled, !stale.contains(group.room), grant(for: group) == standing,
                  let current = self.group(group.room), agentsAvailable(in: current),
                  agentRequests(in: current).contains(job) else { return }
        } else {
            guard !closed, let current = self.group(group.room), agentsAvailable(in: current),
                  agentRequests(in: current).contains(job) else { throw SharedRoomError.notAllowed }
        }
        let post = reply(job.id, busy: busy, within: job.window)
        try await postAgent(post, in: group)
        let free = FreeBusy.free(in: job.window, busy: (post.busy ?? []).map { DateInterval(start: $0.start, end: $0.end) })
        record(AgentActivity(date: Date(), kind: .shared, group: group.room, groupName: group.name,
                             person: "@\(job.author)", title: job.title, window: job.window,
                             sent: FreeBusy.describe(free: free, window: job.window)))
        if var board = agentBoards[group.room], let own = ownUsername {
            board.apply(post, from: own, at: Date())
            agentBoards[group.room] = board
        }
    }

    func reply(_ id: UUID, busy: [DateInterval], within window: DateInterval) -> AgentPost {
        var merged = FreeBusy.merged(busy, within: window)
        if merged.count > AgentPost.maxSpans, let last = merged.last {
            let index = AgentPost.maxSpans - 1
            merged.replaceSubrange(index..., with: [DateInterval(start: merged[index].start, end: last.end)])
        }
        let spans = merged
            .map { AgentPost.Span(start: $0.start, end: $0.end) }
        return AgentPost(kind: .fbReply, id: id, busy: Array(spans))
    }

    // One addressed event per person gives each send its own result. A missing receipt is not a rejection.
    private func deliverRequest(_ request: AgentPost, in group: Group, needsInitialPost: Bool = false) async throws {
        _ = try request.encoded()
        guard let id = request.id, let people = request.to else { throw SharedRoomError.notAllowed }
        var sent = false
        var unknown = false
        var firstError: (any Error)?
        for name in people {
            var post = request
            post.to = [name]
            do {
                try await postAgent(post, in: group)
                sent = true
            } catch SharedRoomError.failed(let reason) {
                failedAgentRequests[group.room, default: [:]][id, default: [:]][name] = post
                firstError = SharedRoomError.failed(reason)
            } catch SharedRoomError.deliveryUnknown {
                // Kept with the ones to try again until the room shows it arrived, so nobody drops out unseen.
                failedAgentRequests[group.room, default: [:]][id, default: [:]][name] = post
                unknown = true
                firstError = SharedRoomError.deliveryUnknown
            } catch {
                firstError = error
                notice = Self.describe(error)
            }
        }
        if !sent, let firstError, needsInitialPost || unknown || failedAgentRequests[group.room]?[id]?.count != people.count {
            failedAgentRequests[group.room]?[id] = nil
            throw firstError
        }
    }

    func deliveryFailed(_ id: UUID, to name: String, in group: Group) -> Bool {
        guard failedAgentRequests[group.room]?[id]?[name] != nil, let board = agentBoards[group.room] else { return false }
        if let job = board.jobs[id] {
            return job.author == ownUsername && job.isOpen(at: .now) && waitingOn(job).contains(name)
        }
        guard let job = board.updates[id] else { return false }
        return job.author == ownUsername && job.isOpen(at: .now) && job.waiting.contains(name)
    }

    func retryRequest(_ id: UUID, to name: String, in shown: Group) async throws {
        guard let group = group(shown.room), deliveryFailed(id, to: name, in: group),
              let role = group.role(of: name), role >= .member, agentsAvailable(in: group),
              let post = failedAgentRequests[group.room]?[id]?.removeValue(forKey: name) else {
            throw SharedRoomError.notAllowed
        }
        do {
            try await postAgent(post, in: group)
            await reloadAgents(in: group)
        } catch {
            let unknown = if case .deliveryUnknown = error as? SharedRoomError { true } else { false }
            let failed = if case .failed = error as? SharedRoomError { true } else { false }
            if unknown || failed {
                failedAgentRequests[group.room, default: [:]][id, default: [:]][name] = post
            }
            throw error
        }
    }

    func postAgent(_ post: AgentPost, in group: Group) async throws {
        guard !closed, let channel = channels(of: group).first(where: { $0.kind == .calendar }),
              rooms.membership(in: group.room) == .joined, rooms.membership(in: channel.room) == .joined else {
            throw SharedRoomError.notAllowed
        }
        try await rooms.post(post.encoded(), to: channel.room)
    }

    func reloadAgents(in group: Group) async {
        #if DEBUG
        if holdsSampleBoards { return }
        #endif
        if let fresh = try? await calendar(in: group) { calendars[group.room] = fresh }
    }

    private func record(_ entry: AgentActivity) {
        agentActivity = Array(([entry] + agentActivity).prefix(AgentLocalStore.activityLimit))
        agentStore.saveActivity(agentActivity)
        onAgentActivity?(entry)
    }
}

struct GroupAskReview: Identifiable {
    enum Screen {
        case time(AgentDraft)
        case overlap(UUID)
        case update(Set<String>, String)
        case sources(String)
    }
    let id = UUID()
    let room: String
    let screen: Screen
}

extension GroupsModel {
    /// Whether Ask Totality is on in this group and can answer here.
    public func canAsk(in group: Group) -> Bool {
        !closed && !stale.contains(group.room) && agentsAvailable(in: group) && askOn.contains(group.room) && showAskReview != nil
    }

    private func reviewGroup(_ name: String) -> Group? {
        let matches = groups.filter { $0.room == name || $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        guard matches.count == 1, let group = matches.first, canAsk(in: group), askReview == nil else { return nil }
        return group
    }

    private func review(_ screen: GroupAskReview.Screen, in group: Group) -> Bool {
        askReview = GroupAskReview(room: group.room, screen: screen)
        showAskReview?(group.room)
        return true
    }

    static func participants(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet(charactersIn: ",; ").union(.newlines))
            .filter { !$0.isEmpty && $0 != "and" }.map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 })
    }

    private func membersForReview(_ text: String, in group: Group) -> Set<String>? {
        let names = Self.participants(text)
        let available = group.members.filter { !$0.isInvited && $0.role >= .member && $0.username != ownUsername }
        guard names.isSubset(of: available.map { $0.username.lowercased() }), names.count <= AgentPost.maxPeople else { return nil }
        return names
    }

    public func findGroupTime(group name: String, people: String, when: String) -> Bool {
        guard let group = reviewGroup(name), let names = membersForReview(people, in: group) else { return false }
        let calendar = Calendar.current
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        let match = detector?.firstMatch(in: when, range: NSRange(when.startIndex..., in: when))
        let date = ISO8601DateFormatter().date(from: when) ?? match?.date
        if let date, !names.isEmpty {
            let matches = agentJobs(in: group).filter { job in
                job.isOpen(at: Date()) && job.invited == nil && Set(job.to) == names &&
                    calendar.isDate(job.start, inSameDayAs: date) && opening(for: job) != nil &&
                    (skippedAgentPeople[job.id] ?? []).isEmpty
            }
            if matches.count == 1, let job = matches.first {
                return review(.overlap(job.id), in: group)
            }
        }
        let day = date ?? calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        let hasClock = when.lowercased().firstMatch(of: /\d(:\d\d|\s*[ap]m\b)|\b(noon|midnight)\b/) != nil
        let start = hasClock ? day : calendar.date(bySettingHour: 13, minute: 0, second: 0, of: day) ?? day
        let duration = match?.duration ?? 0
        let end = start.addingTimeInterval(duration > 0 && duration < 86400 ? duration : 14400)
        return review(.time(AgentDraft(title: when.isEmpty ? "Find a time" : when, people: names,
                                       day: day, from: start, to: end, minutes: 30)), in: group)
    }

    public func requestGroupUpdate(group name: String, person: String, text: String) -> Bool {
        guard let group = reviewGroup(name), let names = membersForReview(person, in: group),
              names.count == 1, !text.isEmpty else { return false }
        return review(.update(names, text), in: group)
    }

    public func askGroupSources(group name: String, question: String) -> Bool {
        guard let group = reviewGroup(name) else { return false }
        return review(.sources(question), in: group)
    }
}

/// The invitation a finished search sends, which the person can change before approving it (approved mockup
/// X74). Changing it asks nobody anything again.
public struct AgentInviteDraft: Equatable, Sendable {
    public var title: String
    public var start: Date
    public var end: Date
    public var place = ""
    public var note = ""

    public static let maxTitle = 120
    public static let maxPlace = 200
    public static let maxNote = 1_000

    public init(title: String, slot: DateInterval) {
        self.title = title
        start = slot.start
        end = slot.end
    }

    public var slot: DateInterval { DateInterval(start: start, end: max(start, end)) }

    public func isReady(at now: Date) -> Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && start > now && end > start
    }

    var cleanTitle: String { clean(title, Self.maxTitle) }
    var minutes: Int { max(1, Int(end.timeIntervalSince(start) / 60)) }

    private func clean(_ text: String, _ limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }

    /// Laid out as an event shared from Calendar is, so Add to Calendar can read the name, time and place back.
    func message(group: String) -> String {
        let day = start.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
        let zone = EventMessageText.zone(.current, from: start, to: end)
        let note = clean(note, Self.maxNote)
        return ["Invitation (\(EventMessageText.line(group))): \(EventMessageText.line(cleanTitle))", day, "\(AgentText.hours(slot)) (\(zone))",
                EventMessageText.line(clean(place, Self.maxPlace)), note.isEmpty ? "" : "Note: \(note)"].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
