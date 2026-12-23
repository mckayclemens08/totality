import Foundation
import TotalityCore

extension MessagesModel: RoomMuting {
    public var muteAccount: String? { muteStore?.account }

    public func discardGroupMutes(for account: String) {
        let store = MutedChats(account: account, defaults: defaults, migrate: false)
        for room in store.origins.keys { store.set(room, muted: false) }
        if muteAccount == account { mutedChats = store.all }
    }

    /// Chats silenced by a group's own switch rather than one by one.
    var chatsMutedByGroup: Set<String> { Set(muteStore.map { Array($0.origins.keys) } ?? []) }

    public func isRoomMuted(_ room: String) -> Bool { mutedChats.contains(room) }

    public func setRoomMuted(_ room: String, muted: Bool) async {
        await setMuted(room, muted)
    }

    public func setGroupMute(_ room: String, group: String, muted: Bool) async {
        guard let store = muteStore else { return }
        if muted {
            guard !isRoomMuted(room) else { return }
        } else {
            guard store.origins[room] == group else { return }
        }
        await setMuted(room, muted, group: group)
    }

    public func setMuted(_ room: String, _ muted: Bool) async {
        await setMuted(room, muted, group: nil)
    }

    private func setMuted(_ room: String, _ muted: Bool, group: String?) async {
        guard let store = muteStore else { return }
        store.set(room, muted: muted, group: group)
        mutedChats = store.all
        await sendMute(room)
    }

    // Serialize writes per room. A toggle during a request gets the final word.
    private func sendMute(_ room: String) async {
        guard let service, let store = muteStore, sendingMutes.insert(room).inserted else { return }
        let mine = generation
        defer { if mine == generation { sendingMutes.remove(room) } }
        let oneToOne = chats.first { $0.id == room }.map { !$0.isGroup && !$0.isChannel } ?? false
        while mine == generation {
            let muted = isRoomMuted(room)
            do {
                try await service.setMuted(room, muted: muted, isOneToOne: oneToOne)
                guard mine == generation else { return }
                if !muted { store.pending.remove(room) }
            } catch {
                store.sent = false
            }
            if muted == isRoomMuted(room) { return }
        }
    }

    func sendEarlierMutes() async {
        guard let store = muteStore else { return }
        let mine = generation
        var rooms = store.pending
        if !store.sent {
            rooms.formUnion(mutedChats)
            store.sent = true
        }
        for room in rooms {
            guard mine == generation else { return }
            await sendMute(room)
        }
    }
}
