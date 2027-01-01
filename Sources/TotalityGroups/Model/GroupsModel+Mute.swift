import Foundation

/// Mentions is channels muted one at a time, which a direct @ gets past. Nothing is the group's own switch.
enum GroupMuteLevel: String, CaseIterable {
    case everything = "Everything", mentions = "Mentions", nothing = "Nothing"
}

extension GroupsModel {
    static func muteKey(for account: UUID?) -> String {
        "groups.inheritedMutes." + (account?.uuidString ?? "local")
    }

    public static func discardMutes(for account: UUID, defaults: UserDefaults) {
        defaults.removeObject(forKey: muteKey(for: account))
    }

    public func clearSearch(account: String) {
        guard let id = UUID(uuidString: account), id == muteAccountID else { return }
        searchStorage?()?.signOut()
        searchStorage = nil
    }

    public func signedOut(account: UUID) {
        reportsStopped = true
        if inviteAccountID == account {
            inviteKeychain?.clearAll(account: account)
            activeInviteLinks = [:]
            pendingJoinRequests = []
            linkInvitees = []
            verifiedLinkInvites = [:]
            incomingInviteURL = nil
            openedLink?.close()
            openedLink = nil
        }
        guard muteAccountID == account else { return }
        eraseSaved()
        clearSearch(account: account.uuidString)
        inheritedMutes = [:]
        if let defaults { Self.discardMutes(for: account, defaults: defaults) }
    }

    var canMute: Bool {
        guard !closed, let muting else { return false }
        guard let muteAccountID else { return true }
        return muting.muteAccount.flatMap(UUID.init(uuidString:)) == muteAccountID
    }

    func groupMuted(_ group: Group) -> Bool { inheritedMutes[group.room] != nil }

    func channelMuted(_ channel: GroupChannel) -> Bool {
        _ = muteRevision
        return muting?.isRoomMuted(channel.room) == true
    }

    func muteChannel(_ channel: GroupChannel, in shown: Group, muted: Bool) async {
        guard let muting, canMute, !updatingMutes, let group = group(shown.room),
              !groupMuted(group), channels(of: group).contains(channel) else { return }
        updatingMutes = true
        await muting.setRoomMuted(channel.room, muted: muted)
        muteRevision += 1
        updatingMutes = false
        await applyGroupMutes()
    }

    func muteGroup(_ shown: Group, muted: Bool) async {
        guard let muting, canMute, !updatingMutes, group(shown.room) != nil else { return }
        if muted {
            if !groupMuted(shown) { inheritedMutes[shown.room] = [] }
        } else {
            updatingMutes = true
            // Restore only rooms silenced by the group switch. Individual mutes survive.
            for room in inheritedMutes[shown.room] ?? [] {
                guard canMute, groupMuted(shown) else {
                    updatingMutes = false
                    return
                }
                await muting.setGroupMute(room, group: shown.room, muted: false)
            }
            updatingMutes = false
            guard canMute, groupMuted(shown) else { return }
            inheritedMutes[shown.room] = nil
        }
        defaults?.set(inheritedMutes, forKey: muteKey)
        await applyGroupMutes()
    }

    func muteLevel(of group: Group) -> GroupMuteLevel {
        if groupMuted(group) { return .nothing }
        return channels(of: group).contains { $0.kind == .text && channelMuted($0) } ? .mentions : .everything
    }

    func setMuteLevel(_ level: GroupMuteLevel, for group: Group) async {
        guard level != muteLevel(of: group) else { return }
        if level == .nothing { return await muteGroup(group, muted: true) }
        if groupMuted(group) { await muteGroup(group, muted: false) }
        guard !groupMuted(group) else { return }
        for channel in channels(of: group) where channel.kind == .text {
            await muteChannel(channel, in: group, muted: level == .mentions)
        }
    }

    /// Reconcile newly joined rooms too. Never act on an unverified listing.
    func applyGroupMutes() async {
        guard let muting, canMute, !inheritedMutes.isEmpty else { return }
        if updatingMutes {
            needsMuteRefresh = true
            return
        }
        updatingMutes = true
        defer { updatingMutes = false }
        repeat {
            needsMuteRefresh = false
            for group in groups where groupMuted(group) {
                for room in [group.room] + channels(of: group).map(\.room) {
                    guard canMute, groupMuted(group) else { return }
                    // Already handled rooms may have been manually unmuted in Messages.
                    guard inheritedMutes[group.room]?.contains(room) != true,
                          !muting.isRoomMuted(room) else { continue }
                    inheritedMutes[group.room, default: []].append(room)
                    defaults?.set(inheritedMutes, forKey: muteKey)
                    await muting.setGroupMute(room, group: group.room, muted: true)
                }
            }
        } while needsMuteRefresh
    }
}
