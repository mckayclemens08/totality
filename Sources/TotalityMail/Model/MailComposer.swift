import Foundation
import Observation
import TotalityCore

/// Configurable Undo Send delay (MAIL-20). Defaults to 10 seconds.
public enum MailUndoSendDelay: Int, CaseIterable, Identifiable, Sendable {
    case five = 5
    case ten = 10
    case twenty = 20

    public static let defaultsKey = "mail.undoSendSeconds"
    public var id: Int { rawValue }
    public var label: String { "\(rawValue) seconds" }
    public var duration: Duration { .seconds(rawValue) }

    public static func current(_ defaults: UserDefaults = .standard) -> MailUndoSendDelay {
        let saved = defaults.integer(forKey: defaultsKey)
        return MailUndoSendDelay(rawValue: saved) ?? .ten
    }

    public static func save(_ delay: MailUndoSendDelay, _ defaults: UserDefaults = .standard) {
        defaults.set(delay.rawValue, forKey: defaultsKey)
    }
}

/// How long Mail's short windows last, in one place so the screens and the tests agree.
public enum MailTiming {
    /// Undo after an action (archive, move, trash), matching C4 (5 seconds).
    public static let undo = Duration.seconds(5)
    /// Default Undo Send hold before a message leaves (MAIL-20: 10 seconds).
    public static let undoSend = Duration.seconds(10)
    /// A short note at the bottom of the screen, matching C4 (4 seconds).
    public static let notice = Duration.seconds(4)
    /// How long writing pauses before the draft is saved.
    public static let autosave = Duration.seconds(2)
}

/// The three lines a message's people go on.
public enum MailField: Hashable, Sendable, CaseIterable {
    case to, cc, bcc

    public var label: String {
        switch self {
        case .to: "To"
        case .cc: "Cc"
        case .bcc: "Bcc"
        }
    }
}

/// One message being written: its draft, what's half typed on each address line, and the send.
///
/// Send only ever starts from a press, then waits `MailTiming.undo` before anything leaves, so Undo
/// can stop it. Whatever doesn't go stays a draft with its words, and the screen says why.
@MainActor
@Observable
public final class MailComposer: Identifiable {
    public enum Phase: Equatable {
        case writing
        /// Pressed, and waiting out the Undo window. Nothing has left yet.
        case holding(until: Date)
        case sending
        /// It went, to some or all. `MailSendResult` says who and why not.
        case finished(MailSendResult)
        /// Thrown away, on purpose, after a confirm.
        case discarded
    }

    public let id: UUID
    public var draft: MailDraft
    /// What's typed on an address line and not yet made into an address.
    public var typed: [MailField: String] = [:]
    public private(set) var phase = Phase.writing
    /// Why the last press didn't send, or why a file didn't attach. The draft is kept.
    public var problem: String?
    public var showsCopies: Bool

    @ObservationIgnored public let model: MailModel
    @ObservationIgnored private let hold: Duration
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var isPreparingSend = false
    /// What the store has, so autosave only writes a change. A new message's signature alone isn't one.
    private var confirmedSave: MailDraft?
    var draftStatus: String {
        if confirmedSave == draft { return "Draft saved" }
        if draft != lastSaved { return "Unsaved changes" }
        return isStored ? "Draft" : "New mail"
    }
    @ObservationIgnored private var lastSaved: MailDraft
    /// Whether the store has this draft at all. A new message hasn't until it changes or is sent.
    @ObservationIgnored private var isStored: Bool
    /// The sheet has gone. Set back when the draft is opened again.
    @ObservationIgnored var isClosed = false

    public init(
        draft: MailDraft, model: MailModel, isStored: Bool = false, hold: Duration = MailUndoSendDelay.current().duration, now: @escaping () -> Date = { Date() }
    ) {
        self.isStored = isStored
        id = draft.id
        self.draft = draft
        self.model = model
        self.hold = hold
        self.now = now
        lastSaved = draft
        showsCopies = !draft.cc.isEmpty || !draft.bcc.isEmpty
    }

    // MARK: Starting

    /// A new message, signed.
    public static func new(in model: MailModel) -> MailComposer {
        MailComposer(draft: signed(MailDraft(), with: model.mailbox.settings.signature), model: model)
    }

    static func eventDetails(_ details: EventEmailDraft, in model: MailModel) -> MailComposer {
        MailComposer(draft: MailDraft(subject: details.subject, body: details.body), model: model)
    }

    static func contactCopy(_ text: String, in model: MailModel) -> MailComposer {
        let composer = new(in: model)
        let signature = composer.draft.body
        composer.draft.body = signature.isEmpty ? text : text + "\n\n" + signature
        return composer
    }

    /// Mail that came to an outside account is answered from it when it can send, so the reply comes
    /// from the address it was sent to. Otherwise from the Totality address.
    public static func reply(to message: MailMessage, all: Bool, in model: MailModel) -> MailComposer {
        let me = message.outsideAccount?.address ?? model.mailbox.address
        var draft = all ? MailDraft.replyAll(to: message, me: me) : MailDraft.reply(to: message, me: me)
        if let outside = message.outsideAccount {
            // Neither address of the person's own is someone to reply to.
            let totality = model.mailbox.address
            draft.to.removeAll { MailDraft.isMe($0, totality) }
            draft.cc.removeAll { MailDraft.isMe($0, totality) }
            draft.from = model.mailbox.senders.first { $0.id == outside.id }?.id
        }
        let sender = model.mailbox.senders.first { $0.id == draft.from }
        return MailComposer(draft: signed(draft, with: model.mailbox.settings.signature(for: sender)), model: model)
    }

    /// Reads the original's files from the store first. One that won't read is left off, and the model
    /// says so.
    public static func forward(_ message: MailMessage, in model: MailModel) async -> MailComposer {
        var files: [MailDraftAttachment] = []
        for attachment in message.attachments {
            if let data = await model.data(of: attachment) {
                files.append(MailDraftAttachment(name: attachment.name, mimeType: attachment.mimeType, data: data))
            }
        }
        let draft = MailDraft.forward(message, attachments: files)
        let sender = model.mailbox.senders.first { $0.id == draft.from }
        return MailComposer(draft: signed(draft, with: model.mailbox.settings.signature(for: sender)), model: model)
    }

    /// A draft from the Drafts folder, as it was left.
    public static func resume(_ draft: MailDraft, in model: MailModel) -> MailComposer {
        // One still reading a file keeps going with it, so two copies never save over each other.
        if let live = model.attachingComposers[draft.id], live.phase == .writing {
            live.isClosed = false
            return live
        }
        return MailComposer(draft: draft, model: model, isStored: true)
    }

    /// The signature goes above anything quoted or forwarded, after a blank line to write in.
    static func signed(_ draft: MailDraft, with signature: String) -> MailDraft {
        let signature = signature.trimmingCharacters(in: .whitespacesAndNewlines)
        var signed = draft
        signed.generatedSignature = signature
        signed.signatureTailCount = draft.body.count
        guard !signature.isEmpty else { return signed }
        let rest = draft.body.hasPrefix("\n\n") ? String(draft.body.dropFirst(2)) : draft.body
        signed.body = "\n\n-- \n" + signature + (rest.isEmpty ? "" : "\n\n" + rest)
        return signed
    }

    // MARK: Addresses

    public func addresses(_ field: MailField) -> [MailAddress] {
        switch field {
        case .to: draft.to
        case .cc: draft.cc
        case .bcc: draft.bcc
        }
    }

    /// Adds someone once. Someone already on the message stays where they are.
    public func add(_ address: MailAddress, to field: MailField) {
        guard !draft.recipients.contains(where: { $0.key == address.key }) else { return }
        switch field {
        case .to: draft.to.append(address)
        case .cc: draft.cc.append(address)
        case .bcc: draft.bcc.append(address)
        }
    }

    public func remove(_ address: MailAddress, from field: MailField) {
        switch field {
        case .to: draft.to.removeAll { $0 == address }
        case .cc: draft.cc.removeAll { $0 == address }
        case .bcc: draft.bcc.removeAll { $0 == address }
        }
    }

    /// Picking a suggestion replaces what was typed.
    public func choose(_ address: MailAddress, for field: MailField) {
        add(address, to: field)
        typed[field] = ""
    }

    /// Turns what's typed into addresses once it ends in a comma or semicolon, the way people separate them.
    public func typing(in field: MailField) {
        guard let text = typed[field], text.contains(where: { ",;\n".contains($0) }) else { return }
        commit(field)
    }

    /// Everything typed on the line becomes addresses, written as they were, even ones that aren't
    /// right yet, so they can be seen and fixed.
    public func commit(_ field: MailField) {
        draft = includingTypedRecipients(in: [field])
        typed[field] = ""
    }

    func commitAll() {
        draft = prospectiveDraft
        typed.removeAll()
    }

    var prospectiveDraft: MailDraft { includingTypedRecipients(in: MailField.allCases) }

    private func includingTypedRecipients(in fields: [MailField]) -> MailDraft {
        var message = draft
        var seen = Set(draft.recipients.map(\.key))
        for field in fields {
            let addresses = Self.addresses(in: typed[field] ?? "").filter { seen.insert($0.key).inserted }
            switch field {
            case .to: message.to += addresses
            case .cc: message.cc += addresses
            case .bcc: message.bcc += addresses
            }
        }
        return message
    }

    /// `Dana <dana@usetotality.com>`, bare addresses, and lists of either.
    static func addresses(in text: String) -> [MailAddress] {
        text.split(whereSeparator: { ",;\n".contains($0) }).flatMap { part -> [MailAddress] in
            let token = part.trimmingCharacters(in: .whitespaces)
            guard !token.isEmpty else { return [] }
            if let match = token.wholeMatch(of: /(.*)<([^<>]+)>/) {
                let name = match.1.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
                return [MailAddress(name: name, address: match.2.trimmingCharacters(in: .whitespaces))]
            }
            return token.split(whereSeparator: \.isWhitespace).map { MailAddress(address: String($0)) }
        }
    }

    /// People from this device's own mail who match what's typed. Nothing typed leaves the device.
    public func suggestions(for field: MailField) -> [MailAddress] {
        let typed = typed[field] ?? ""
        return Self.merged(
            contacts: Self.suggestions(typed, from: model.people, excluding: draft.recipients),
            mail: Self.suggestions(typed, in: model.mailbox, excluding: draft.recipients)
        )
    }

    /// People from the person's own Contacts who match what's typed, on the device (issue 205, question 4).
    static func suggestions(_ typed: String, from people: (any PeopleLookup)?, excluding: [MailAddress], limit: Int = 5) -> [MailAddress] {
        guard let people else { return [] }
        let taken = Set(excluding.map(\.key))
        let query = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var found: [MailAddress] = []
        for person in people.people(matching: typed, limit: limit) {
            // The address that matched, or else the card's first.
            let address = person.emails.first { $0.hasPrefix(query) } ?? person.emails.first
            if let address, !taken.contains(address) { found.append(MailAddress(name: person.name, address: address)) }
        }
        return found
    }

    /// Contacts first, then people from mail, each address once.
    static func merged(contacts: [MailAddress], mail: [MailAddress], limit: Int = 5) -> [MailAddress] {
        var seen = Set<String>()
        return Array((contacts + mail).filter { seen.insert($0.key).inserted }.prefix(limit))
    }

    /// Everyone on the mail here, outside Spam and apart from the person themselves, who matches the
    /// start of a name or an address. Whoever comes up most comes first, then whoever came most recently.
    static func suggestions(_ typed: String, in mailbox: Mailbox, excluding: [MailAddress], limit: Int = 5) -> [MailAddress] {
        let query = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return [] }
        let taken = Set(excluding.map(\.key))
        struct Seen {
            var address: MailAddress
            var count: Int
            var latest: Date
        }
        var people: [String: Seen] = [:]
        for message in mailbox.messages where message.marks.folder != .spam && !message.isUnreadable {
            for person in [message.from] + message.to + message.cc + message.bcc + message.replyTo {
                guard person.isWellFormed, !taken.contains(person.key), !MailDraft.isMe(person, mailbox.address) else { continue }
                var seen = people[person.key] ?? Seen(address: person, count: 0, latest: message.date)
                seen.count += 1
                if message.date >= seen.latest || seen.address.name.isEmpty, !person.name.isEmpty { seen.address = person }
                seen.latest = max(seen.latest, message.date)
                people[person.key] = seen
            }
        }
        return people.values
            .filter { seen in
                let name = seen.address.name.lowercased()
                return seen.address.key.hasPrefix(query) || name.hasPrefix(query)
                    || name.split(whereSeparator: { $0.isWhitespace || $0 == "." }).contains { $0.hasPrefix(query) }
            }
            .sorted { ($0.count, $0.latest, $1.address.key) > ($1.count, $1.latest, $0.address.key) }
            .prefix(limit)
            .map(\.address)
    }

    // MARK: What it says about itself

    /// The honest line for who it's going to. Between Totality accounts it's sealed; anyone else gets
    /// ordinary email, and the line says so.
    public var routeNote: (text: String, isSealed: Bool)? {
        let message = prospectiveDraft
        let people = message.recipients
        guard !people.isEmpty, people.allSatisfy(\.isWellFormed) else { return nil }
        if message.from != nil {
            guard let sender else { return nil }
            return (OutsideWording.sendingThrough(sender.provider), false)
        }
        if people.allSatisfy({ $0.totalityName != nil }) { return (MailWording.betweenAccounts, true) }
        if people.allSatisfy({ $0.totalityName == nil }) { return (MailWording.outsideSending, false) }
        return (MailWording.mixedSending, false)
    }

    var routeSummary: String? {
        guard let note = routeNote else { return nil }
        if note.isSealed {
            let recipients = prospectiveDraft.recipients
            if recipients.count == 1,
               let firstName = recipients.first?.name.split(whereSeparator: \.isWhitespace).first {
                return "Sealed. Only you and \(firstName) can read it"
            }
            return "Sealed on your device before sending"
        }
        if let sender { return "\(sender.provider.name) can read this" }
        if note.text == MailWording.mixedSending { return "Outside copies can be read by mail services" }
        return "Mail services can read this"
    }

    // MARK: From

    /// The addresses it can go from: the Totality address first, then each outside account that sends.
    public var senders: [OutsideAccountLabel] { model.mailbox.senders }

    /// The outside account it's from, or nil for the Totality address.
    public var sender: OutsideAccountLabel? {
        draft.from.flatMap { id in senders.first { $0.id == id } }
    }

    /// The address on the From line.
    public var fromAddress: String { sender?.address ?? model.mailbox.address }

    public func send(from account: OutsideAccountLabel?) {
        guard phase == .writing else { return }
        guard draft.from != account?.id else { return }
        draft.from = account?.id
        guard let old = draft.generatedSignature, let count = draft.signatureTailCount,
              count >= 0, count <= draft.body.count else { return }
        let original = MailDraft(body: String(draft.body.suffix(count)))
        let suffix = Self.signed(original, with: old).body
        guard draft.body.hasSuffix(suffix) else { return }
        let next = model.mailbox.settings.signature(for: account)
        draft.body = String(draft.body.dropLast(suffix.count)) + Self.signed(original, with: next).body
        draft.generatedSignature = next
    }

    public var canSend: Bool {
        phase == .writing && !isAttaching && !prospectiveDraft.recipients.isEmpty
    }

    // MARK: Files

    func readerAttachmentBudget(_ item: ReaderAttachment) -> Int {
        MailWriter.attachmentBudget(in: prospectiveDraft, fromAddress: fromAddress, name: item.filename, mimeType: item.mimeType)
    }

    func attachFromReader(_ item: ReaderAttachment, stillSelected: @MainActor () -> Bool = { true }) async throws {
        guard phase == .writing, stillSelected(), let source = model.readerAttachments else { throw CancellationError() }
        let budget = readerAttachmentBudget(item)
        guard item.fits(in: budget) else { throw ReaderAttachmentError.tooLarge }
        let data = try await source.mailAttachment(item, maxBytes: budget)
        try Task.checkCancellation()
        guard phase == .writing, stillSelected(), model.readerAttachments != nil else { throw CancellationError() }
        guard data.count <= readerAttachmentBudget(item) else { throw ReaderAttachmentError.tooLarge }
        draft.attachments.append(.init(name: item.filename, mimeType: item.mimeType, data: data))
    }

    /// Roughly how big it'll be written out: files grow by a third on the way.
    private var writtenSize: Int {
        draft.attachments.reduce(draft.body.utf8.count) { $0 + $1.data.count * 4 / 3 }
    }

    /// Files that are still being read, by name. Nothing sends until they're on the message.
    public private(set) var loadingFiles: [String] = []
    public var isAttaching: Bool { !loadingFiles.isEmpty }

    /// Reads a file away from the main thread and attaches it. It's kept with the draft even when the sheet
    /// was closed meanwhile.
    func attach(name: String, mimeType: String, reading: @escaping @Sendable () -> Data?) async {
        guard phase == .writing else { return }
        loadingFiles.append(name)
        model.attachingComposers[draft.id] = self
        defer { if loadingFiles.isEmpty { model.attachingComposers[draft.id] = nil } }
        let data = await Task.detached(priority: .userInitiated, operation: reading).value
        if let index = loadingFiles.firstIndex(of: name) { loadingFiles.remove(at: index) }
        guard phase == .writing else { return }
        // Closed, and then discarded from the list or on another device: it stays gone.
        if isClosed, isStored, !model.mailbox.drafts.contains(where: { $0.id == draft.id }) { return }
        guard let data else {
            problem = "\(name) couldn't be read, so it wasn't attached."
            return
        }
        attach(name: name, mimeType: mimeType, data: data)
        await autosave()
    }

    public func attach(name: String, mimeType: String, data: Data) {
        guard writtenSize + data.count * 4 / 3 <= MailDraft.maxBytes else {
            problem = "\(name) would take the message over 25 MB, so it wasn't attached."
            return
        }
        draft.attachments.append(MailDraftAttachment(name: name, mimeType: mimeType, data: data))
    }

    public func removeAttachment(_ id: MailDraftAttachment.ID) {
        draft.attachments.removeAll { $0.id == id }
    }

    // MARK: Saving

    /// Saves a change, sealed, through the model. Only while writing, so it can never bring back a
    /// draft that's just been sent.
    public func autosave() async {
        guard phase == .writing, draft != lastSaved else { return }
        await saveNow()
    }

    private func saveNow() async {
        let saving = draft
        lastSaved = saving
        isStored = true
        let saved = await model.saveForReminder(saving)
        if lastSaved == saving { confirmedSave = saved ? saving : nil }
    }

    /// Leaving the sheet. Anything half typed is kept as an address.
    public func close() async {
        guard phase == .writing else { return }
        isClosed = true
        commitAll()
        await autosave()
    }

    public func discard() async {
        sending?.cancel()
        sending = nil
        phase = .discarded
        await model.discard(draft)
    }

    /// The composer's Discard: saved as it stands first, so Undo brings all of it back.
    public func discardWithUndo() async {
        sending?.cancel()
        sending = nil
        commitAll()
        // Saved even when nothing was typed since it opened, so a reply or forward can be put back too.
        await saveNow()
        phase = .discarded
        if model.mailbox.drafts.contains(where: { $0.id == draft.id }) {
            model.discardWithUndo(draft)
        } else {
            await model.discard(draft)
        }
    }

    // MARK: Sending

    /// The press. Checks what it can here, saves the draft so a quit can't lose it, then waits out the
    /// Undo window before anything leaves.
    public func pressSend() async {
        guard !isPreparingSend, !isAttaching, phase == .writing else { return }
        isPreparingSend = true
        defer { isPreparingSend = false }
        commitAll()
        problem = nil
        do {
            try draft.checkRecipients()
        } catch {
            problem = MailWording.notSent(error)
            return
        }
        if let wrong = draft.recipients.first(where: { !$0.isWellFormed }) {
            problem = "\(wrong.address) isn't an email address. Fix it or take it off."
            return
        }
        // Saved before the window, changed or not, so a quit or a failed send can't lose it.
        let generation = model.sendGeneration
        let approved = draft
        let approvedTyped = typed
        if !isStored || draft != lastSaved { await saveNow() }
        guard phase == .writing, !Task.isCancelled, model.sendGeneration == generation,
              draft == approved, typed == approvedTyped else { return }
        phase = .holding(until: now().addingTimeInterval(TimeInterval(hold.components.seconds)))
        let hold = hold
        sending = Task { [weak self] in
            do {
                try await Task.sleep(for: hold)
            } catch {
                return
            }
            await self?.sendNow(approved, approvedTyped: approvedTyped, generation: generation)
        }
    }

    /// Stops it inside the window. Nothing has left.
    public func undoSend() {
        guard case .holding = phase else { return }
        sending?.cancel()
        sending = nil
        phase = .writing
    }

    private func sendNow(_ approved: MailDraft, approvedTyped: [MailField: String], generation: UUID) async {
        guard case .holding = phase, !Task.isCancelled else { return }
        guard generation == model.sendGeneration, approved == draft, approvedTyped == typed else {
            phase = .writing
            sending = nil
            return
        }
        phase = .sending
        do {
            let result = try await model.send(approved)
            if let remaining = result.remaining {
                draft = remaining
                lastSaved = remaining
            } else {
                isStored = false
            }
            phase = .finished(result)
        } catch {
            problem = MailWording.notSent(error)
            phase = .writing
        }
        sending = nil
    }

    /// Back to the draft that's left, to fix it or send it again.
    public func keepWriting() {
        guard case .finished(let result) = phase, result.remaining != nil else { return }
        problem = nil
        phase = .writing
    }

    /// For tests: waits for a send that's been pressed to finish or be undone.
    func waitForSend() async {
        await sending?.value
    }
}
