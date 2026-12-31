import Foundation
import TotalityCore

/// A hiking record as it travels in a group's own room. It goes out under the word apps already in use keep
/// quiet about, "availability", which in this room they can't read: no message, unread mark or alert comes of it.
struct HikingRecordPost: Codable {
    var v = 1
    var kind = "availability"
    var hikingRecord: HikingRecord

    static func decode(_ body: String) -> HikingRecord? {
        guard body.utf8.count <= 1_000, let post = try? JSONDecoder().decode(Self.self, from: Data(body.utf8)),
              post.v == 1, post.kind == "availability", post.hikingRecord.isPossible else { return nil }
        return post.hikingRecord
    }

    func encoded() throws -> String {
        guard hikingRecord.isPossible else { throw SharedRoomError.failed("Those figures can’t be sent.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    /// Each person's latest record, counted only from its own sender while they're a member of the group.
    static func reading(_ history: SharedRoomHistory) -> [String: HikingRecord] {
        guard history.isEncrypted else { return [:] }
        func isMember(_ level: Int) -> Bool { GroupRole(level: level).map { $0 >= .member } == true }
        var levels: [String: Int] = [:]
        var records: [String: HikingRecord] = [:]
        for event in history.events {
            switch event {
            case .roles(let now): levels = now
            case .unreadable: continue
            case .post(_, let sender, _, let body):
                guard isMember(levels[sender] ?? 0), let record = decode(body) else { continue }
                records[sender.lowercased()] = record
            }
        }
        let here = Set(history.members.filter { !$0.isInvited && isMember($0.level) }.map { $0.username.lowercased() })
        return records.filter { here.contains($0.key) }
    }
}

extension GroupsModel: GroupHiking {
    public func hikingGroups() async -> [HikingGroup]? {
        if phase != .ready { await load() }
        guard phase == .ready, let own = ownUsername?.lowercased() else { return nil }
        var found: [HikingGroup] = []
        for group in groups where !isSaved(group) {
            guard let history = try? await rooms.history(of: group.room) else { return nil }
            let people = Set(group.members.filter { !$0.isInvited }.map { $0.username.lowercased() })
            let calendar = channels(of: group).first { $0.kind == .calendar }
            let member = ownRole(in: group).map { $0 >= .member } == true
            found.append(HikingGroup(room: group.room, name: group.name, people: people, me: own,
                                     records: HikingRecordPost.reading(history),
                                     canAddEvents: member && calendar.map { canPost(in: $0, of: group) } == true))
        }
        return found
    }

    public func postHikingRecord(_ record: HikingRecord, to room: String) async throws {
        guard !closed, let group = group(room), ownRole(in: group).map({ $0 >= .member }) == true,
              rooms.membership(in: room) == .joined else { throw SharedRoomError.notAllowed }
        try await rooms.post(HikingRecordPost(hikingRecord: record).encoded(), to: room)
    }

    /// Before leaving: takes back what was shared. Someone who has left doesn't count anyway.
    func withdrawHikingRecord(from group: Group) async {
        guard let own = ownUsername?.lowercased(), let history = try? await rooms.history(of: group.room),
              HikingRecordPost.reading(history)[own]?.isEmpty == false else { return }
        try? await postHikingRecord(.empty, to: group.room)
    }

    public func makeGroupEvent(_ plan: EventPlan, id: UUID, in room: String) async throws {
        guard let group = group(room) else { throw SharedRoomError.notAllowed }
        let fresh = try await calendar(in: group)
        calendars[room] = fresh
        guard fresh.items[id] == nil else { return }
        let place = String(plan.location.prefix(255))
        try await send(CalendarPost(kind: .event, id: id, title: String(plan.title.prefix(120)), start: plan.start, end: plan.end,
                                    allDay: false, place: place.isEmpty ? nil : place, askAnswers: true), in: group)
    }
}
