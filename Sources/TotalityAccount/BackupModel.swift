import Foundation
import Observation
import TotalityCore

/// Which servers hold a locked copy of the key.
public struct BackupCopies: Equatable, Sendable {
    public let supabase: Bool
    public let matrix: Bool

    public init(supabase: Bool, matrix: Bool) {
        self.supabase = supabase
        self.matrix = matrix
    }
}

/// Makes the recovery key and joins devices to it. A new account's key is made and kept for the person in this
/// device's Keychain (owner, 2026-12-25; docs/simpler-setup.md), and a device that has it joins by itself.
/// Typing it is for a device that doesn't.
@MainActor
@Observable
public final class BackupModel {
    public enum Phase: Equatable {
        case checking
        /// The backup couldn't be checked, so nothing can safely be assumed either way.
        case unavailable
        /// No recovery key yet. It's only ever this when making one just failed, or needs the person's say.
        case notSetUp
        case working
        case needsKey
        /// Sealed content is here and no account owns it, so the person has to say whether it's theirs.
        case confirmingOwnership
        /// This device's content belongs to a different account, so nothing here can be touched.
        case otherAccount
        case ready(BackupCopies)
    }

    public private(set) var phase = Phase.checking
    public var notice: String?
    public private(set) var lastBackup: Date?

    /// Whether a typed key is this account's.
    func verify(_ typed: String) -> Bool { opened(typed) != nil }

    /// The sheet can check a copy while the second server is still being updated.
    /// Other uses of verify (including two-factor setup) still require the ready phase.
    func matchesSavedCopy(_ typed: String) -> Bool {
        guard canUseRecoveryCopy, let existing, let key = try? RecoveryKey(encoded: typed) else { return false }
        return existing.backup.opens(with: key) && (try? existing.backup.open(with: key)) != nil
    }

    /// Checks a typed key and keeps it on this device. The backup isn't touched. Nil when it's the wrong key, false when
    /// it's right but couldn't be kept.
    @discardableResult
    func keepTyped(_ typed: String) async -> Bool? {
        guard let recovery = opened(typed) else { return nil }
        let checked = existing
        await next {
            guard self.existing == checked, let turn = await self.begin() else { return }
            try? await self.keep(recovery, turn)
        }
        if isKeyHere { settleCopy() }
        return isKeyHere
    }

    private func opened(_ typed: String) -> RecoveryKey? {
        guard case .ready = phase, let existing, let recovery = try? RecoveryKey(encoded: typed),
              existing.backup.opens(with: recovery), (try? existing.backup.open(with: recovery)) != nil else { return nil }
        return recovery
    }

    /// Whose work this is. Signing out ends it, so nothing half done for one account carries on under the next.
    private struct Turn { let account: String, number: Int }
    private struct Ended: Error {}
    private var turns = 0

    private func begin() async -> Turn? {
        let number = turns
        guard let account = await service.signedInAccountID(), number == turns else { return nil }
        self.account = account
        return Turn(account: account, number: number)
    }

    /// After anything that waited, before anything that's kept.
    private func check(_ turn: Turn) async throws {
        guard turn.number == turns, await service.signedInAccountID() == turn.account, turn.number == turns else { throw Ended() }
    }

    /// True when this account owns the device and can still give it up.
    public private(set) var canRelease = false
    /// True on the other-account screen when this account has a recovery key to prove the content with.
    public private(set) var canProveOwnership = false
    /// Called once this device has joined, so sync can start.
    public var onJoined: (() async -> Void)?
    /// The right recovery key is in hand. Two-factor makes its way back in from it then, and keeps only that.
    @ObservationIgnored var onRecoveryKey: ((RecoveryKey, _ account: String) async -> Void)?
    /// Someone signed in or out, or the device changed hands, so what it keeps for them may have changed.
    public var onOwnerChanged: (() async -> Void)?

    private let service: any KeyBackupService
    private let content: any ContentKeyAccess
    private let saved: SavedRecoveryKeys
    private let now: @Sendable () -> Date
    private let marks: UserDefaults
    /// The accounts whose key was made on this device and not copied anywhere yet.
    private static let copyDueKey = "account.recoveryKeyCopyDue"
    /// The name of the recovery key this device made or joined with. The only one it would ever put a lost backup back with.
    private static let usedKey = "account.recoveryKeyUsed"
    /// The account and backup whose Matrix copy hasn't been confirmed.
    private static let matrixDueKey = "account.recoveryKeyMatrixDue"
    private var copiesDue: Set<String>
    private var account: String?
    /// Whether this device holds anything encrypted, as of the last look.
    public private(set) var hasContent = false
    /// Whether this device holds the recovery key, so Account can show it.
    public private(set) var isKeyHere = false
    /// Whether a forgotten password can be replaced with this key. False when the server has a different one on
    /// file, which only a new password clears. Nil until it's known.
    public private(set) var canResetPassword: Bool?
    private var needsProof = false
    var offersResetEnrollment: Bool {
        needsProof && isKeyHere && canResetPassword == nil && verifiedFingerprint != nil
            && verifiedFingerprint == existing?.backup.fingerprint
    }

    func enrollReset(using register: @MainActor (String, String) async throws -> Bool) async throws {
        guard offersResetEnrollment, let turn = await begin(), let existing,
              let recovery = saved.opening(existing.backup, account: turn.account) else { throw AccountError.failed }
        let match = try await register(turn.account, PasswordResetKey(recovery).publicKey)
        try await check(turn)
        guard verifiedFingerprint == existing.backup.fingerprint else { throw AccountError.failed }
        canResetPassword = match
        needsProof = false
        if !match { throw AccountError.wrongRecoveryKey }
    }
    private var loading: Task<Void, Never>?
    private var existing: FetchedBackup?
    /// Set only after this device has joined and kept the verified key for this backup.
    private var verifiedFingerprint: String?
    private var confirmedWrite: (fingerprint: String, date: Date)?
    /// Which account said the content here is theirs. A "yes" proves nothing, so it's held only in
    /// memory, the claim waits until setup or joining succeeds, and it never carries over to anyone else.
    private var ownershipConfirmedBy: String?

    public init(
        service: any KeyBackupService, content: any ContentKeyAccess, saved: SavedRecoveryKeys,
        marks: UserDefaults = .standard, now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.service = service
        self.content = content
        self.saved = saved
        self.now = now
        self.marks = marks
        copiesDue = Set(marks.stringArray(forKey: Self.copyDueKey) ?? [])
    }

    /// One reminder to keep a copy somewhere else, on the Home of the device that made the key. It goes for good
    /// once they do, or say not now.
    public var remindsToCopy: Bool { isKeyHere && account.map(copiesDue.contains) == true }
    public func settleCopy() {
        guard let account else { return }
        copiesDue.remove(account)
        marks.set(Array(copiesDue), forKey: Self.copyDueKey)
    }
    private func remindToCopy(_ account: String) {
        copiesDue.insert(account)
        marks.set(Array(copiesDue), forKey: Self.copyDueKey)
    }

    private func isMatrixDue(_ account: String?) -> Bool {
        pendingMatrixReplacement(for: account) != nil
    }
    private func pendingMatrixReplacement(for account: String?) -> (fingerprint: String, replacingKeyID: String?)? {
        guard let account, let raw = marks.string(forKey: Self.matrixDueKey) else { return nil }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts[0] == account else { return nil }
        return (parts[1], parts.count >= 3 && !parts[2].isEmpty ? parts[2] : nil)
    }
    private func setMatrixDue(_ due: Bool, _ backup: KeyBackup, _ account: String, replacing oldKeyID: String? = nil) {
        if due {
            let suffix = oldKeyID.map { "/\($0)" } ?? ""
            marks.set("\(account)/\(backup.fingerprint)\(suffix)", forKey: Self.matrixDueKey)
        } else if isMatrixDue(account) {
            marks.removeObject(forKey: Self.matrixDueKey)
        }
    }
    private func restoreMatrixDue(_ previous: String?) {
        if let previous {
            marks.set(previous, forKey: Self.matrixDueKey)
        } else {
            marks.removeObject(forKey: Self.matrixDueKey)
        }
    }

    /// The key this device used before, if it's still kept here.
    private func used(_ account: String) -> RecoveryKey? {
        marks.string(forKey: Self.usedKey).flatMap { saved.named($0, account: account) }
    }

    /// This device has just joined content made on another one, so its first sync brings things over.
    public private(set) var hasJustJoined = false

    /// The recovery key kept on this device, for the person to see or copy. The screen asks for Face ID first.
    func savedKey() async -> RecoveryKey? {
        guard let account = await service.signedInAccountID() else { return nil }
        if let existing { return saved.opening(existing.backup, account: account) }
        // One that isn't backed up yet. Any other time, a kept key that hasn't been checked could be the wrong one.
        return phase == .notSetUp ? used(account) : nil
    }

    /// The key kept here for a username, for someone who forgot their password. The screen asks for Face ID first.
    func savedKey(username: String) -> RecoveryKey? { saved.newest(username: username, preferring: marks.string(forKey: Self.usedKey)) }

    /// At launch, before anything else can sign in. Old installs get their owner here, once.
    public func settleDevice() async {
        try? await content.settleExistingInstall(signedInAccount: await service.signedInAccountID())
    }

    /// After a sign-in. An empty device simply belongs to whoever arrived. A device with content
    /// doesn't, because that content could be someone else's, so `load` asks. Either way this ends the
    /// first-launch rule, so a later launch can't mistake this session for an old install's.
    public func accountSignedIn() async {
        // Whatever was under way for the account before this one stops at its next step.
        await loading?.value
        await claimIfEmpty()
        await onOwnerChanged?()
    }

    private func claimIfEmpty() async {
        guard let account = await service.signedInAccountID() else { return }
        do {
            try await content.settleExistingInstall(signedInAccount: nil)
            guard try await content.keyOwner() == nil, try await !content.hasSealedContent() else { return }
            try await content.claim(for: account)
        } catch {
            // Nothing is claimed, so `load` falls back to asking.
        }
    }

    public func accountSignedOut() async {
        turns += 1
        verifiedFingerprint = nil
        existing = nil
        account = nil
        hasContent = false
        ownershipConfirmedBy = nil
        isKeyHere = false
        needsProof = false
        canResetPassword = nil
        phase = .checking
        hasJustJoined = false
        await onOwnerChanged?()
    }

    /// The signed-in account, if this device's key is theirs.
    public func deviceOwner() async -> String? {
        guard let account = await service.signedInAccountID(), let owner = try? await content.keyOwner(), owner == account else { return nil }
        return account
    }

    /// Whether this device may sync: it has to belong to the signed-in account and have joined.
    public func deviceCanSync() async -> Bool {
        guard let account = await service.signedInAccountID(),
              let owner = try? await content.keyOwner(), owner == account,
              let joined = try? await content.joinedBackup()
        else { return false }
        return !joined.isEmpty
    }

    /// Opening the sheet must not restart an already completed server check.
    func openRecoverySheet() async {
        if case .ready = phase { return }
        guard phase != .working else { return }
        await load()
    }

    var canUseRecoveryCopy: Bool {
        guard isKeyHere, let verifiedFingerprint, verifiedFingerprint == existing?.backup.fingerprint else { return false }
        switch phase {
        case .checking, .ready: return true
        default: return false
        }
    }

    /// Finds out where this account's key stands and does whatever it can alone: makes the key for an account
    /// without one, or joins this device when the key is kept here. One at a time, so two screens opening
    /// together never make two keys.
    public func load() async {
        await next { await self.read(copying: true) }
    }

    /// Before Home opens after a sign-in. The Matrix copy waits for the next `load`, so a slow server never holds
    /// Home up.
    /// `typed` is a key the person just used to replace their password, so they aren't asked for it twice.
    public func joinIfPossible(with typed: RecoveryKey? = nil) async {
        await next { await self.read(copying: false, typed: typed) }
    }

    /// Each time the app opens or comes back: tries again whatever hasn't worked yet. A device that has joined
    /// and holds the key only makes sure the password-reset key is on file, once a launch, and that the second copy is.
    public func settle() async {
        let isReady = if case .ready = phase { true } else { false }
        let current = await service.signedInAccountID()
        if !isMatrixDue(current) {
            if isReady, !isKeyHere || canResetPassword != nil { return }
            if !isReady, await deviceCanSync() {
                guard canResetPassword == nil, let account = await service.signedInAccountID(), saved.hasAny(account: account) else { return }
                return await joinIfPossible()
            }
        }
        await load()
    }

    /// A new password clears the password-reset key, whoever changed it. This puts the right one back.
    func passwordChanged() async {
        needsProof = false
        canResetPassword = nil
        await settle()
    }

    /// Work asked for under one sign-in never starts under another.
    private func next(_ work: @escaping @MainActor () async -> Void) async {
        let previous = loading, number = turns
        let task = Task {
            await previous?.value
            guard number == turns else { return }
            await work()
        }
        loading = task
        await task.value
    }

    private func read(copying: Bool, mayMake: Bool = true, typed: RecoveryKey? = nil) async {
        phase = .checking
        lastBackup = nil
        notice = nil
        isBackupMissing = false
        guard let turn = await begin() else {
            phase = .unavailable
            return
        }
        do {
            try await read(turn, copying: copying, mayMake: mayMake, typed: typed)
        } catch where error is Ended || turn.number != turns {
            // Someone else's now. What happens next is up to them.
        } catch {
            phase = .unavailable
        }
    }

    private func read(_ turn: Turn, copying: Bool, mayMake: Bool, typed: RecoveryKey?) async throws {
        let account = turn.account
        canRelease = false
        canProveOwnership = false
        hasContent = try await content.hasSealedContent()
        try await check(turn)
        if let owner = try await content.keyOwner(), owner != account {
            if hasContent {
                let theirs = try? await service.fetchBackup(for: account)
                try await check(turn)
                existing = theirs
                canProveOwnership = existing != nil
                phase = .otherAccount
                return
            }
            // Nothing here to protect, so the device passes on with a key of its own.
            try await check(turn)
            try await content.resetEmptyDevice()
        } else if try await content.keyOwner() == account {
            canRelease = try await content.joinedBackup() == nil
        } else if ownershipConfirmedBy != account, hasContent {
            phase = .confirmingOwnership
            return
        }
        let joined = try await content.joinedBackup()
        let answer = try await service.fetchBackup(for: account)
        try await check(turn)
        guard let fetched = answer else {
            existing = nil
            let kept = used(account)
            // A device that joined a backup the servers no longer have never swaps the person's key for a new
            // one by itself: only the same key again, or a new one they ask for.
            if mayMake, joined == nil || kept != nil {
                await make(kept, turn, copying: copying)
            } else {
                isKeyHere = kept != nil
                phase = .notSetUp
            }
            return
        }
        existing = fetched
        let kept = saved.opening(fetched.backup, account: account) ?? typed.flatMap { fetched.backup.opens(with: $0) ? $0 : nil }
        // The whole backup is compared, not its ID, so a swapped copy never counts as this one and
        // never gets pushed over the good copy on the other server.
        if joined == fetched.backup.fingerprint {
            if let kept { try await keep(kept, turn) }
            try await finish(fetched, turn, copying: copying)
        } else if let kept {
            await join(fetched, with: kept, turn, copying: copying)
        } else {
            phase = .needsKey
        }
    }

    private func finish(_ fetched: FetchedBackup, _ turn: Turn, copying: Bool) async throws {
        if copying {
            let copies = await copies(of: fetched, for: turn.account)
            try await check(turn)
            phase = .ready(copies)
        } else {
            phase = .checking
        }
    }

    /// Keeps a key known to open this account's backup, and puts what's made from it where it's needed.
    private func keep(_ recovery: RecoveryKey, _ turn: Turn) async throws {
        let username = await service.signedInUsername()
        try await check(turn)
        marks.set(SavedRecoveryKeys.name(turn.account, recovery), forKey: Self.usedKey)
        do {
            try saved.save(recovery, account: turn.account, username: username, madeAt: nil)
            saved.removeOthers(account: turn.account, than: recovery)
            verifiedFingerprint = existing?.backup.fingerprint
            isKeyHere = true
        } catch {
            // The person typed it, so they have it. Account says this device doesn't.
            isKeyHere = false
        }
        await onRecoveryKey?(recovery, turn.account)
        try await check(turn)
        guard let key = try? PasswordResetKey(recovery).publicKey else { return }
        let isOnFile: Bool?
        do {
            isOnFile = try await service.setPasswordResetKey(key, for: turn.account)
        } catch is ResetProofRequired {
            try await check(turn)
            needsProof = true
            canResetPassword = nil
            return
        } catch { return }
        try await check(turn)
        if isOnFile != nil { needsProof = false }
        canResetPassword = isOnFile
    }

    /// Lets the screen carry on. Nothing is written, because an answer can be wrong.
    public func confirmOwnership() async {
        ownershipConfirmedBy = await service.signedInAccountID()
        await load()
    }

    public func declineOwnership() {
        canProveOwnership = false
        phase = .otherAccount
    }

    /// For a device claimed by the wrong account. Sign in with the right one afterwards.
    public func release() async {
        do {
            guard let account = await service.signedInAccountID() else { return }
            try await content.release(by: account)
            ownershipConfirmedBy = nil
            await onOwnerChanged?()
            await load()
        } catch {
            notice = "This device couldn't be released."
        }
    }

    /// A recovery key that opens the content here proves it's this account's, whoever claimed it first.
    public func proveOwnership(_ typed: String) async {
        guard let existing, let turn = await begin() else { return }
        guard let recovery = try? RecoveryKey(encoded: typed), existing.backup.opens(with: recovery) else {
            notice = "That's not the recovery key for this account."
            return
        }
        do {
            try await content.reassign(to: turn.account, provenBy: try existing.backup.open(with: recovery))
            ownershipConfirmedBy = turn.account
            await enter(typed)
        } catch {
            notice = "That recovery key doesn't open what's on this device, so it stays as it is."
        }
    }

    private func copies(of fetched: FetchedBackup, for account: String) async -> BackupCopies {
        let supabase = fetched.inSupabase ? true : await service.restoreSupabaseCopy(fetched.backup, for: account)
        let pending = pendingMatrixReplacement(for: account)
        let matrix: Bool
        if let replacingKeyID = pending?.replacingKeyID, pending?.fingerprint == fetched.backup.fingerprint {
            matrix = await service.replaceBackupInMatrix(fetched.backup, replacing: replacingKeyID, for: account)
            setMatrixDue(!matrix, fetched.backup, account, replacing: matrix ? nil : replacingKeyID)
        } else {
            matrix = await service.copyBackupToMatrix(fetched.backup, for: account)
            // Kept across launches, so a copy that never got there is tried again.
            setMatrixDue(!matrix, fetched.backup, account)
        }
        // Only a confirmed write gets today's date. Reading an existing row isn't a backup.
        let fingerprint = fetched.backup.fingerprint
        if matrix || (supabase && !fetched.inSupabase) {
            confirmedWrite = (fingerprint, Date())
        }
        let known = confirmedWrite?.fingerprint == fingerprint ? confirmedWrite?.date : nil
        lastBackup = [known, fetched.savedAt].compactMap { $0 }.max()
        return BackupCopies(supabase: supabase, matrix: matrix)
    }

    /// Outcome of replacing the recovery key (ACC-05).
    public enum ReplaceResult: Equatable {
        case replaced(matrixUpdated: Bool)
        case needsCode
        case failed(String)
    }

    /// Atomically replaces the recovery key backup and reset credentials while keeping the same `ContentRootKey`.
    /// Proves ownership of the OLD recovery key with a server-issued one-time challenge, and retains BOTH keys
    /// until reading back and opening the stored backup confirms which key works (Closing item 25).
    public func replaceKey(
        twoFactorCode: String? = nil,
        proveTwoFactor: (@MainActor (String) async throws -> Void)? = nil
    ) async -> ReplaceResult {
        var result: ReplaceResult = .failed("Your recovery key couldn’t be replaced right now. Nothing changed.")
        await next {
            result = await self.performReplace(twoFactorCode: twoFactorCode, proveTwoFactor: proveTwoFactor)
        }
        return result
    }

    private func performReplace(
        twoFactorCode: String?,
        proveTwoFactor: (@MainActor (String) async throws -> Void)?
    ) async -> ReplaceResult {
        guard canUseRecoveryCopy, let old = existing, let turn = await begin() else {
            return .failed("Your recovery key isn’t ready to replace right now. Nothing changed.")
        }
        guard let oldRecovery = saved.opening(old.backup, account: turn.account) else {
            return .failed("Your current recovery key isn’t saved on this iPhone. Nothing changed.")
        }
        let previousPhase = phase
        let account = turn.account
        notice = nil
        phase = .working

        // Finish any pending Matrix rotation first so a second replacement never strands Matrix on an older key (Closing item 27).
        if let pending = pendingMatrixReplacement(for: account) {
            let cleared: Bool
            if pending.fingerprint == old.backup.fingerprint {
                if let replacingKeyID = pending.replacingKeyID {
                    cleared = await service.replaceBackupInMatrix(old.backup, replacing: replacingKeyID, for: account)
                } else {
                    cleared = await service.copyBackupToMatrix(old.backup, for: account)
                }
            } else {
                cleared = false
            }
            if cleared {
                setMatrixDue(false, old.backup, account)
            } else {
                phase = pending.fingerprint == old.backup.fingerprint
                    ? .ready(BackupCopies(supabase: old.inSupabase, matrix: false))
                    : previousPhase
                return .failed("Totality is still updating your last recovery key. Try again when you're online.")
            }
        }

        if let twoFactorCode, let proveTwoFactor {
            do {
                try await proveTwoFactor(twoFactorCode)
                try await check(turn)
            } catch where error is Ended || turn.number != turns {
                return .failed(AccountError.signInEnded.message)
            } catch let error as AccountError {
                phase = previousPhase
                return .failed(error.message)
            } catch {
                phase = previousPhase
                return .failed(AccountError.wrongCode.message)
            }
        }

        // Older accounts may have no password-reset key on file yet; register the OLD key's public half first.
        // set_password_reset_key only succeeds when none exists, so a different key on file is refused.
        if canResetPassword != true {
            guard let oldResetPublic = try? PasswordResetKey(oldRecovery).publicKey else {
                phase = previousPhase
                return .failed("Couldn’t verify your current recovery key. Nothing changed.")
            }
            let registered = try? await service.setPasswordResetKey(oldResetPublic, for: account)
            guard registered == true else {
                phase = previousPhase
                return .failed(
                    registered == false
                        ? "Your recovery key doesn’t match the one on file for password resets. Change your password first, then try again."
                        : needsProof ? "Turn on Forgot password in Account first." : "Couldn’t reach Totality to verify your recovery key. Nothing changed."
                )
            }
            canResetPassword = true
        }

        var candidate: RecoveryKey?
        var submitted = false
        let previousMatrixDue = marks.string(forKey: Self.matrixDueKey)
        do {
            try await requireOwnership(turn)
            let rootKey = try await content.rootKey()
            let newRecovery = try RecoveryKey.generate()
            let newBackup = try KeyBackup.seal(rootKey, with: newRecovery)
            let passwordKey = try PasswordResetKey(newRecovery).publicKey
            let twoFactorKey = try TwoFactorResetKey(newRecovery).publicKey
            let username = await service.signedInUsername()
            try await check(turn)

            // Keep the candidate locally alongside the old key before requesting or submitting the swap.
            try saved.save(newRecovery, account: account, username: username, madeAt: now())
            candidate = newRecovery

            let challenge = try await service.beginReplaceBackup(replacing: old.backup.keyID, for: account)
            try await check(turn)
            let signature = try PasswordResetKey(oldRecovery).answerReplaceKeyBackup(
                owner: account,
                challenge: challenge,
                oldKeyID: old.backup.keyID,
                backup: newBackup,
                newPasswordResetKey: passwordKey,
                newTwoFactorResetKey: twoFactorKey
            )

            // Persist the pending Matrix replacement BEFORE submitting so even a lost response + failed
            // readback + app restart still rotates Matrix off the old key on the next load (ACC-05).
            setMatrixDue(true, newBackup, account, replacing: old.backup.keyID)
            submitted = true
            let outcome: ReplaceBackupOutcome
            do {
                outcome = try await service.finishReplaceBackup(
                    challenge: challenge,
                    replacing: old.backup.keyID,
                    backup: newBackup,
                    passwordResetKey: passwordKey,
                    twoFactorResetKey: twoFactorKey,
                    signature: signature,
                    for: account
                )
            } catch {
                // Lost response / transport / 5xx: server may have committed. Reconcile via readback before deleting either key!
                return await reconcileUncertainReplace(
                    account: account,
                    turn: turn,
                    oldBackup: old.backup,
                    newBackup: newBackup,
                    newRecovery: newRecovery,
                    rootKey: rootKey,
                    previousPhase: previousPhase
                )
            }

            switch outcome {
            case .unavailable:
                restoreMatrixDue(previousMatrixDue)
                saved.remove(newRecovery, account: account)
                candidate = nil
                phase = previousPhase
                return .failed(AccountError.recoveryReplacementUnavailable.message)
            case .freshCodeNeeded:
                restoreMatrixDue(previousMatrixDue)
                saved.remove(newRecovery, account: account)
                candidate = nil
                phase = previousPhase
                return .needsCode
            case .conflict:
                restoreMatrixDue(previousMatrixDue)
                saved.remove(newRecovery, account: account)
                candidate = nil
                await read(copying: true, mayMake: false)
                return .failed("Your recovery key was already changed on another device.")
            case .refused:
                restoreMatrixDue(previousMatrixDue)
                saved.remove(newRecovery, account: account)
                candidate = nil
                phase = previousPhase
                return .failed("Your current recovery key couldn’t be verified. Nothing changed.")
            case .replaced:
                return await verifyAndFinishReplace(
                    account: account,
                    turn: turn,
                    oldBackup: old.backup,
                    newBackup: newBackup,
                    newRecovery: newRecovery,
                    rootKey: rootKey,
                    previousPhase: previousPhase
                )
            }
        } catch where error is Ended || turn.number != turns {
            // Only remove the candidate if we never submitted finish; otherwise retain both keys for next reconciliation.
            if !submitted {
                restoreMatrixDue(previousMatrixDue)
                if let candidate { saved.remove(candidate, account: account) }
            }
            return .failed(AccountError.signInEnded.message)
        } catch is SavedRecoveryKeys.NotKept {
            phase = previousPhase
            return .failed("Your new recovery key couldn’t be saved on this device, so nothing changed.")
        } catch let error as AccountError {
            if !submitted {
                restoreMatrixDue(previousMatrixDue)
                if let candidate { saved.remove(candidate, account: account) }
            }
            phase = previousPhase
            return .failed(error.message)
        } catch {
            if !submitted {
                restoreMatrixDue(previousMatrixDue)
                if let candidate { saved.remove(candidate, account: account) }
            }
            phase = previousPhase
            return .failed("Your recovery key couldn’t be replaced. Nothing changed.")
        }
    }

    private func verifyAndFinishReplace(
        account: String,
        turn: Turn,
        oldBackup: KeyBackup,
        newBackup: KeyBackup,
        newRecovery: RecoveryKey,
        rootKey: ContentRootKey,
        previousPhase: Phase
    ) async -> ReplaceResult {
        guard let readback = try? await service.fetchBackup(for: account),
              readback.backup.fingerprint == newBackup.fingerprint,
              (try? readback.backup.open(with: newRecovery)) == rootKey,
              turn.number == turns else {
            // Keep BOTH old and new keys on disk until the next load confirms which backup is live.
            phase = previousPhase
            let message = "Totality couldn’t confirm whether your recovery key changed. Both keys are kept on this iPhone until it checks again."
            notice = message
            return .failed(message)
        }
        return await finalizeVerifiedReplace(
            account: account,
            oldBackup: oldBackup,
            newBackup: readback.backup,
            newRecovery: newRecovery,
            savedAt: readback.savedAt ?? now()
        )
    }

    private func reconcileUncertainReplace(
        account: String,
        turn: Turn,
        oldBackup: KeyBackup,
        newBackup: KeyBackup,
        newRecovery: RecoveryKey,
        rootKey: ContentRootKey,
        previousPhase: Phase
    ) async -> ReplaceResult {
        guard let readback = try? await service.fetchBackup(for: account), turn.number == turns else {
            // Readback also failed — keep BOTH keys safely and never claim nothing changed.
            phase = previousPhase
            let message = "Totality couldn’t confirm whether your recovery key changed. Both keys are kept on this iPhone until it checks again."
            notice = message
            return .failed(message)
        }
        if readback.backup.fingerprint == newBackup.fingerprint,
           (try? readback.backup.open(with: newRecovery)) == rootKey {
            return await finalizeVerifiedReplace(
                account: account,
                oldBackup: oldBackup,
                newBackup: readback.backup,
                newRecovery: newRecovery,
                savedAt: readback.savedAt ?? now()
            )
        }
        // Server still holds a different/old backup; retain both keys so neither working key can be lost if an in-flight write lands late.
        phase = previousPhase
        let message = "Totality couldn’t confirm whether your recovery key changed. Both keys are kept on this iPhone until it checks again."
        notice = message
        return .failed(message)
    }

    private func finalizeVerifiedReplace(
        account: String,
        oldBackup: KeyBackup,
        newBackup: KeyBackup,
        newRecovery: RecoveryKey,
        savedAt: Date
    ) async -> ReplaceResult {
        marks.set(SavedRecoveryKeys.name(account, newRecovery), forKey: Self.usedKey)
        try? await content.markJoined(newBackup.fingerprint)
        // Old key is deleted ONLY AFTER readback verified the stored backup opens the root key with newRecovery.
        saved.removeOthers(account: account, than: newRecovery)
        let fetched = FetchedBackup(backup: newBackup, inSupabase: true, savedAt: savedAt)
        existing = fetched
        verifiedFingerprint = newBackup.fingerprint
        isKeyHere = true
        canResetPassword = true
        remindToCopy(account)
        setMatrixDue(true, newBackup, account, replacing: oldBackup.keyID)
        await onRecoveryKey?(newRecovery, account)

        let matrixOK = await service.replaceBackupInMatrix(newBackup, replacing: oldBackup.keyID, for: account)
        setMatrixDue(!matrixOK, newBackup, account, replacing: matrixOK ? nil : oldBackup.keyID)
        if matrixOK {
            confirmedWrite = (newBackup.fingerprint, now())
            lastBackup = confirmedWrite?.date
        }
        phase = .ready(BackupCopies(supabase: true, matrix: matrixOK))
        if !matrixOK {
            notice = "Your recovery key was replaced. Save a copy of the new one; the second backup copy will finish updating when you’re online."
        }
        return .replaced(matrixUpdated: matrixOK)
    }

    /// For someone whose servers lost their backup, or whose key couldn't be made alone.
    public func makeKey() async {
        await next {
            guard self.phase == .notSetUp, let turn = await self.begin() else { return }
            await self.make(self.used(turn.account), turn, copying: true)
        }
    }

    /// The backup is gone and this device never had what it locked, so a new one would lock the person out of it.
    private struct BackupMissing: Error {}
    /// Then making a key isn't offered here.
    public private(set) var isBackupMissing = false

    /// Makes the recovery key, or uses the one from a try that didn't finish. It's in the Keychain before anything
    /// is sent, so there's never a backup that nobody can open.
    private func make(_ kept: RecoveryKey?, _ turn: Turn, copying: Bool) async {
        phase = .working
        let account = turn.account
        do {
            try await requireOwnership(turn)
            if try await content.joinedBackup() == nil, try await service.hasUploadedContent(for: account) { throw BackupMissing() }
            let recovery = try kept ?? RecoveryKey.generate()
            let backup = try KeyBackup.seal(try await content.rootKey(), with: recovery)
            let username = await service.signedInUsername()
            try await check(turn)
            marks.set(SavedRecoveryKeys.name(account, recovery), forKey: Self.usedKey)
            try saved.save(recovery, account: account, username: username, madeAt: kept == nil ? now() : nil)
            isKeyHere = true
            if kept == nil { remindToCopy(account) }
            // Until the second copy is confirmed.
            setMatrixDue(true, backup, account)
            try await service.saveBackup(backup, for: account)
            let fetched = FetchedBackup(backup: backup, inSupabase: true, savedAt: now())
            try await check(turn)
            // Claimed only now, so a failed attempt leaves no mark on the device.
            try await content.claim(for: account)
            try await content.markJoined(backup.fingerprint)
            try await check(turn)
            existing = fetched
            try await keep(recovery, turn)
            try await finish(fetched, turn, copying: copying)
            await onOwnerChanged?()
            await onJoined?()
        } catch where error is Ended || turn.number != turns {
        } catch is BackupMissing {
            isKeyHere = false
            isBackupMissing = true
            phase = .notSetUp
        } catch ContentKeyError.otherAccount {
            phase = .otherAccount
        } catch KeyStoreError.keyMissing {
            phase = .notSetUp
            notice = "This device has encrypted content but not the key that opens it, so it can't start a new recovery key."
        } catch AccountError.backupExists {
            // Another device finished first. Its key is the one that counts, and it may be here already.
            isKeyHere = false
            await read(copying: copying, mayMake: false)
        } catch is SavedRecoveryKeys.NotKept {
            isKeyHere = false
            phase = .notSetUp
            notice = "Your recovery key couldn’t be saved on this device, so it wasn’t made."
        } catch let error as AccountError {
            phase = .notSetUp
            notice = error.message
        } catch {
            phase = .notSetUp
            notice = "Your recovery key may not have been backed up. Totality will try again."
        }
    }

    /// Checks without writing anything, so nothing is claimed by an attempt that goes on to fail.
    private func requireOwnership(_ turn: Turn) async throws {
        try await check(turn)
        if let owner = try await content.keyOwner(), owner != turn.account { throw ContentKeyError.otherAccount }
    }

    /// Joins this device with the key the person typed.
    public func enter(_ typed: String) async {
        guard let existing else { return }
        guard let recovery = try? RecoveryKey(encoded: typed) else {
            notice = "That isn't a recovery key. Check each character."
            return
        }
        guard existing.backup.opens(with: recovery) else {
            notice = "That's not the recovery key for this account."
            return
        }
        await next {
            guard self.existing == existing, let turn = await self.begin() else { return }
            await self.join(existing, with: recovery, turn, copying: true)
        }
        settleCopy()
    }

    /// Moves anything sealed under this device's old key. It can take a while.
    private func join(_ fetched: FetchedBackup, with recovery: RecoveryKey, _ turn: Turn, copying: Bool) async {
        notice = nil
        phase = .working
        do {
            try await requireOwnership(turn)
            let report = try await content.adopt(try fetched.backup.open(with: recovery))
            try await check(turn)
            try await content.claim(for: turn.account)
            try await content.markJoined(fetched.backup.fingerprint)
            try await check(turn)
            hasJustJoined = true
            // Preserve a persisted pending Matrix replacement marker for this backup so reload rotates instead of overwriting.
            if !copying, pendingMatrixReplacement(for: turn.account)?.fingerprint != fetched.backup.fingerprint {
                setMatrixDue(true, fetched.backup, turn.account)
            }
            try await keep(recovery, turn)
            try await finish(fetched, turn, copying: copying)
            if report.unreadable > 0 {
                notice = "\(report.unreadable) items can't be opened with this key. They're untouched."
            }
            await onOwnerChanged?()
            await onJoined?()
        } catch where error is Ended || turn.number != turns {
        } catch ContentKeyError.otherAccount {
            phase = .otherAccount
        } catch ContentKeyError.keyDoesNotOpenContent {
            phase = .needsKey
            notice = "This recovery key doesn't open what's on this device. Nothing was changed."
        } catch {
            phase = .needsKey
            notice = "This device didn't finish joining, but nothing was lost. Try again."
        }
    }
}
