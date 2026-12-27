import Foundation
import TotalityCore

extension MailModel: AlertOpening {
    nonisolated public var module: ModuleID { .mail }

    /// Single alert opener for Mail (HOME-18, AlertRouter).
    /// Enforces exact mailbox identity on both cached and refreshed paths.
    /// Never publishes `requestedMessage` / `requestedMailboxID` on `.notHere`.
    public func open(_ target: NotificationTarget, request: UUID) async -> AlertOpenResult {
        guard phase == .ready else { return .notHere }
        let wantedMailbox = target.mailbox.flatMap(UUID.init(uuidString:))

        if let messageID = target.event, let uuid = UUID(uuidString: messageID) {
            if deletedMessageIDs.contains(uuid) {
                return .gone("This email was deleted.")
            }
            if let wantedMailbox, checkedMailbox, !mailbox.outsideAccounts.isEmpty,
               !mailbox.outsideAccounts.contains(where: { $0.id == wantedMailbox }) {
                return .gone("That mail account is no longer connected.")
            }
            let ref = MailMessageReference(id: uuid)
            guard let found = messageForAsk(ref) else {
                if checkedMailbox, mailbox.isFull, !isChecking {
                    return .gone("This email is no longer here.")
                }
                return .notHere
            }
            if let wantedMailbox, found.outsideAccount?.id != wantedMailbox {
                return .notHere
            }
            requestedMailboxID = nil
            self.request(found.conversationID, in: .folder(found.marks.folder))
            requestedMessage = ref
            return .opened
        }

        if target.kind == "conversation", let id = UUID(uuidString: target.item) {
            if let wantedMailbox {
                if checkedMailbox, !mailbox.outsideAccounts.isEmpty,
                   !mailbox.outsideAccounts.contains(where: { $0.id == wantedMailbox }) {
                    return .gone("That mail account is no longer connected.")
                }
                guard let latest = mailbox.messages.last(where: { $0.conversationID == id }),
                      latest.outsideAccount?.id == wantedMailbox else {
                    if checkedMailbox, mailbox.isFull, !isChecking,
                       !mailbox.messages.contains(where: { $0.conversationID == id }) {
                        return .gone("This conversation is no longer here.")
                    }
                    return .notHere
                }
            } else if !mailbox.messages.contains(where: { $0.conversationID == id }) {
                if checkedMailbox, mailbox.isFull, !isChecking {
                    return .gone("This conversation is no longer here.")
                }
                return .notHere
            }
            requestedMailboxID = nil
            requestFromSearch(id)
            return .opened
        }
        return .gone("This email is no longer available.")
    }
}
