import Foundation
import Observation
import TotalityCore

/// Turning two-factor on and off, from the Account page. Codes are passed straight through and never kept.
/// The setup key lives here only while its screen is up.
@MainActor
@Observable
public final class TwoFactorModel {
    public enum Phase: Equatable {
        case loading
        /// The server couldn't be asked, so nothing is assumed either way.
        case failed
        case off
        case on(since: Date)
    }

    public enum Purpose: Equatable { case move, turnOff, confirmRecoveryKey }

    public enum Step: Equatable {
        case status
        case makeRecoveryKey
        case enterRecoveryKey
        case scan(TwoFactorSetup)
        case newCode(TwoFactorSetup)
        case currentCode(Purpose)
    }

    public private(set) var phase = Phase.loading
    public private(set) var step = Step.status
    public private(set) var isWorking = false
    public var notice: String?
    /// False when two-factor is on but its recovery key was never confirmed, as when the connection dropped just
    /// then. The server refuses the recovery key until a code confirms it.
    public private(set) var recoveryReady = true
    /// "Not now" on the Account page's card. It never hides one that's required.
    public private(set) var promptHidden: Bool
    /// The name of a public group this person owns or helps run, which needs two-factor. The app sets it, so
    /// Account never imports Groups.
    @ObservationIgnored public var managedPublicGroup: (@MainActor () -> String?)?
    /// Runs a change, then signs out everything else, Messages included. Returns whether all of it worked.
    @ObservationIgnored var endingOthers: (@MainActor (_ change: @MainActor () async throws -> Void) async throws -> Bool)?

    let backup: BackupModel
    private let service: any TwoFactorService
    private let marks: UserDefaults
    private var isMoving = false
    var setupActionTitle: String { isMoving ? "Move to this app" : "Turn on" }
    /// What to do once the recovery key is typed.
    private var afterRecoveryKey = Purpose.confirmRecoveryKey
    static let promptHiddenKey = "account.twoFactorPromptHidden"
    static let resetKeysKey = "account.twoFactorResetKeys"

    public init(service: any TwoFactorService, backup: BackupModel, marks: UserDefaults = .standard) {
        self.service = service
        self.backup = backup
        self.marks = marks
        promptHidden = marks.bool(forKey: Self.promptHiddenKey)
        backup.onRecoveryKey = { [weak self] key, account in await self?.remember(key, for: account) }
    }

    public var requiredBy: String? { managedPublicGroup?() }
    public var showsPrompt: Bool { phase == .off && (requiredBy != nil || !promptHidden) }

    public var statusLabel: String? {
        switch phase {
        case .loading, .failed: nil
        case .off: TwoFactorPolicy.statusLabel(enabled: false, isPublicGroupManager: requiredBy != nil)
        case .on: TwoFactorPolicy.statusLabel(enabled: true, isPublicGroupManager: requiredBy != nil)
        }
    }

    public func hidePrompt() { setPromptHidden(true) }
    /// After the recovery key turned it off, the card comes back so it can be set up again.
    func showPromptAgain() { setPromptHidden(false) }

    private func setPromptHidden(_ hidden: Bool) {
        promptHidden = hidden
        marks.set(hidden, forKey: Self.promptHiddenKey)
    }

    /// Someone else may be signed in now.
    func forget() {
        phase = .loading
        step = .status
        notice = nil
        isMoving = false
        recoveryReady = true
    }

    public func load() async {
        do {
            let since = try await service.twoFactorSince()
            if since != nil {
                let onFile = try await service.twoFactorResetKey(), known = await knownResetKey()
                recoveryReady = onFile != nil && (known == nil || known == onFile)
            }
            phase = since.map { .on(since: $0) } ?? .off
        } catch {
            phase = .failed
        }
    }

    func openFromAccount(startsMove: Bool) async {
        await load()
        guard startsMove, !Task.isCancelled, case .on = phase, step == .status else { return }
        await move()
    }

    public func tryAgain() async {
        phase = .loading
        await load()
    }

    /// Stops at whatever is missing: a recovery key, proof this device has the right one, or nothing, and then
    /// the new authenticator's key.
    public func turnOn() async {
        await work {
            // Another device may have turned it on already.
            if let since = try await service.twoFactorSince() {
                phase = .on(since: since)
                step = .status
                return
            }
            guard try await service.recoveryIsReady() else { throw AccountError.twoFactorUnavailable }
            if case .ready = backup.phase {} else { await backup.load() }
            switch backup.phase {
            case .ready: break
            case .unavailable: throw AccountError.offline
            default:
                step = .makeRecoveryKey
                return
            }
            guard await knownResetKey() != nil else {
                step = .enterRecoveryKey
                return
            }
            isMoving = false
            step = .scan(try await service.startTwoFactor())
        }
    }

    public func enterRecoveryKey(_ typed: String) async {
        guard backup.verify(typed), let key = try? RecoveryKey(encoded: typed) else {
            notice = AccountError.wrongRecoveryKey.message
            return
        }
        guard let account = await service.signedInAccountID() else { return }
        await backup.keepTyped(typed)
        await remember(key, for: account)
        if case .on = phase { ask(for: afterRecoveryKey) } else { await turnOn() }
    }

    /// Two-factor is on without a way back in.
    public func confirmRecoveryKey() async { await askWithRecoveryKey(.confirmRecoveryKey) }

    /// Moving ends the old codes, so the way back in has to be sure first.
    public func move() async { await askWithRecoveryKey(.move) }

    private func askWithRecoveryKey(_ purpose: Purpose) async {
        afterRecoveryKey = purpose
        guard await knownResetKey() == nil else { return ask(for: purpose) }
        await work {
            await backup.load()
            switch backup.phase {
            case .ready: step = .enterRecoveryKey
            case .unavailable: throw AccountError.offline
            default: step = .makeRecoveryKey
            }
        }
    }

    /// A screenshot can replace the setup between the tap and the task running.
    func submitSetupCode(_ typed: String, for setup: TwoFactorSetup) async {
        guard !isWorking, step == .scan(setup), let code = Self.code(typed) else { return }
        next()
        await confirm(code)
    }

    public func next() {
        guard case .scan(let setup) = step else { return }
        notice = nil
        step = .newCode(setup)
    }

    /// A picture of the setup key could make every code, so that key is thrown away.
    public func setupKeyWasCaptured() async {
        guard case .scan(let old) = step, !isWorking else { return }
        await work {
            await service.cancelTwoFactor(old)
            step = .scan(try await service.startTwoFactor())
            notice = "That key was in a screenshot, so here’s a new one. Delete the old one from your app if you added it."
        }
        // The old one is gone, so its picture mustn't stay up if a new one couldn't be made.
        if case .scan(old) = step { step = .status }
    }

    public func confirm(_ code: String) async {
        guard case .newCode(let setup) = step, let code = Self.code(code) else { return }
        await work {
            var problem: String?
            if isMoving {
                try await service.finishTwoFactor(setup, code: code)
                // Both apps work from here until the server has the recovery key for the new one.
                do {
                    try await confirmOnFile()
                    problem = await removeOld()
                } catch {
                    recoveryReady = false
                    problem = AccountError.moveNotFinished.message
                }
            } else if let endingOthers {
                if try await !endingOthers({ try await self.finish(setup, code: code) }) {
                    problem = "Two-factor is on, but some browser or Messages sign-outs couldn’t be confirmed. Use Sign out all other devices in Devices."
                }
            } else {
                try await finish(setup, code: code)
            }
            if case .on = phase {} else { phase = .on(since: .now) }
            step = .status
            isMoving = false
            notice = problem
        }
    }

    /// The recovery key is confirmed with the same code, before anything slower. Until it is, the server refuses it.
    private func finish(_ setup: TwoFactorSetup, code: String) async throws {
        try await service.finishTwoFactor(setup, code: code)
        do { try await confirmOnFile() } catch { recoveryReady = false }
    }

    /// Returns what to say if an old authenticator couldn't be removed.
    private func removeOld() async -> String? {
        do {
            try await service.removeOldAuthenticators()
            return nil
        } catch {
            return AccountError.oldAuthenticatorStillWorks.message
        }
    }

    func ask(for purpose: Purpose) {
        // An owner or admin of a public group can move it to another app but not turn it off.
        guard case .on = phase, purpose != .turnOff || requiredBy == nil else { return }
        notice = nil
        step = .currentCode(purpose)
    }

    /// Confirms a fresh authenticator code for sensitive actions outside two-factor setup (e.g., rotating the recovery key).
    public func proveFreshCode(_ code: String) async throws {
        guard let valid = Self.code(code) else { throw AccountError.wrongCode }
        try await service.proveTwoFactor(code: valid)
    }

    public func enterCurrentCode(_ code: String) async {
        guard case .currentCode(let purpose) = step, let code = Self.code(code) else { return }
        await work {
            switch purpose {
            case .move:
                try await service.proveTwoFactor(code: code)
                // The server has to take the recovery key now, or nothing starts.
                try await confirmOnFile()
                isMoving = true
                step = .scan(try await service.startTwoFactor())
            case .confirmRecoveryKey:
                try await service.proveTwoFactor(code: code)
                try await confirmOnFile()
                step = .status
                // Finishes a move that stopped here.
                notice = await removeOld()
            case .turnOff:
                guard requiredBy == nil, case .on = phase else {
                    step = .status
                    return
                }
                try await service.turnOffTwoFactor(code: code)
                phase = .off
                step = .status
                setPromptHidden(true)
            }
        }
    }

    /// Returns false when there's nothing to go back to here, so the screen closes.
    public func back() -> Bool {
        notice = nil
        switch step {
        case .status:
            return false
        case .newCode(let setup):
            step = .scan(setup)
        case .scan(let setup):
            step = .status
            isMoving = false
            Task { await service.cancelTwoFactor(setup) }
        case .makeRecoveryKey, .enterRecoveryKey, .currentCode:
            step = .status
        }
        return true
    }

    /// Six digits, or nil. Digits from any keyboard count.
    static func code(_ typed: String) -> String? {
        let digits = digits(in: typed)
        return digits.count == 6 ? digits : nil
    }

    static func digits(in typed: String) -> String {
        typed.compactMap { $0.wholeNumberValue }.filter { (0...9).contains($0) }.map(String.init).joined()
    }

    // MARK: - The way back in

    /// Puts the key on file for the authenticator that just gave a code. The server takes it from nobody else.
    private func confirmOnFile() async throws {
        guard let known = await knownResetKey() else { throw AccountError.failed }
        try await service.setTwoFactorResetKey(known)
        recoveryReady = true
    }

    /// Keeps the public half of the key made from the recovery key on this device. It isn't secret.
    private func remember(_ recovery: RecoveryKey, for account: String) async {
        guard let key = try? TwoFactorResetKey(recovery).publicKey, await service.signedInAccountID() == account else { return }
        var known = marks.dictionary(forKey: Self.resetKeysKey) as? [String: String] ?? [:]
        known[account] = key
        marks.set(known, forKey: Self.resetKeysKey)
    }

    private func knownResetKey() async -> String? {
        guard let account = await service.signedInAccountID() else { return nil }
        return (marks.dictionary(forKey: Self.resetKeysKey) as? [String: String])?[account]
    }

    private func work(_ change: () async throws -> Void) async {
        guard !isWorking else { return }
        isWorking = true
        notice = nil
        defer { isWorking = false }
        do {
            try await change()
        } catch {
            notice = (error as? AccountError ?? .failed).message
        }
    }
}
