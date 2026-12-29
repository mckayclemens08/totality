#if DEBUG
import Foundation

extension MessagesModel {
    /// Seeds the approved mockup's two sample chats in memory only.
    public func applyDebugSample() {
        skipsAutomaticLoad = true
        let now = Date()
        let cal = Calendar.current
        let t1 = cal.date(bySettingHour: 8, minute: 52, second: 0, of: now) ?? now
        let t2 = cal.date(bySettingHour: 8, minute: 10, second: 0, of: now) ?? now
        chats = [
            ChatSummary(
                id: "sample-dana",
                title: "Dana Whitfield",
                lastMessage: "Trailhead at 7, bring layers",
                lastActivity: t1,
                unread: 1,
                otherPerson: nil
            ),
            ChatSummary(
                id: "sample-priya",
                title: "Priya Nair",
                lastMessage: "Photos look great",
                lastActivity: t2,
                unread: 0,
                otherPerson: nil
            ),
        ]
        refreshFailed = false
        phase = .ready
    }
}
#endif
