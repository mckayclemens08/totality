import Foundation
import TotalityCore

extension MessagesModel {
    static let mutesSentKey = "messages.mutesSentToServer"

    /// Mutes or unmutes a chat: on this phone at once, then its room on the homeserver so a muted chat
    /// stops waking the phone (N17). If the homeserver can't be reached, the phone's mute still holds and
    /// the next connect sends it again.
    public func setMuted(_ chatID: String, _ muted: Bool, defaults: UserDefaults = .standard) async {
        MutedChats.set(chatID, muted: muted, defaults)
        guard let service else { return }
        let oneToOne = chats.first { $0.id == chatID }.map { !$0.isGroup && !$0.isChannel } ?? false
        do {
            try await service.setMuted(chatID, muted: muted, isOneToOne: oneToOne)
        } catch {
            defaults.set(false, forKey: Self.mutesSentKey)
        }
    }

    /// Chats muted before rooms were muted on the homeserver, or while it couldn't be reached, are sent
    /// once after connecting.
    func sendEarlierMutes(defaults: UserDefaults = .standard) async {
        guard let service, !defaults.bool(forKey: Self.mutesSentKey) else { return }
        var allSent = true
        for chatID in MutedChats.all(defaults) {
            let oneToOne = chats.first { $0.id == chatID }.map { !$0.isGroup && !$0.isChannel } ?? false
            do { try await service.setMuted(chatID, muted: true, isOneToOne: oneToOne) } catch { allSent = false }
        }
        if allSent { defaults.set(true, forKey: Self.mutesSentKey) }
    }
}

extension MessagesModel: RoomMuting {
    public func isRoomMuted(_ room: String) -> Bool { MutedChats.isMuted(room) }

    public func setRoomMuted(_ room: String, muted: Bool) async {
        await setMuted(room, muted)
    }
}
