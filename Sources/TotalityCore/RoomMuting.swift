/// The signed-in user's notification preference for a Matrix room.
@MainActor
public protocol RoomMuting: AnyObject {
    func isRoomMuted(_ room: String) -> Bool
    func setRoomMuted(_ room: String, muted: Bool) async
}
