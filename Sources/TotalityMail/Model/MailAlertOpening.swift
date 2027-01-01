import Foundation
import TotalityCore

extension MailModel: AlertOpening {
    nonisolated public var module: ModuleID { .mail }

    func takeRequestedDraft() -> MailComposer? {
        guard let id = requestedDraftID else { return nil }
        requestedDraftID = nil
        guard let draft = mailbox.drafts.first(where: { $0.id == id }) else { return nil }
        return MailComposer.resume(draft, in: self)
    }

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
            if let wantedMailbox, checkedMailbox, outsideAccountsKnown,
               !mailbox.outsideAccounts.contains(where: { $0.id == wantedMailbox }) {
                return .gone("That mail account is no longer connected.")
            }
            let ref = MailMessageReference(id: uuid)
            guard let found = messageForAsk(ref) else {
                let lookup: Bool?
                if let authoritativeMessageExists {
                    lookup = await authoritativeMessageExists(uuid)
                } else if wantedMailbox == nil {
                    lookup = await store.messageExists(uuid)
                } else {
                    lookup = nil
                }
                if lookup == false {
                    markMessageDeleted(uuid)
                    return .gone("This email was deleted.")
                }
                // Storage quota (`mailbox.isFull`) never proves deletion; stay `.notHere` until confirmed deleted or disconnected.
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

        if target.kind == "draft", let id = UUID(uuidString: target.item) {
            guard mailbox.drafts.contains(where: { $0.id == id }) else {
                return .gone("That draft was sent or discarded.")
            }
            requestedDraftID = id
            place = .folder(.drafts)
            return .opened
        }

        if target.kind == "conversation", let id = UUID(uuidString: target.item) {
            if let wantedMailbox {
                if checkedMailbox, outsideAccountsKnown,
                   !mailbox.outsideAccounts.contains(where: { $0.id == wantedMailbox }) {
                    return .gone("That mail account is no longer connected.")
                }
                guard let latest = mailbox.messages.last(where: { $0.conversationID == id }),
                      latest.outsideAccount?.id == wantedMailbox else {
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
