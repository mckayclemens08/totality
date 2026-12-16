import Foundation

extension GroupsModel {
    func groupMuted(_ group: Group) -> Bool { inheritedMutes[group.room] != nil }

    func channelMuted(_ channel: GroupChannel) -> Bool {
        _ = muteRevision
        return muting?.isRoomMuted(channel.room) == true
    }

    func muteChannel(_ channel: GroupChannel, in shown: Group, muted: Bool) async {
        guard let muting, !closed, !updatingMutes, let group = group(shown.room),
              !groupMuted(group), channels(of: group).contains(channel) else { return }
        updatingMutes = true
        await muting.setRoomMuted(channel.room, muted: muted)
        muteRevision += 1
        updatingMutes = false
        await applyGroupMutes()
    }

    func muteGroup(_ shown: Group, muted: Bool) async {
        guard let muting, !closed, !updatingMutes, group(shown.room) != nil else { return }
        if muted {
            if !groupMuted(shown) { inheritedMutes[shown.room] = [] }
        } else {
            updatingMutes = true
            // Restore only rooms silenced by the group switch. Individual mutes survive.
            for room in inheritedMutes[shown.room] ?? [] {
                guard !closed else { break }
                await muting.setRoomMuted(room, muted: false)
            }
            inheritedMutes[shown.room] = nil
            updatingMutes = false
        }
        defaults?.set(inheritedMutes, forKey: muteKey)
        await applyGroupMutes()
    }

    /// Reconcile newly joined rooms too. Never act on an unverified listing.
    func applyGroupMutes() async {
        guard let muting, !updatingMutes, !inheritedMutes.isEmpty else { return }
        updatingMutes = true
        defer { updatingMutes = false }
        for group in groups where groupMuted(group) {
            for room in [group.room] + channels(of: group).map(\.room) {
                guard !closed else { return }
                guard !muting.isRoomMuted(room) else { continue }
                if inheritedMutes[group.room]?.contains(room) != true {
                    inheritedMutes[group.room, default: []].append(room)
                    defaults?.set(inheritedMutes, forKey: muteKey)
                }
                await muting.setRoomMuted(room, muted: true)
            }
        }
    }
}
