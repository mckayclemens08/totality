import Foundation
import Observation
import TotalityCore

/// Mail for whoever owns this device's key. A mailbox belongs to one account and one key, so a change
/// of either starts a new model on a new store, and nothing of the last person's mail stays on screen,
/// in memory, or waiting to be saved.
@MainActor
@Observable
public final class MailAccountModel {
    public private(set) var current: MailModel
    @ObservationIgnored public private(set) var account: String?
    /// Where attachments are saved. It comes with the key and goes with it.
    @ObservationIgnored public var receiver: (any ContentReceiver)? {
        didSet { current.receiver = receiver }
    }
    @ObservationIgnored public var readerAttachments: (any ReaderAttachmentSource)? {
        didSet { current.readerAttachments = readerAttachments }
    }
    @ObservationIgnored public var onSentToReader: (() -> Void)? {
        didSet { current.onSentToReader = onSentToReader }
    }
    @ObservationIgnored public var onOpenInReader: ((ContentRef) -> Void)? {
        didSet { current.onOpenInReader = onOpenInReader }
    }
    @ObservationIgnored public var people: (any PeopleLookup)? {
        didSet { current.people = people }
    }
    @ObservationIgnored public var taskMaker: (any TaskMaker)? {
        didSet { current.taskMaker = taskMaker }
    }
    @ObservationIgnored private let makeStore: (String?) -> any MailStore

    public init(makeStore: @escaping (String?) -> any MailStore) {
        self.makeStore = makeStore
        current = MailModel(store: makeStore(nil))
    }

    /// `restart` starts over even for the same account, for when what its store is made from has
    /// changed, like a vault that's just been opened with a new key.
    public func use(account: String?, restart: Bool = false) {
        if account == nil { people = nil }
        guard restart || account != self.account else { return }
        if self.account != nil && self.account != account { people = nil }
        if account != self.account || account == nil { signingOut = false }
        self.account = account
        startOver()
    }

    /// The key is about to move, and what it opened goes with it.
    public func keyChanged() {
        receiver = nil
        readerAttachments = nil
        people = nil
        taskMaker = nil
        startOver()
    }

    @ObservationIgnored private var signingOut = false

    public func beginSignOut() {
        signingOut = true
        current.retire()
    }

    public func signOutFailed() {
        guard signingOut else { return }
        signingOut = false
        startOver()
    }

    private func startOver() {
        current.retire()
        let model = MailModel(store: makeStore(account))
        model.receiver = receiver
        model.readerAttachments = readerAttachments
        model.onSentToReader = onSentToReader
        model.onOpenInReader = onOpenInReader
        model.people = people
        model.taskMaker = taskMaker
        if signingOut { model.retire() }
        current = model
    }
}
