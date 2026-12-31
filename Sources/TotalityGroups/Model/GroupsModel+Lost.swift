import Foundation
import TotalityCore

/// A channel or a doc this person was removed from while staying in the group.
extension GroupsModel {
    /// Takes this phone's copy of each such room away. Only on the server's own word that someone else removed or
    /// banned you: offline, not loaded or unknown changes nothing. A whole group is never touched here, as its
    /// "You're no longer in" page needs that room. A forget that fails leaves the room, to try again next time.
    /// Your own words still waiting for a forum stay yours: sending refuses them and keeps them as a draft.
    func forgetLostRooms(_ listed: [Group]) async {
        endSharingWhereLeft()
        var lostCalendars: Set<String> = []
        for group in listed {
            let channels = (group.channels + group.retired).map { (room: $0.room, kind: Optional($0.kind)) }
            let docs = (group.docs + group.docPool + group.retiredDocs).map { (room: $0.room, kind: ChannelKind?.none) }
            for lost in channels + docs {
                guard !closed, rooms.membership(in: lost.room) == .left else { continue }
                switch await rooms.membershipChange(in: lost.room) {
                case .kicked, .banned: break
                case .ownLeave, nil: continue
                }
                // Asked again after the wait, so someone let back in meanwhile keeps it.
                guard !closed, rooms.membership(in: lost.room) == .left else { continue }
                dropChannelCopies(lost.room)
                verified = verified.filter { !$0.hasSuffix(" " + lost.room) }
                dropSaved(lost.room, of: group.room)
                if lost.kind == .calendar { lostCalendars.insert(group.room) }
                if let draft = await snapshotStore?.docDrafts()[lost.room] { try? await snapshotStore?.finishDraft(draft) }
                try? await rooms.forget(lost.room)
            }
        }
        if !lostCalendars.isEmpty {
            forgetCalendars(lostCalendars)
            await updateReminders()
        }
    }
}
