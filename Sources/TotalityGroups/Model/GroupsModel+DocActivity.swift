import Foundation
import TotalityCore

extension GroupsModel {
    nonisolated public static let docAccessKind = NotificationKind(module: .groups, key: "docAccess", name: "Doc access", detail: "")

    /// The kind of a target that opens a doc someone asked for, and of one that opens an answer to a request.
    nonisolated public static let docRequestTarget = "docRequest"
    nonisolated public static let docAnswerTarget = "docAnswer"

    /// Moves when a private request or answer arrives.
    public var docAccessRevision: UUID { privateMessageRevision }

    /// Requests waiting on this person and answers to their own, for Activity. A doc is never named here:
    /// someone who was told no must not learn its title, and Activity keeps what it's given.
    public func docAccessNotes(owner: String) async -> [AppNotification] {
        var notes: [AppNotification] = []
        for group in groups {
            func note(_ id: String, _ title: String, kind: String, item: String, date: Date) {
                notes.append(AppNotification(
                    id: "groups.docAccess:" + id, kind: Self.docAccessKind, title: title, body: group.name, thread: "groups.docAccess",
                    target: NotificationTarget(module: .groups, kind: kind, item: item, owner: owner, event: group.room),
                    date: date
                ))
            }
            for request in await reviewableRequests(in: group) {
                note(request.id.uuidString, "@\(request.username) asked for access", kind: Self.docRequestTarget, item: request.room, date: request.date)
            }
            for answer in await ownDocAnswers(in: group) {
                note("\(answer.room):\(answer.approved):\(Int(answer.date.timeIntervalSince1970))",
                     answer.approved ? "@\(answer.by) gave you access" : "@\(answer.by) declined your request",
                     kind: Self.docAnswerTarget, item: answer.room, date: answer.date)
            }
        }
        return notes
    }

    /// Opens what an Activity row or alert points at.
    public func openDocAccess(_ target: NotificationTarget) {
        guard let room = target.event.map(latestRoom), let group = group(room) else { return }
        if target.kind == Self.docRequestTarget {
            openingDocAccess = target.item
            openingDoc = target.item
        } else if docs(of: group).contains(where: { $0.room == target.item }) {
            openingDoc = target.item
        } else {
            // Not theirs to open: the link's sheet says where the request stands.
            linkedDoc = GroupDocLink(group: room, doc: target.item)
        }
    }
}
