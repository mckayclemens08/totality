import Foundation
import TotalityCore

/// One change to a shared list, as it travels inside the list's end-to-end encrypted room (step 6). Who
/// sent it is never read from here: the room says, and the sender's role at that point decides whether
/// it counts.
public struct SharedPost: Codable, Sendable, Equatable {
    public static let version = 1
    /// The longest comment kept, in characters.
    public static let commentLimit = 4000
    /// The largest part of a copy, in bytes. A Matrix event holds 64 KB, sealed.
    public static let byteLimit = 30_000

    public enum Kind: String, Codable, Sendable {
        /// The list itself: name, kind, headings, deadline.
        case list
        /// A task, whole, with its per-part edit times so it merges like a task synced between devices.
        case task
        case removeTask
        case comment
        /// From someone who joined later and cannot read earlier events yet.
        case askForCopy
        /// Full list state posted by an editor/admin for late joiners.
        case snapshot
        /// The owner deleted the list for everyone.
        case closeList
    }

    /// Who a task is given to, and when that was decided.
    public struct Assignment: Codable, Sendable, Equatable {
        /// A handle, or nil for unassigned.
        public var username: String?
        public var at: Date

        public init(username: String?, at: Date) {
            self.username = username
            self.at = at
        }
    }

    public var v: Int
    public var kind: Kind
    public var list: TaskList?
    public var task: TaskItem?
    public var assignment: Assignment?
    public var taskID: UUID?
    public var text: String?
    public var snapshotTasks: [SharedTask]?
    public var snapshotComments: [SharedComment]?
    public var copy: CopyPart?

    public init(
        kind: Kind, list: TaskList? = nil, task: TaskItem? = nil, assignment: Assignment? = nil, taskID: UUID? = nil,
        text: String? = nil, snapshotTasks: [SharedTask]? = nil, snapshotComments: [SharedComment]? = nil
    ) {
        v = Self.version
        self.kind = kind
        self.list = list
        self.task = task
        self.assignment = assignment
        self.taskID = taskID
        self.text = text
        self.snapshotTasks = snapshotTasks
        self.snapshotComments = snapshotComments
    }

    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = .sortedKeys
        // Linked items are each person's own: their titles name private mail, chats and documents.
        var outgoing = self
        outgoing.task?.links = []
        outgoing.snapshotTasks = snapshotTasks?.map { var item = $0; item.task.links = []; return item }
        return String(decoding: try encoder.encode(outgoing), as: UTF8.self)
    }

    /// Nil for anything that isn't a post this version can read.
    public static func decode(_ body: String) -> SharedPost? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let post = try? decoder.decode(SharedPost.self, from: Data(body.utf8)), post.v >= 1 else { return nil }
        return post
    }
}

/// A task in a shared list, with who it's given to.
public struct SharedTask: Codable, Sendable, Equatable, Identifiable {
    public var task: TaskItem
    /// As last set. Whether it still stands depends on who is in the list now: see `SharedListState.assignee(of:)`.
    public var assignee: String?
    public var assignedAt: Date
    /// Who gave it, from the room, never from the post.
    public var assignedBy: String?
    /// Who added it.
    public var addedBy: String
    public var removed = false

    public var id: UUID { task.id }
}

public struct SharedComment: Codable, Sendable, Equatable, Identifiable {
    /// The room's ID for the post.
    public let id: String
    public let taskID: UUID
    public let author: String
    public let date: Date
    public let text: String
}

/// One line of what happened, such as "Eli ticked off …".
public struct SharedActivity: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case added, ticked, unticked, dated, removed
        case assigned(to: String?)
    }

    public let id: String
    public let taskID: UUID
    public let actor: String
    public let date: Date
    public let kind: Kind
}

/// A shared list as its room's history makes it. Every device builds the same state from the same
/// history, so nothing about it is stored outside the room.
public struct SharedListState: Sendable, Equatable, Identifiable {
    public let room: String
    /// Nil until the list's first post has been read.
    public private(set) var list: TaskList?
    public private(set) var tasks: [UUID: SharedTask] = [:]
    public private(set) var comments: [SharedComment] = []
    public private(set) var activity: [SharedActivity] = []
    public private(set) var members: [SharedRoomMember] = []
    /// The list's initial post or a snapshot has been read.
    public private(set) var isComplete = false
    /// People who asked for a copy and haven't received a snapshot since.
    public private(set) var waitingForCopy: Set<String> = []
    /// The owner deleted it for everyone.
    public private(set) var isClosed = false
    /// Posts this device couldn't open, such as ones from before it joined.
    public private(set) var unreadable = 0
    /// Something couldn't be opened, or didn't load, and no whole copy has come since: this may be missing
    /// changes others see.
    public private(set) var hasGap = false
    private var copies = CopyTracker()
    /// Posts dropped because their sender wasn't allowed to make them.
    public private(set) var refused = 0
    public let isEncrypted: Bool
    /// Everyone's role as the history goes, by handle.
    private var roles: [String: Int] = [:]

    public var id: String { room }

    public init(room: String, isEncrypted: Bool = true) {
        self.room = room
        self.isEncrypted = isEncrypted
    }

    /// The list as its room's history makes it, oldest post first.
    public static func build(room: String, history: SharedRoomHistory) -> SharedListState {
        var state = SharedListState(room: room, isEncrypted: history.isEncrypted)
        state.hasGap = !history.reachedStart
        for event in history.events { state.apply(event) }
        state.members = history.members
        return state
    }

    public mutating func apply(_ event: SharedRoomEvent) {
        switch event {
        case .roles(let levels):
            roles = levels
        case .unreadable:
            unreadable += 1
            hasGap = true
            copies.sawUnreadable()
        case .post(let id, let sender, let date, let body):
            guard let post = SharedPost.decode(body) else { return }
            if !apply(post, id: id, sender: sender, date: date) { refused += 1 }
        }
    }

    /// The sender's role at this point in the history.
    /// The server drops whoever holds the room's default level from its list, and lets only people in the room
    /// post, so anyone unlisted is a viewer.
    public func role(of username: String) -> SharedRole {
        SharedRole(powerLevel: roles[username] ?? 0)
    }

    /// Applies one post, if its sender may make it. Returns whether it counted.
    @discardableResult
    public mutating func apply(_ post: SharedPost, id: String, sender: String, date: Date) -> Bool {
        guard !isClosed else { return false }
        let role = self.role(of: sender)
        switch post.kind {
        case .list:
            guard role.canEdit, var incoming = post.list else { return false }
            // A shared list stands alone: it sits in nobody's area.
            incoming.areaID = nil
            guard incoming.kind != .smart else { return false }
            if let current = list {
                // The ID is fixed by the first post, so a later one can't swap in another list.
                guard incoming.id == current.id else { return false }
                if incoming.updatedAt > current.updatedAt { list = incoming }
            } else {
                list = incoming
            }
            isComplete = true
            return true

        case .task:
            guard role.canEdit, var incoming = post.task, let list else { return false }
            incoming.listID = list.id
            if let heading = incoming.headingID, !list.headings.contains(where: { $0.id == heading }) { incoming.headingID = nil }
            // Reminders and snoozes are each person's own, so they never travel in a shared list.
            incoming.reminders = []
            incoming.nagging = nil
            incoming.snoozedUntil = nil
            incoming.links = []
            if var existing = tasks[incoming.id] {
                guard !existing.removed else { return false }
                let before = existing
                existing.task = existing.task.merged(with: incoming)
                take(post.assignment, into: &existing, sender: sender)
                tasks[incoming.id] = existing
                note(before: before, after: existing, id: id, actor: sender, date: date)
            } else {
                var added = SharedTask(task: incoming, assignee: nil, assignedAt: .distantPast, assignedBy: nil, addedBy: sender)
                take(post.assignment, into: &added, sender: sender)
                tasks[incoming.id] = added
                activity.append(SharedActivity(id: id, taskID: incoming.id, actor: sender, date: date, kind: .added))
                if added.assignee != nil {
                    activity.append(SharedActivity(id: id + ".a", taskID: incoming.id, actor: sender, date: date, kind: .assigned(to: added.assignee)))
                }
            }
            return true

        case .removeTask:
            guard role.canEdit, let taskID = post.taskID, tasks[taskID] != nil else { return false }
            // Removed wins over any later edit, so a list never brings back what someone removed.
            tasks[taskID]?.removed = true
            activity.append(SharedActivity(id: id, taskID: taskID, actor: sender, date: date, kind: .removed))
            return true

        case .comment:
            guard let taskID = post.taskID, let task = tasks[taskID], !task.removed,
                  let text = post.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
            else { return false }
            comments.append(SharedComment(id: id, taskID: taskID, author: sender, date: date, text: String(text.prefix(SharedPost.commentLimit))))
            return true

        case .askForCopy:
            waitingForCopy.insert(sender)
            return true

        case .snapshot:
            guard role.canEdit, var incoming = post.list else { return false }
            incoming.areaID = nil
            guard incoming.kind != .smart else { return false }
            if let current = list {
                guard incoming.id == current.id else { return false }
                if incoming.updatedAt > current.updatedAt { list = incoming }
            } else {
                list = incoming
            }
            for snap in post.snapshotTasks ?? [] {
                var item = snap
                item.task.listID = incoming.id
                item.task.reminders = []
                item.task.nagging = nil
                item.task.snoozedUntil = nil
                item.task.links = []
                if var existing = tasks[item.id] {
                    if !existing.removed {
                        existing.task = existing.task.merged(with: item.task)
                        if item.removed { existing.removed = true }
                        if item.assignedAt > existing.assignedAt
                            || (item.assignedAt == existing.assignedAt && (item.assignee ?? "") > (existing.assignee ?? "")) {
                            existing.assignee = item.assignee
                            existing.assignedAt = item.assignedAt
                            existing.assignedBy = item.assignedBy
                        }
                        tasks[item.id] = existing
                    }
                } else {
                    tasks[item.id] = item
                }
            }
            var seenComments = Set(comments.map(\.id))
            for comment in post.snapshotComments ?? [] where seenComments.insert(comment.id).inserted {
                if let task = tasks[comment.taskID], !task.removed {
                    comments.append(comment)
                }
            }
            // Answered once the last part is sent. Someone who missed a part asks again.
            if post.copy?.isLast != false { waitingForCopy = [] }
            switch copies.take(post.copy) {
            case .partial: break
            case .whole:
                isComplete = true
                hasGap = false
            case .wholeWithGap:
                isComplete = true
            }
            return true

        case .closeList:
            guard role == .owner else { return false }
            isClosed = true
            return true
        }
    }

    /// The whole list as one post or more, for someone who can't open what came before they were asked in.
    /// Tasks go before the comments on them, since a comment only counts on a task already there.
    public func snapshotPosts(withComments: Bool = true) throws -> [String] {
        guard let list else { return [] }
        var parts: [SharedPost] = []
        var current = SharedPost(kind: .snapshot, list: list, snapshotTasks: [], snapshotComments: [])
        var size = try current.encoded().utf8.count
        let empty = (post: current, size: size)
        func take(_ bytes: Int, _ add: (inout SharedPost) -> Void) {
            if size + bytes > SharedPost.byteLimit, size > empty.size {
                parts.append(current)
                (current, size) = empty
            }
            add(&current)
            size += bytes
        }
        for task in tasks.values.sorted(by: { ($0.task.order, $0.id.uuidString) < ($1.task.order, $1.id.uuidString) }) {
            let alone = SharedPost(kind: .snapshot, snapshotTasks: [task])
            take(try alone.encoded().utf8.count) { $0.snapshotTasks?.append(task) }
        }
        for comment in withComments ? comments : [] {
            let alone = SharedPost(kind: .snapshot, snapshotComments: [comment])
            take(try alone.encoded().utf8.count) { $0.snapshotComments?.append(comment) }
        }
        parts.append(current)
        if parts.count > 1 {
            let id = UUID()
            for index in parts.indices { parts[index].copy = CopyPart(id: id, part: index + 1, of: parts.count) }
        }
        return try parts.map { try $0.encoded() }
    }

    /// Takes a newer assignment, if the person it names could edit at that point.
    private func take(_ assignment: SharedPost.Assignment?, into task: inout SharedTask, sender: String) {
        guard let assignment else { return }
        if let username = assignment.username {
            guard role(of: username).canEdit else { return }
        }
        let newer = assignment.at > task.assignedAt
            || (assignment.at == task.assignedAt && (assignment.username ?? "") > (task.assignee ?? ""))
        guard newer else { return }
        task.assignee = assignment.username
        task.assignedAt = assignment.at
        task.assignedBy = sender
    }

    private mutating func note(before: SharedTask, after: SharedTask, id: String, actor: String, date: Date) {
        if before.task.isCompleted != after.task.isCompleted {
            activity.append(SharedActivity(id: id + ".c", taskID: after.id, actor: actor, date: date, kind: after.task.isCompleted ? .ticked : .unticked))
        }
        if before.assignee != after.assignee {
            activity.append(SharedActivity(id: id + ".a", taskID: after.id, actor: actor, date: date, kind: .assigned(to: after.assignee)))
        }
        if before.task.when != after.task.when || before.task.deadline != after.task.deadline {
            activity.append(SharedActivity(id: id + ".d", taskID: after.id, actor: actor, date: date, kind: .dated))
        }
    }

    // MARK: Reading it

    /// Someone in the list now, joined or invited.
    public func member(_ username: String) -> SharedRoomMember? {
        members.first { $0.username == username }
    }

    public var owner: SharedRoomMember? {
        members.first { $0.role == .owner && !$0.isInvited }
    }

    /// Who a task is given to now. Someone who left, was removed or can only view no longer holds it, so
    /// their tasks go back to unassigned without anyone posting.
    public func assignee(of task: SharedTask) -> String? {
        guard let username = task.assignee, let member = member(username), member.role.canEdit else { return nil }
        return username
    }

    /// The tasks still in the list, by heading and order.
    public var liveTasks: [SharedTask] {
        tasks.values.filter { !$0.removed }.sorted { a, b in
            if a.task.order != b.task.order { return a.task.order < b.task.order }
            return a.task.createdAt < b.task.createdAt
        }
    }

    /// Tasks under no heading first, then each heading in order.
    public var sections: [(heading: TaskList.Heading?, tasks: [SharedTask])] {
        let live = liveTasks
        var result: [(heading: TaskList.Heading?, tasks: [SharedTask])] = []
        let loose = live.filter { $0.task.headingID == nil }
        if !loose.isEmpty || (list?.headings.isEmpty ?? true) { result.append((nil, loose)) }
        for heading in list?.headings ?? [] {
            result.append((heading, live.filter { $0.task.headingID == heading.id }))
        }
        return result
    }

    public func comments(on taskID: UUID) -> [SharedComment] {
        comments.filter { $0.taskID == taskID }
    }

    public func activity(on taskID: UUID) -> [SharedActivity] {
        activity.filter { $0.taskID == taskID && $0.kind != .added }
    }

    /// Open tasks given to `username`.
    public func assigned(to username: String) -> [SharedTask] {
        liveTasks.filter { !$0.task.isCompleted && assignee(of: $0) == username }
    }

    public var openCount: Int { liveTasks.filter { !$0.task.isCompleted }.count }
    public var displayName: String { list?.displayName ?? "Shared list" }
}

/// The changes a person can make to a shared list, as posts. Tasks and a group's list both make theirs
/// here, so they're the same list with the same rules.
extension SharedListState {
    public func addPost(_ title: String, heading: UUID? = nil, at now: Date) -> SharedPost? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let list else { return nil }
        let last = liveTasks.map(\.task.order).max() ?? 0
        let task = TaskItem(title: trimmed, place: .anytime, listID: list.id, headingID: heading, order: last + 1, createdAt: now)
        return SharedPost(kind: .task, task: task)
    }

    /// The task posted whole with its edit times, so it merges with anyone else's change. Nil when the task
    /// is gone or nothing changed.
    public func changePost(_ taskID: UUID, at now: Date, _ edit: (inout TaskItem) -> Void) -> SharedPost? {
        guard let shared = tasks[taskID], !shared.removed else { return nil }
        var edited = shared.task
        edit(&edited)
        guard edited != shared.task else { return nil }
        edited.noteChanges(from: shared.task, at: now)
        return SharedPost(kind: .task, task: edited)
    }

    /// Nil unless the person, if anyone, can edit.
    public func assignPost(_ taskID: UUID, to username: String?, at now: Date) -> SharedPost? {
        guard let shared = tasks[taskID], !shared.removed else { return nil }
        if let username, member(username)?.role.canEdit != true { return nil }
        return SharedPost(kind: .task, task: shared.task, assignment: .init(username: username, at: now))
    }

    public func renamePost(_ name: String, at now: Date) -> SharedPost? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var renamed = list, !trimmed.isEmpty, trimmed != renamed.name else { return nil }
        renamed.name = trimmed
        // Newer than what it replaces, even from a phone whose clock runs behind.
        renamed.updatedAt = max(now, renamed.updatedAt.addingTimeInterval(0.001))
        return SharedPost(kind: .list, list: renamed)
    }

    /// Drags a task onto another: above it when coming from below, below it when coming from above. Usually
    /// one post; where the orders leave no room between two, the section is numbered again.
    public func movePosts(_ taskID: UUID, onto targetID: UUID, at now: Date) -> [SharedPost] {
        guard taskID != targetID, let moved = tasks[taskID], !moved.removed,
              let target = tasks[targetID], !target.removed else { return [] }
        let heading = target.task.headingID
        var section = liveTasks.filter { $0.task.headingID == heading }
        let from = section.firstIndex { $0.id == taskID }
        guard let onto = section.firstIndex(where: { $0.id == targetID }) else { return [] }
        let downward = from.map { $0 < onto } ?? false
        section.removeAll { $0.id == taskID }
        guard let at = section.firstIndex(where: { $0.id == targetID }) else { return [] }
        let index = downward ? at + 1 : at
        let above = index > 0 ? section[index - 1].task.order : nil
        let below = index < section.count ? section[index].task.order : nil
        let order: Double? = switch (above, below) {
        case let (a?, b?): a < b && (a + b) / 2 > a && (a + b) / 2 < b ? (a + b) / 2 : nil
        case let (a?, nil): a + 1
        case let (nil, b?): b - 1
        default: nil
        }
        if let order {
            return [changePost(taskID, at: now) { $0.order = order; $0.headingID = heading }].compactMap { $0 }
        }
        section.insert(moved, at: index)
        return section.enumerated().compactMap { number, item in
            changePost(item.id, at: now) { $0.order = Double(number + 1); $0.headingID = heading }
        }
    }

    /// Shows what was just sent, before the room sends it back.
    mutating func showSent(_ post: SharedPost, by sender: String = "You") {
        switch post.kind {
        case .list: list = post.list ?? list
        case .removeTask:
            if let id = post.taskID { tasks[id]?.removed = true }
        case .task:
            guard let task = post.task else { return }
            var shown = tasks[task.id] ?? SharedTask(task: task, assignee: nil, assignedAt: .distantPast, assignedBy: nil, addedBy: sender)
            shown.task = task
            if let assignment = post.assignment {
                shown.assignee = assignment.username
                shown.assignedAt = assignment.at
            }
            tasks[task.id] = shown
        default: break
        }
    }
}
