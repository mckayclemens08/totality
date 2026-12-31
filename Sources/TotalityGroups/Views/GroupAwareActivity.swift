import SwiftUI
import TotalityCore
import TotalityUI

/// Only the events already in the encrypted room, while its admin has Activity open.
struct JoinActivity: Sendable, Equatable {
    enum Decision: Sendable, Equatable { case asked(by: String), admitted, declined }
    let id: String
    let date: Date
    let username: String
    let decision: Decision

    static func read(_ history: SharedRoomHistory, room: String, viewer: String) -> [Self] {
        var rows: [Self] = []
        guard let group = Group.replay(history, room: room, knownRemoved: [], joining: { rows.append($0) }),
              !group.listingIncomplete, !group.roles.isIncomplete, group.role(of: viewer)?.manages == true else { return [] }
        return rows.sorted { $0.date > $1.date }
    }

    @MainActor func entry(in group: Group, faces: (any PeopleFaces)?) -> ActivityLog.Entry {
        let person = personName(username, faces)
        let title: String
        switch decision {
        case .asked(let by):
            title = by.lowercased() == username ? "\(person) asked to join" : "\(personName(by, faces)) asked for \(person) to join"
        case .admitted: title = "\(person) was let in"
        case .declined: title = "Request for \(person) turned down"
        }
        let kind = "groups.joinDecision"
        return ActivityLog.Entry(id: kind + ":" + id, module: .groups, kind: kind, title: title, body: group.name,
                                 target: NotificationTarget(module: .groups, kind: kind, item: group.room),
                                 date: date, read: true, isPrivate: true, person: username)
    }
}

public struct GroupAwareActivity: View {
    let model: GroupsModel?
    let room: String?
    let onOpen: (ActivityLog.Entry) -> Void
    let onClose: () -> Void
    @Environment(\.peopleFaces) private var faces
    private struct Scope: Equatable {
        let room: String
        let viewer: String
        let model: ObjectIdentifier
    }
    @State private var loaded: Scope?
    @State private var rows: [JoinActivity] = []

    public init(model: GroupsModel?, room: String?, onOpen: @escaping (ActivityLog.Entry) -> Void, onClose: @escaping () -> Void) {
        self.model = model
        self.room = room
        self.onOpen = onOpen
        self.onClose = onClose
    }

    private var managed: Group? {
        guard let room, let model, !model.closed, let live = model.group(room), live.room == room,
              !model.stale.contains(room), model.ownRole(in: live)?.manages == true else { return nil }
        return live
    }

    private var scope: Scope? {
        guard let model, let live = managed, let viewer = model.ownUsername else { return nil }
        return Scope(room: live.room, viewer: viewer, model: ObjectIdentifier(model))
    }

    private var entries: [ActivityLog.Entry] {
        guard let loaded, loaded == scope, let live = managed else { return [] }
        return rows.map { $0.entry(in: live, faces: faces) }
    }

    public var body: some View {
        ActivityView(transient: entries, backTitle: "Back",
                     onOpen: { entry in
                         if entry.kind == "groups.joinDecision" { onClose() }
                         else { onOpen(entry) }
                     }, onClose: onClose)
            .task(id: scope) {
                loaded = nil
                rows = []
                guard let model, let live = managed, let current = scope, let viewer = model.ownUsername,
                      let history = try? await model.rooms.historyForAccessCheck(of: live.room) else { return }
                let results = await Task.detached {
                    JoinActivity.read(history, room: live.room, viewer: viewer)
                }.value
                guard !Task.isCancelled, current == scope,
                      let members = try? await model.rooms.freshMembers(of: live.room),
                      members.contains(where: { !$0.isInvited && $0.username.lowercased() == viewer.lowercased() && $0.level >= GroupRole.manageLevel }),
                      !Task.isCancelled, current == scope else { return }
                rows = results
                loaded = current
            }
    }
}
