/// The signed-in user's notification preference for a Matrix room.
@MainActor
public protocol RoomMuting: AnyObject {
    var muteAccount: String? { get }
    func setGroupMute(_ room: String, group: String, muted: Bool) async
    func isRoomMuted(_ room: String) -> Bool
    func setRoomMuted(_ room: String, muted: Bool) async
}
