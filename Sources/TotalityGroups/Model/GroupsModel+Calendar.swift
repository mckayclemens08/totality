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
            let replies = agentStore.privateReplies().merging(localPrivateReplies) { _, mem in mem }
            for (id, text) in replies where board.updates[id] != nil {
                board.updates[id]?.answers[own] = text
            }
        }
        let invites = agentStore.privateInvites().merging(localPrivateInvites) { _, mem in mem }
        for (id, slot) in invites where board.jobs[id] != nil && board.jobs[id]?.invited == nil {
            board.jobs[id]?.invited = slot
        }
        agentBoards[group.room] = board
        return GroupCalendar.reading(history)
    }

    func send(_ post: CalendarPost, in shown: Group) async throws {
        guard !closed, let group = group(shown.room), let role = ownRole(in: group), role >= .member,
              let channel = channels(of: group).first(where: { $0.kind == .calendar }),
              rooms.membership(in: group.room) == .joined, rooms.membership(in: channel.room) == .joined,
              let current = calendars[group.room] else { throw SharedRoomError.notAllowed }
        if let id = post.id, post.kind == .cancel || current.items[id] != nil {
            guard let item = current.items[id], role.manages || item.author == ownUsername else {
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
        closed = true
        poolTopUpTask?.cancel()
        poolTopUpTask = nil
        for task in docUploadTasks.values { task.cancel() }
        docUploadTasks.removeAll()
        docsLoadState.removeAll()
        docUploadState.removeAll()
        pendingIncompleteDocs.removeAll()
        clearGroupNames()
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
                plan.append(PlannedReminder(id: "groupCalendar.\(layer.id).\(item.id)", fireDate: fire,
                                            title: layer.name, body: title, openItem: nil))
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
