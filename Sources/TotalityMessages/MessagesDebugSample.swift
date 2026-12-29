#if DEBUG
import Foundation

extension MessagesModel {
    /// Seeds the approved mockup's six sample chats and two message requests in memory only.
    public func applyDebugSample() {
        skipsAutomaticLoad = true
        let now = Date()
        let cal = Calendar.current
        let t1 = cal.date(bySettingHour: 8, minute: 52, second: 0, of: now) ?? now
        let t2 = cal.date(bySettingHour: 8, minute: 10, second: 0, of: now) ?? now
        let yest = cal.date(byAdding: .day, value: -1, to: now) ?? now
        let mon = cal.date(byAdding: .day, value: -3, to: now) ?? now
        chats = [
            ChatSummary(id: "sample-dana", title: "Dana Whitfield", lastMessage: "Trailhead at 7, bring layers", lastActivity: t1, unread: 2, otherPerson: nil),
            ChatSummary(id: "sample-priya", title: "Priya Nair", lastMessage: "Photos look great", lastActivity: t2, unread: 0, otherPerson: nil),
            ChatSummary(id: "sample-bookclub", title: "Book club", lastMessage: "Leo: Chapter 4 by Sunday", lastActivity: yest, unread: 0, isGroup: true),
            ChatSummary(id: "sample-sam", title: "Sam Okafor", lastMessage: "Voice message, 0:42", lastActivity: yest, unread: 0, otherPerson: nil),
            ChatSummary(id: "sample-ana-notes", title: "Ana's trail notes", lastMessage: "Snowpack is up 14 inches", lastActivity: mon, unread: 0, isGroup: true, isChannel: true),
            ChatSummary(id: "sample-leo", title: "Leo Marsh", lastMessage: nil, lastActivity: mon, unread: 0, otherPerson: nil),
        ]
        samplePins = ["sample-priya"]
        updateDraftPreview("sample-leo", text: "see you at")
        messageRequests = [
            MessageRequest(username: "elena_park", sent: yest),
            MessageRequest(username: "marcus_h", sent: mon),
        ]
        refreshFailed = false
        phase = .ready
    }
}
#endif
