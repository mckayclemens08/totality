import Foundation
import TotalityCore

extension MailModel: AlertOpening {
    nonisolated public var module: ModuleID { .mail }

    /// Single alert opener for Mail (HOME-18, AlertRouter).
    /// Enforces exact mailbox identity on both cached and refreshed paths.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard phase == .ready else { return .notHere }
        let wantedMailbox = target.mailbox.flatMap(UUID.init(uuidString:))

        if let messageID = target.event, let uuid = UUID(uuidString: messageID) {
            let ref = MailMessageReference(id: uuid)
            guard let found = messageForAsk(ref) else {
                requestedMailboxID = wantedMailbox
                requestedMessage = ref
                return .notHere
            }
            if let wantedMailbox, found.outsideAccount?.id != wantedMailbox {
                requestedMailboxID = wantedMailbox
                requestedMessage = ref
                return .notHere
            }
            requestedMailboxID = nil
            self.request(found.conversationID, in: .folder(found.marks.folder))
            requestedMessage = ref
            return .opened
        }

        if target.kind == "conversation", let id = UUID(uuidString: target.item) {
            if let wantedMailbox {
                guard let latest = mailbox.messages.last(where: { $0.conversationID == id }),
                      latest.outsideAccount?.id == wantedMailbox else {
                    requestedMailboxID = wantedMailbox
                    return .notHere
                }
            } else if !mailbox.messages.contains(where: { $0.conversationID == id }) {
                return .notHere
            }
            requestedMailboxID = nil
            requestFromSearch(id)
            return .opened
        }
        return .gone("This email is no longer available.")
    }
}
