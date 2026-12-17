import Foundation
import TotalityCore

// MARK: - Step 4: sources, waiting for replies

extension TasksModel {
    /// The Waiting list: open ones first, then those a reply ticked off today.
    public var waitingList: (open: [TaskItem], doneToday: [TaskItem]) {
        TaskConnections.waitingList(tasks, today: today, in: calendar)
    }

    public func waitingLine(for task: TaskItem) -> String? {
        TaskConnections.waitingLine(task, today: today, in: calendar)
    }

    /// Asks each watcher about the tasks waiting in it, and ticks off any that got a reply. It's quiet: the
    /// only sign is the Undo bar (decision 2).
    public func checkReplies() async {
        for watcher in replyWatchers {
            let asked = TaskConnections.questions(for: tasks, in: watcher.module)
            guard !asked.isEmpty else { continue }
            let replies = await watcher.replies(to: asked)
            for (task, reply) in TaskConnections.answered(tasks, in: watcher.module, by: replies) {
                await answer(task.id, by: reply)
            }
        }
    }

    /// Ticks off a waiting task because a reply came.
    func answer(_ id: UUID, by reply: Reply) async {
        let at = now
        await change(id) { task in
            task.source?.waiting?.repliedAt = reply.at
            task.recordMailReply(from: reply.mailOrigin)
        }
        guard await finish(id, at: max(at, reply.at)) else { return }
        guard let task = tasks.first(where: { $0.id == id }) else { return }
        let who = reply.from.trimmingCharacters(in: .whitespacesAndNewlines)
        showUndo(Completion(
            id: id, title: task.displayTitle,
            line: who.isEmpty ? "A reply came, so “\(task.displayTitle)” is done" : "\(who) replied, so the task is done"
        ))
    }

    /// Undo after a reply: the task waits again, from now, so the same reply doesn't tick it off again.
    func keepWaiting(_ id: UUID) async {
        guard tasks.first(where: { $0.id == id })?.source?.waiting != nil else { return }
        let at = now
        await change(id) { task in
            let replied = task.source?.waiting?.repliedAt ?? at
            task.source?.waiting = TaskSource.Waiting(since: max(at, replied))
        }
    }

    /// Opens where a task came from.
    public func openSource(of task: TaskItem) async {
        guard let source = task.source, let availability = await onOpenSource?(source) else { return }
        if source.module == .calendar, availability != .available {
            notice = availability == .missing
                ? "This event was deleted. The task is still here."
                : "This event couldn’t open. Check your calendar access or try again."
            return
        }
        switch availability {
        case .available: break
        case .unavailable: notice = "This source couldn’t open. Check your access or connection and try again."
        case .missing: notice = "This source is no longer available. The task is still here."
        }
    }

    /// Takes away a link whose source is gone. The task keeps its title (decision 6).
    public func removeSource(of id: UUID) async {
        await change(id) {
            if !$0.isAvailableToAsk { $0.cameFromCalendar = true }
            $0.source = nil
        }
    }
}

extension TasksModel {
    /// A task with a day and a time still ahead can ring as an alarm, through the Clock (issue 204).
    public func alarmOffer(for task: TaskItem) -> AlarmDraft? {
        guard alarmMaker != nil, !task.isCompleted, let day = task.when, let time = task.time else { return nil }
        let date = day.date(at: time, in: calendar)
        guard date > now else { return nil }
        return AlarmDraft(
            label: task.displayTitle, fireDate: date,
            source: TaskSource(module: .tasks, itemID: task.id.uuidString, title: task.displayTitle)
        )
    }
}

// MARK: - Linked items (app-wide screen 12)

extension TasksModel {
    /// Modules a link can open in.
    public static let linkableModules: Set<ModuleID> = [.mail, .messages, .reader, .photos, .tasks, .calendar, .contacts, .web, .social]

    public func canLink(_ hit: SearchHit, to task: TaskItem) -> Bool {
        Self.linkableModules.contains(hit.module)
            && !(hit.module == .tasks && hit.itemID == task.id.uuidString)
            && !task.links.contains { $0.module == hit.module && $0.itemID == hit.itemID }
            && task.links.count < TaskItem.linkLimit
    }

    /// Links a search result to the task. Only its title and where it lives are kept, sealed with the task.
    public func addLink(_ hit: SearchHit, to id: UUID) async {
        guard let task = tasks.first(where: { $0.id == id }), canLink(hit, to: task) else { return }
        let link = TaskSource(module: hit.module, itemID: hit.itemID, title: String(hit.title.prefix(300)),
                              detail: hit.detail.map { String($0.prefix(200)) }, date: hit.date)
        let saved = await change(id) { $0.links.append(link) }
        if !saved { notice = notice ?? "That link couldn't be saved on this device. Try again." }
    }

    public func removeLink(_ link: TaskSource, from id: UUID) async {
        await change(id) { task in
            // A calendar link keeps the task out of Ask even once it's gone, like a calendar source.
            if link.module == .calendar { task.cameFromCalendar = true }
            task.links.removeAll { $0.module == link.module && $0.itemID == link.itemID }
        }
    }

    public func linkAvailability(_ link: TaskSource) -> TaskSourceAvailability {
        sourceAvailability?(link) ?? .unavailable
    }

    /// Opens a linked item where it lives.
    public func openLink(_ link: TaskSource) async {
        guard let availability = await onOpenSource?(link) else { return }
        switch availability {
        case .available: break
        case .unavailable: notice = "This item couldn’t open. Check your access or connection and try again."
        case .missing: notice = "This item was removed or you lost access. You can remove the link."
        }
    }
}
