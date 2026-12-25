import TotalityCore

extension GroupsModel {
    var visibleGroups: [Group] {
        let visible = groups.filter { !hiddenRooms.contains($0.room) }
        return visible.sorted {
            (homeOrder.firstIndex(of: $0.room) ?? Int.max) < (homeOrder.firstIndex(of: $1.room) ?? Int.max)
        }
    }

    func movePill(_ room: String, by offset: Int) {
        var visible = visibleGroups.map(\.room)
        guard let index = visible.firstIndex(of: room), visible.indices.contains(index + offset) else { return }
        let other = visible[index + offset]
        // Keep hidden and temporarily unavailable rooms in their original slots.
        visible.removeAll { homeOrder.contains($0) }
        homeOrder += visible
        guard let first = homeOrder.firstIndex(of: room), let second = homeOrder.firstIndex(of: other) else { return }
        homeOrder.swapAt(first, second)
        if let homeKey { defaults?.set(homeOrder, forKey: homeKey + ".order") }
    }

    func setHidden(_ hidden: Bool, room: String) {
        guard group(room) != nil else { return }
        if hidden { hiddenRooms.insert(room) } else { hiddenRooms.remove(room) }
        if let homeKey { defaults?.set(Array(hiddenRooms), forKey: homeKey + ".hidden") }
    }

    /// Only channels with a chat to open count. Nothing ever marks the calendar's or the wiki's rooms read.
    func unreadCount(_ group: Group) -> Int {
        channels(of: group).filter { $0.kind == .text }.reduce(0) { $0 + (unread[$1.room] ?? 0) }
    }

    struct HomeRow: Identifiable {
        let group: Group
        let count: Int
        let revision: Int
        let activity: String
        var id: String { group.room }
        var label: String { [group.name, "\(count) unread", activity].filter { !$0.isEmpty }.joined(separator: ", ") }
    }

    var homeRows: [HomeRow] {
        visibleGroups.map { group in
            // The calendar's room also carries everyone's busy and free changes, which aren't activity.
            let channels = channels(of: group).filter { $0.kind != .calendar }
            let latest = channels.compactMap { lastIncrease[$0.room] }.max() ?? 0
            let activity = channels.filter { lastIncrease[$0.room] == latest }
                .map { $0.kind == .text ? "#" + $0.name : $0.name }.joined(separator: " · ")
            return HomeRow(group: group, count: unreadCount(group), revision: latest, activity: activity)
        }.sorted { $0.revision > $1.revision }
    }

    var homeStatus: String {
        switch phase {
        case .loading: "Loading groups…"
        case .unavailable: "Groups unavailable"
        case .ready where isIncomplete: "Groups unavailable"
        case .ready: groups.isEmpty ? "No groups yet" : "All groups hidden"
        }
    }

    public var homeGlance: ModuleGlance {
        let rows = homeRows
        return ModuleGlance(lines: rows.isEmpty ? [homeStatus] : rows.prefix(3).map(\.label), isQuiet: rows.isEmpty)
    }

    /// Brings up the invitations waiting for an answer, once they've been read. Nothing shows if there are none left.
    public func showInvites() async {
        if invites.isEmpty { await load() }
        answeringInvites = !invites.isEmpty
    }

    public func openHomeTile() -> String? {
        if let first = homeRows.first { return first.id }
        if phase != .ready || isIncomplete {
            if phase != .loading { Task { await load() } }
        } else if !groups.isEmpty {
            showingHidden = true
        } else {
            makingGroup = true
        }
        return nil
    }
}
