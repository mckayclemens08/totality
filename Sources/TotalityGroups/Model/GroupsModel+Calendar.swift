import Foundation
import TotalityCore

extension GroupsModel: GroupEventSource {
    func calendar(in group: Group) async throws -> GroupCalendar {
        guard !closed, let role = ownRole(in: group), role >= .member,
              let channel = channels(of: group).first(where: { $0.kind == .calendar }) else {
            throw SharedRoomError.notAllowed
        }
        let history = try await rooms.history(of: channel.room)
        guard history.isEncrypted else { throw SharedRoomError.notEncrypted }
        guard !closed, rooms.membership(in: channel.room) == .joined,
              rooms.membership(in: group.room) == .joined else { throw SharedRoomError.notAllowed }
        var board = AgentBoard.reading(history)
        if let own = ownUsername {
            for (id, failed) in failedAgentRequests[group.room] ?? [:] {
                for (name, post) in failed {
                    if board.jobs[id]?.to.contains(name) == true || board.updates[id]?.to.contains(name) == true {
                        failedAgentRequests[group.room]?[id]?[name] = nil
                    } else if post.end.map({ $0 > Date() }) == true {
                        board.apply(post, from: own, at: Date())
                    }
                }
            }
            let hasRequests = !board.jobs.isEmpty || !board.updates.isEmpty
            let privateEvents = hasRequests ? await rooms.privateEvents(in: group) : []
            for event in privateEvents {
                guard case .post(_, let sender, let date, let body) = event,
                      let post = AgentPost.decode(body), let id = post.id else { continue }
                if post.kind == .upReply, let job = board.updates[id], date >= job.created,
                   job.author == own || sender == own {
                    board.apply(post, from: sender, at: date)
                } else if post.kind == .fbDone, let job = board.jobs[id], date >= job.created,
                          job.author == sender, post.title != nil, post.minutes != nil,
                          let recipients = post.to, Set(recipients).isSubset(of: Set(job.to)),
                          sender == own || recipients.contains(own) {
                    board.apply(post, from: sender, at: date)
                }
            }
            guard !Task.isCancelled, !closed, own == ownUsername, rooms.membership(in: group.room) == .joined,
                  rooms.membership(in: channel.room) == .joined else { throw SharedRoomError.notAllowed }
            let replies = agentStore.privateReplies().merging(localPrivateReplies) { _, mem in mem }
            for (id, text) in replies where board.updates[id]?.to.contains(own) == true {
                board.updates[id]?.answers[own] = text
            }
        }
        let invites = agentStore.privateInvites().merging(localPrivateInvites) { _, mem in mem }
        for (id, invite) in invites where board.jobs[id]?.author == ownUsername && board.jobs[id]?.invited == nil {
            invite.apply(to: &board.jobs[id])
        }
        agentBoards[group.room] = board
        return GroupCalendar.reading(history)
    }

    func send(_ post: CalendarPost, in shown: Group) async throws {
        guard !closed, let group = group(shown.room), let role = ownRole(in: group), role >= .member,
              let channel = channels(of: group).first(where: { $0.kind == .calendar }), canPost(in: channel, of: group),
              rooms.membership(in: group.room) == .joined, rooms.membership(in: channel.room) == .joined,
              let current = calendars[group.room] else { throw SharedRoomError.notAllowed }
        try checkNotCopying(group)
        if let id = post.id, post.kind == .cancel || current.items[id] != nil {
            // Asked of the room as it is now: what's on screen may be from before a change of role.
            let members = try await rooms.members(of: group.room)
            guard let item = current.items[id], let own = ownUsername,
                  let level = members.first(where: { $0.username == own })?.level,
                  let now = GroupRole(level: level), now >= .member, now.manages || item.author == own else {
                throw SharedRoomError.notAllowed
            }
        }
        guard post.kind != .contentSnapshot else { throw SharedRoomError.notAllowed }
        if post.kind == .rsvp {
            guard let id = post.event, current.items[id]?.post.askAnswers == true else {
                throw SharedRoomError.notAllowed
            }
        }
        try await rooms.post(post.encoded(), to: channel.room)
        if post.kind == .cancel, let id = post.id {
            await searchStorage?()?.removeItem(id, channel: channel.room, group: group.room)
        }
        await load()
    }

    public var groupLayers: [GroupLayer] {
        groups.compactMap { group in
            guard calendars[group.room] != nil else { return nil }
            return GroupLayer(id: group.room, name: group.name, visible: visibleLayers.contains(group.room))
        }
    }

    public func setVisible(_ visible: Bool, group: String) {
        guard calendars[group] != nil else { return }
        if visible { visibleLayers.insert(group) } else { visibleLayers.remove(group) }
        defaults?.set(Array(visibleLayers), forKey: "groups.visible")
    }

    public func groupEvents(from start: Date, to end: Date) -> [AgendaItem] {
        var events: [AgendaItem] = []
        for layer in groupLayers {
            guard let calendar = calendars[layer.id] else { continue }
            if layer.visible, let board = agentBoards[layer.id], let own = ownUsername {
                for job in board.jobs.values where !job.cancelled && (job.author == own || job.to.contains(own)) {
                    guard let slot = job.invitedSlot, slot.start < end, slot.end > start else { continue }
                    events.append(AgendaItem(id: "invite.\(layer.id).\(job.id)", title: job.inviteTitle ?? job.title,
                                             start: slot.start, end: slot.end, isAllDay: false))
                }
            }
            for item in calendar.items.values {
                let post = item.post
                guard layer.visible || item.answers[ownUsername ?? ""] == .going,
                      let begin = post.begins, let finish = post.ends, begin < end, finish > start,
                      let title = post.title else { continue }
                events.append(AgendaItem(id: "group.\(layer.id).\(item.id)", title: "\(title) · \(layer.name)",
                                         start: begin, end: finish, isAllDay: post.allDay == true))
            }
        }
        return events.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    public func openGroupChannel(_ ref: ContentRef, in room: String) -> Bool {
        guard !closed, ref.module == .messages, ref.kind == .post, case .room(let id, _) = ref.keyRef,
              let group = group(room), let openChannel,
              let channel = channels(of: group).first(where: { $0.kind == .text && $0.room == id }),
              rooms.membership(in: room) == .joined, rooms.membership(in: id) == .joined else { return false }
        openChannel(id, "#" + channel.name)
        return true
    }

    func forgetCalendars(_ rooms: Set<String>) {
        for room in rooms {
            calendars[room] = nil
            agentBoards[room] = nil
        }
        visibleLayers.subtract(rooms)
        mutedLayers.subtract(rooms)
        defaults?.set(Array(visibleLayers), forKey: "groups.visible")
        defaults?.set(Array(mutedLayers), forKey: "groups.muted")
    }

    public func closeCalendar() async {
        guard !closed else { return }
        endUploadReports()
        closed = true
        poolTopUpTask?.cancel()
        poolTopUpTask = nil
        handoverRetry?.cancel()
        docLevelsTask?.cancel()
        docLevelsTask = nil
        levelledDocs = [:]
        for task in docUploadTasks.values { task.cancel() }
        docUploadTasks.removeAll()
        docsLoadState.removeAll()
        docUploadState.removeAll()
        folderUploads.removeAll()
        for task in folderTasks.values { task.cancel() }
        folderTasks.removeAll()
        for task in docRemovalTasks.values { task.cancel() }
        docRemovalTasks.removeAll()
        docRemovals.removeAll()
        docsArriving.removeAll()
        readerUploads.removeAll()
        readerAdds.removeAll()
        pendingIncompleteDocs.removeAll()
        clearGroupNames()
        // A save already on its way lands before this returns, so signing out can erase it.
        restoringSaved?.cancel()
        await savingSaved?.value
        calendars = [:]
        wikis = [:]
        wikiFailures = []
        documentEditor = nil
        visibleLayers = []
        mutedLayers = []
        openReference = nil
        documents = nil
        askReview = nil
        showAskReview = nil
        modelSettings = nil
        await updateReminders()
    }

    func setReminders(_ enabled: Bool, group: String) async {
        if enabled, let scheduler, !(await scheduler.requestPermission()) {
            notice = "Allow notifications in Settings to get reminders."
            return
        }
        guard calendars[group] != nil else { return }
        if enabled { mutedLayers.remove(group) } else { mutedLayers.insert(group) }
        defaults?.set(Array(mutedLayers), forKey: "groups.muted")
        await updateReminders()
    }

    public func updateReminders() async {
        guard let scheduler else { return }
        let minute = NotificationHub.shared.preferences.calendarAlerts.allDayMinute
        var plan: [PlannedReminder] = []
        for layer in groupLayers where !mutedLayers.contains(layer.id) {
            guard let calendar = calendars[layer.id] else { continue }
            for item in calendar.items.values {
                let post = item.post
                guard let offset = post.remindMinutes, let start = post.begins, let title = post.title else { continue }
                let base = post.allDay == true
                    ? Calendar.current.date(byAdding: .minute, value: minute, to: Calendar.current.startOfDay(for: start)) ?? start
                    : start
                let fire = base.addingTimeInterval(-Double(offset) * 60)
                guard fire > .now else { continue }
                plan.append(PlannedReminder(
                    id: "groupCalendar.\(layer.id).\(item.id)", fireDate: fire,
                    title: layer.name, body: title,
                    openItem: "group:\(layer.id):\(item.id)-\(Int(start.timeIntervalSince1970))"
                ))
            }
        }
        plan.sort { ($0.fireDate, $0.id) < ($1.fireDate, $1.id) }
        // A cleanup waits for any in-flight additions, including on account teardown.
        let previous = reminderTask
        let task = Task {
            await previous?.value
            await scheduler.replace(with: plan)
        }
        reminderTask = task
        await task.value
    }
}
