import Foundation
import Observation
import TotalityCore

/// What the account screens show. Signing in and out never touches notes or their keys.
@MainActor
@Observable
public final class AccountModel {
    public enum Phase: Equatable {
        case loading
        case signedOut
        case signedIn(username: String)
    }

    /// Where a sign-in is up to. An account with two-factor on needs a code after its password, or the recovery
    /// key if the authenticator is lost.
    public enum SignInStep: Equatable {
        case password, code, recoveryKey
    }

    /// Matches `minimum_password_length` in supabase/config.toml.
    public static let minimumPasswordLength = 12
    /// The server's hash only reads this many bytes, and it refuses anything longer.
    private static let maximumPasswordBytes = 72

    public private(set) var phase = Phase.loading {
        didSet {
            if case .signedIn = phase, !hasSignedInHere { rememberSignedInHere(true) }
            guard case .signedIn(let old) = oldValue, phase != oldValue else { return }
            resetCodeRequested = false
            deviceRevision += 1
            registeredDevices = []
            deletionRevision += 1
            deletionStatus = nil
            deletionCheck = .checking
            onAccountLeft?(old)
        }
    }
    /// Whether someone has signed in on this device and not signed out since. The sign-in page shows
    /// only when this is false (owner, 2026-11-25), so a session that lapses or a Keychain read that fails
    /// just after launch opens Home, where Account still offers to sign in, rather than the sign-in page.
    /// It's a flag on this device and holds no username, token or password.
    public private(set) var hasSignedInHere: Bool
    /// Called once the signed-in account signs out or is replaced, with the username that left. Anything
    /// the app keeps per account (Social, shared lists, Messages' connection) must drop it here, so the
    /// next account never sees or acts as this one.
    public var onAccountLeft: (@MainActor (String) -> Void)?
    /// Runs just before signing out, while the session can still reach the server: this phone stops
    /// being registered for the account's pushes.
    @ObservationIgnored public var willSignOut: (@MainActor () async -> Void)?
    @ObservationIgnored public var signOutFailed: (@MainActor () -> Void)?
    @ObservationIgnored public var revokeOtherMatrixSessions: (@MainActor (_ username: String) async -> Bool)?
    @ObservationIgnored public var revokeMatrixDevice: (@MainActor (_ username: String, _ device: String) async -> Bool)?
    public private(set) var isWorking = false
    /// False after sign-in if this device could not be added. Signing in still counts.
    public private(set) var deviceRegistered = false
    public private(set) var profile: Profile?
    /// True when the profile couldn't be read, so the screen can offer another try.
    public private(set) var profileFailed = false
    public var notice: String? {
        didSet { if notice == nil { problemField = nil } }
    }
    /// The box the notice is about, which gets a red edge.
    public enum Field { case username, password, recoveryKey }
    public private(set) var problemField: Field?
    /// Whether the public web page is up. Nil until the server has said.
    public private(set) var webPage: Bool?
    public private(set) var isChangingWebPage = false
    /// Why the last change to the web page didn't happen, if it didn't.
    public private(set) var webPageProblem: String?
    /// Sign-in-linked Home grid layout for this device kind, loaded straight after sign-in without recovery key.
    public private(set) var syncedHomeLayout: SyncedHomeLayout?

    public static var currentDeviceKind: String {
        #if os(iOS)
        "iphone"
        #else
        "mac"
        #endif
    }

    /// Nil when this build has nothing to back up with.
    public let backup: BackupModel?
    /// Nil when this build has nothing to sync with.
    public let sync: SyncModel?
    public let syncRemote: (any SyncRemote)?
    /// Settings' storage bars. The app sets it, since it reads what other modules hold.
    public var storage: StorageModel? {
        didSet { sync?.storage = storage }
    }
    /// Adds a browser to the account. The app sets it, since it holds the content key.
    public var pairing: PairBrowserModel?
    /// Opens your profile in Social, the one public profile. The app sets it, so Account never imports Social.
    public var onOpenSocialProfile: (@MainActor () -> Void)?
    /// Groups owned by this person that must be handed over before deleting the account (GAP-05 / D5).
    @ObservationIgnored public var ownedGroups: (@MainActor () -> [OwnedGroupBlocker]?)?
    /// Retries loading owned groups when Delete account is waiting on Groups (ACC-14 / GAP-05).
    @ObservationIgnored public var onCheckOwnedGroups: (@MainActor () async -> Void)?
    /// Opens a specific group so the owner can hand it over from Delete account.
    @ObservationIgnored public var onOpenGroup: (@MainActor (String) -> Void)?
    /// Starts exporting a copy of data before deleting the account.
    @ObservationIgnored public var onExportData: (@MainActor () -> Void)?
    /// Unsent outbox items count for the Sign out warning (ACC-14).
    @ObservationIgnored public var unsentOutboxCount: (@MainActor () -> Int)?
    /// Opens Outbox from the Sign out sheet so the person can send waiting items first.
    @ObservationIgnored public var onSendOutboxFirst: (@MainActor () -> Void)?
    /// Connected outside accounts summary (Google, iCloud Mail, Spotify, Bluesky).
    @ObservationIgnored public var connectedAccounts: (@MainActor () -> [ConnectedAccountSummary])?
    /// Clears safe re-downloadable caches (Storage screen).
    @ObservationIgnored public var onClearCache: (@MainActor () async -> Void)?
    /// Optional defaults suite for unified Units (ACC).
    @ObservationIgnored public var unitsDefaults: UserDefaults = .standard
    /// Browsers paired with the website, listed under Devices with Remove.
    public var browsers: BrowsersModel?
    /// Registered phones/Macs for Account → Devices.
    public private(set) var registeredDevices: [AccountDevice] = []
    /// Active account deletion schedule, if one exists (GAP-05 / D5).
    public private(set) var deletionStatus: AccountDeletionStatus?
    enum DeletionCheck { case checking, verified, failed }
    private(set) var deletionCheck = DeletionCheck.checking
    /// True after sign-up until the user taps Start or Set up two-factor on the `You're in` screen.
    public var showWelcomeAfterSignUp = false

    public var showsSetupWelcome: Bool {
        guard case .signedIn = phase else { return false }
        return showWelcomeAfterSignUp
    }

    public func finishWelcome() { showWelcomeAfterSignUp = false }
    /// Nil when this build has nothing to back up with.
    public var twoFactor: TwoFactorModel? {
        didSet { twoFactor?.endingOthers = { [weak self] change in try await self?.endingOtherSessions(change) ?? false } }
    }
    /// True from creating an account until the app has given it its starting Home.
    public private(set) var isNewAccount = false
    public func startedNewAccount() { isNewAccount = false }
    public private(set) var signInStep = SignInStep.password
    /// Whose password was right, while the code is still to come. They aren't signed in.
    private var awaitingCode: String?
    /// The recovery key that just replaced a password, until the sign-in after it finishes, so it isn't asked for twice.
    private var resetKey: RecoveryKey?
    private let service: any AccountService
    public var backgroundStore: (any ProfileBackgroundStore)? { service as? any ProfileBackgroundStore }

    func didChangeBackground(_ key: String?) { profile?.backgroundKey = key }
    /// Usernames whose Matrix address is known to exist, so it's set up once and not on every launch.
    private let marks: UserDefaults
    private static let messagesReadyKey = "account.messagesAccountReady"
    static let signedInHereKey = "account.signedInHere"
    /// The username whose password was just reset, until Messages' other sessions have been ended too.
    static func endOthers(_ username: String) -> String { "account.endOthersAfterReset.\(username)" }
    private var settingUpMessages = false
    private var finishing: Task<Void, Never>?

    public init(
        service: any AccountService, backup: BackupModel? = nil, sync: SyncModel? = nil, syncRemote: (any SyncRemote)? = nil,
        marks: UserDefaults = .standard
    ) {
        self.service = service
        self.marks = marks
        self.backup = backup
        self.sync = sync
        self.syncRemote = syncRemote
        hasSignedInHere = marks.bool(forKey: Self.signedInHereKey)
    }

    /// The full-screen sign-in page, rather than Home: only on a device that has never signed in, or
    /// since someone signed out here. Nothing is decided while the session is still being read.
    public var showsSignInPage: Bool {
        phase == .signedOut && !hasSignedInHere
    }

    /// Reads who is signed in from this device's saved session, and nothing else, so launch can decide
    /// between Home and the sign-in page at once. It makes no network call: the Account page's `load()`
    /// still registers the device and reads the profile when it opens.
    public func restore() async {
        guard phase == .loading else { return }
        let username = await service.currentUsername()
        guard phase == .loading else { return }
        phase = username.map { .signedIn(username: $0) } ?? .signedOut
    }

    /// Re-checks the saved session when a previously signed-in device couldn't read it on first try
    /// (for example if the Keychain wasn't ready yet at launch). Never overrides an active sign-in or
    /// forces the sign-in screen back.
    public func restoreIfNeeded() async {
        if phase == .loading {
            await restore()
            return
        }
        guard phase == .signedOut, hasSignedInHere else { return }
        if let username = await service.currentUsername(), phase == .signedOut {
            phase = .signedIn(username: username)
        }
    }

    public func load() async {
        if let username = await service.currentUsername() {
            phase = .signedIn(username: username)
            await finishSigningIn { await backup?.accountSignedIn() }
        } else {
            forgetProfile()
            phase = .signedOut
        }
    }

    public func signIn(username: String, password: String) async {
        guard let name = Username(username), !password.isEmpty else {
            notice = "Enter your username and password."
            return
        }
        resetKey = nil
        await run { try await enter(name, password: password) }
        await waitForSignIn()
    }

    private func enter(_ name: Username, password: String) async throws {
        do {
            try await service.signIn(username: name, password: password)
        } catch AccountError.codeNeeded {
            awaitingCode = name.value
            signInStep = .code
            return
        }
        signedIn(as: name.value)
    }

    /// The recovery key opens the content; here it also proves whose account this is, so a forgotten password can
    /// be replaced (owner, 2026-12-25; docs/simpler-setup.md). Returns whether the password was replaced.
    @discardableResult
    public func resetPassword(username: String, recoveryKey typed: String, newPassword: String) async -> Bool {
        guard let name = Username(username) else {
            tell("Enter your username.", .username)
            return false
        }
        guard let key = try? RecoveryKey(encoded: typed) else {
            tell("That isn't a recovery key. Check each character.", .recoveryKey)
            return false
        }
        guard passwordIsAllowed(newPassword) else { return false }
        var replaced = false
        await run {
            // Noted before asking, because the server can finish and its answer never arrive.
            let wasDue = marks.bool(forKey: Self.endOthers(name.value))
            marks.set(true, forKey: Self.endOthers(name.value))
            do {
                try await service.resetPassword(username: name, recoveryKey: key, newPassword: newPassword)
            } catch AccountError.resetUnsure {
                // It may have worked. Only the new password can tell.
                resetKey = key
                do { try await enter(name, password: newPassword) } catch {
                    resetKey = nil
                    throw AccountError.resetUnsure
                }
                replaced = true
                return
            } catch {
                // Nothing changed.
                if !wasDue { marks.removeObject(forKey: Self.endOthers(name.value)) }
                throw error
            }
            replaced = true
            resetKey = key
            do { try await enter(name, password: newPassword) } catch { throw AccountError.passwordReset }
        }
        await waitForSignIn()
        return replaced
    }

    /// Messages has sessions of its own, which only a signed-in device can end. Tried until it works.
    public func finishPasswordReset() async {
        guard case .signedIn(let username) = phase, marks.bool(forKey: Self.endOthers(username)) else { return }
        guard await finishOtherSignOuts(await browsers?.load(), for: username), phase == .signedIn(username: username) else { return }
        marks.removeObject(forKey: Self.endOthers(username))
    }

    private func tell(_ words: String, _ field: Field) {
        notice = words
        problemField = field
    }

    private func passwordIsAllowed(_ password: String) -> Bool {
        guard password.unicodeScalars.count >= Self.minimumPasswordLength else {
            tell("Use at least \(Self.minimumPasswordLength) characters for your password.", .password)
            return false
        }
        guard password.utf8.count <= Self.maximumPasswordBytes else {
            tell("That password is too long. Use a shorter one.", .password)
            return false
        }
        guard !CommonPasswords.isCommon(password) else {
            tell(CommonPasswords.message, .password)
            return false
        }
        return true
    }

    public func enterCode(_ typed: String) async {
        guard signInStep == .code, let code = TwoFactorModel.code(typed) else { return }
        await finishSignIn { try await service.finishSignIn(code: code) }
    }

    /// Two-factor turns off on the server, so it's offered again from Account.
    public func signIn(recoveryKey typed: String) async {
        guard signInStep == .recoveryKey else { return }
        guard let key = try? RecoveryKey(encoded: typed) else {
            notice = "That isn't a recovery key. Check each character."
            return
        }
        await finishSignIn {
            try await service.finishSignIn(recoveryKey: key)
            twoFactor?.showPromptAgain()
        }
    }

    private func finishSignIn(_ rest: () async throws -> Void) async {
        guard let username = awaitingCode, !isWorking else { return }
        await run {
            do {
                try await rest()
            } catch AccountError.signInEnded {
                // Left too long: the password has to be typed again.
                backToPassword()
                throw AccountError.signInEnded
            }
            signedIn(as: username)
        }
        await waitForSignIn()
    }

    public func useRecoveryKey() {
        guard signInStep == .code else { return }
        notice = nil
        signInStep = .recoveryKey
    }

    public func signInBack() {
        guard !isWorking else { return }
        notice = nil
        switch signInStep {
        case .password: break
        case .recoveryKey: signInStep = .code
        case .code:
            backToPassword()
            Task { await service.cancelSignIn() }
        }
    }

    private func backToPassword() {
        awaitingCode = nil
        resetKey = nil
        signInStep = .password
    }

    /// For a device that was signed in when another one turned two-factor on, or signed it out. Its session is
    /// over on the server, so it asks for a sign-in rather than failing at everything. Being offline changes nothing.
    public func checkSession() async {
        // The saved sign-in is read first, so opening the app from nothing checks it too.
        await restoreIfNeeded()
        await leaveIfSessionEnded()
    }

    private func leaveIfSessionEnded() async {
        let checked = phase
        // Turning two-factor on swaps this device's own session for a new one, so it isn't asked about then.
        guard case .signedIn = checked, !isWorking, twoFactor?.isWorking != true,
              await service.sessionEnded(), phase == checked, !isWorking else { return }
        phase = .signedOut
        deviceRegistered = false
        forgetProfile()
        notice = AccountError.signInEnded.message
        await backup?.accountSignedOut()
    }

    /// Passwords stay out of the model. It's typed once: Show checks it, and the recovery key replaces a wrong one.
    public func signUp(username: String, password: String) async {
        guard let name = Username(username) else {
            tell("Use 3 to 24 letters, numbers, or underscores for your username.", .username)
            return
        }
        guard !name.isReserved else {
            tell(AccountError.usernameTaken.message, .username)
            return
        }
        guard passwordIsAllowed(password) else { return }
        resetKey = nil
        await run {
            try await service.signUp(username: name, password: password)
            isNewAccount = true
            signedIn(as: name.value)
            showWelcomeAfterSignUp = true
        }
        await waitForSignIn()
    }

    public func signOut() async {
        guard !isWorking else { return }
        var signedOut = false
        await run {
            await willSignOut?()
            await sync?.stopForSignOut()
            let result = try await service.signOut()
            signedOut = true
            rememberSignedInHere(false)
            isNewAccount = false
            phase = .signedOut
            deviceRegistered = false
            forgetProfile()
            sync?.forget()
            if result == .serverNotReached {
                notice = "You're signed out on this device, but the server couldn't be reached to end the session."
            }
        }
        if signedOut {
            await backup?.accountSignedOut()
        } else {
            signOutFailed?()
        }
        sync?.resume()
    }

    private var resetCodeRequested = false
    var needsResetCode: Bool {
        if case .on? = twoFactor?.phase { return true }
        return resetCodeRequested
    }

    func turnOnForgotPassword(password: String, code: String) async -> Bool {
        guard !isWorking, let name = currentName, let backup, backup.offersResetEnrollment,
              !password.isEmpty, !needsResetCode || code.count == 6 else { return false }
        await run {
            try await backup.enrollReset { owner, key in
                guard name == currentName else { throw AccountError.signInEnded }
                return try await service.enrollReset(owner: owner, key: key, password: password, code: code)
            }
        }
        if backup.canResetPassword == true { resetCodeRequested = false }
        return name == currentName && backup.canResetPassword == true
    }

    /// Decision A9 (X43): verifies the current password by signing in again, updates the password,
    /// and signs out other devices by default. Passwords are never stored or logged.
    @discardableResult
    public func changePassword(
        current: String, new: String, confirmation: String, signOutOthers: Bool = true, code: String = ""
    ) async -> Bool {
        guard !current.isEmpty else {
            notice = "Enter your current password."
            return false
        }
        guard new.unicodeScalars.count >= Self.minimumPasswordLength else {
            notice = "Use at least \(Self.minimumPasswordLength) characters for your new password."
            return false
        }
        guard new.utf8.count <= Self.maximumPasswordBytes else {
            notice = "That password is too long. Use a shorter one."
            return false
        }
        guard !CommonPasswords.isCommon(new) else {
            notice = CommonPasswords.message
            return false
        }
        guard new == confirmation else {
            notice = "Those new passwords don't match."
            return false
        }
        var succeeded = false
        await run {
            // my_browsers only lists live sessions. Snapshot before Supabase revokes them.
            let list = signOutOthers ? await browsers?.load() : nil
            try await service.changePassword(currentPassword: current, newPassword: new, signOutOthers: signOutOthers, code: code)
            if signOutOthers, await finishOtherSignOuts(list, for: currentName) == false {
                throw AccountError.passwordChangedSignOutFailed
            }
            succeeded = true
        }
        // It may have changed even when the rest failed, and a new password clears the password-reset key.
        if succeeded { resetCodeRequested = false }
        await backup?.passwordChanged()
        return succeeded
    }

    private var currentName: String? { if case .signedIn(let username) = phase { username } else { nil } }

    /// Only while it's still them who's signed in.
    private func finishOtherSignOuts(_ list: [WebBrowser]?, for username: String?) async -> Bool {
        guard let username, currentName == username else { return false }
        let removed = await browsers?.removeAll(list ?? [])
        guard currentName == username else { return false }
        let revoked = await revokeOtherMatrixSessions?(username)
        return list != nil && removed == true && revoked == true
    }

    /// The change can end other sessions itself, and `my_browsers` only lists live ones, so they're read first.
    private func endingOtherSessions(_ change: @MainActor () async throws -> Void) async throws -> Bool {
        let list = await browsers?.load()
        try await change()
        return await finishOtherSignOuts(list, for: currentName)
    }

    /// Decision B9: signs out every other device without signing out this phone.
    @discardableResult
    public func signOutOtherDevices() async -> Bool {
        var succeeded = false
        await run {
            let list = await browsers?.load()
            try await service.signOutOtherDevices()
            succeeded = await finishOtherSignOuts(list, for: currentName)
            if !succeeded {
                notice = "Other account sessions ended, but some browser or Messages sign-outs couldn’t be confirmed. Try again."
            }
        }
        return succeeded
    }

    /// The account can change while this waits, and an answer for the old one must not land.
    public func loadProfile() async {
        let requestedFor = phase
        do {
            let loaded = try await service.loadProfile()
            guard phase == requestedFor else { return }
            profile = loaded
            profileFailed = false
        } catch {
            guard phase == requestedFor else { return }
            profileFailed = profile == nil
        }
    }

    /// Returns whether it saved, so the edit screen knows to close. Blank fields clear what was there.
    public func saveProfile(displayName: String, bio: String, links typed: [String] = []) async -> Bool {
        let name = Self.cleaned(displayName)
        let about = Self.cleaned(bio)
        guard (name?.unicodeScalars.count ?? 0) <= Profile.maximumNameLength else {
            notice = "Use \(Profile.maximumNameLength) characters or fewer for your name."
            return false
        }
        guard (about?.unicodeScalars.count ?? 0) <= Profile.maximumBioLength else {
            notice = "Use \(Profile.maximumBioLength) characters or fewer for your bio."
            return false
        }
        let links: [String]
        do {
            links = try ProfileLinks.normalize(all: typed)
        } catch let problem as ProfileLinks.Problem {
            notice = ProfileLinks.message(for: problem)
            return false
        } catch {
            notice = ProfileLinks.message(for: .malformed)
            return false
        }
        var saved = false
        await run {
            try await service.saveProfile(displayName: name, bio: about, links: links)
            profile?.displayName = name
            profile?.bio = about
            profile?.links = links
            saved = true
        }
        if saved { await refreshWebPage() }
        return saved
    }

    public func setPhoto(_ picture: Data) async {
        guard let jpeg = await Task.detached(operation: { ProfilePhoto.prepare(picture) }).value else {
            notice = "That picture can't be used. Try another."
            return
        }
        await run { profile?.avatarURL = try await service.updatePhoto(jpeg) }
        await refreshWebPage()
    }

    public func removePhoto() async {
        await run { profile?.avatarURL = try await service.updatePhoto(nil) }
        await refreshWebPage()
    }

    /// Asks the server whether the page is up. Not knowing changes nothing.
    public func loadWebPage() async {
        let requestedFor = phase
        guard let published = try? await service.webPageIsPublished(), phase == requestedFor else { return }
        webPage = published
    }

    /// Puts the page up or takes it down. Returns whether that happened.
    @discardableResult
    public func setWebPage(published: Bool) async -> Bool {
        let requestedFor = phase
        isChangingWebPage = true
        defer { isChangingWebPage = false }
        do {
            try await service.setWebPage(published: published)
            guard phase == requestedFor else { return false }
            webPage = published
            webPageProblem = nil
            return true
        } catch {
            guard phase == requestedFor else { return false }
            webPageProblem = (error as? AccountError ?? .failed).message
            return false
        }
    }

    /// Someone else's public profile, or nil if there isn't one this account can see.
    public func lookUp(_ username: String) async throws -> PublicProfile? {
        guard let name = Username(username) else { return nil }
        return try await service.lookUpProfile(name)
    }

    /// A page that's up shows the profile as it was when it was published, so a change goes up too.
    private func refreshWebPage() async {
        guard webPage == true else { return }
        try? await service.setWebPage(published: true)
    }

    private func forgetProfile() {
        deletionRevision += 1
        profile = nil
        profileFailed = false
        webPage = nil
        webPageProblem = nil
        syncedHomeLayout = nil
        registeredDevices = []
        deletionStatus = nil
        deletionCheck = .checking
        showWelcomeAfterSignUp = false
        twoFactor?.forget()
    }

    @ObservationIgnored private var deviceRevision = 0

    var devicesForDisplay: [AccountDevice] {
        Self.currentDeviceFirst(registeredDevices)
    }

    static func currentDeviceFirst(_ devices: [AccountDevice]) -> [AccountDevice] {
        devices.filter(\.isThisDevice) + devices.filter { !$0.isThisDevice }
    }

    func loadDevicesAndBrowsers() async {
        async let phones: Void = loadDevices()
        _ = await browsers?.load()
        await phones
    }

    public func loadDevices() async {
        let requestedFor = phase
        guard case .signedIn = requestedFor else { return }
        deviceRevision += 1
        let revision = deviceRevision
        if let list = try? await service.listDevices(), phase == requestedFor, revision == deviceRevision {
            registeredDevices = list
        }
    }

    @discardableResult
    public func removeDevice(_ device: AccountDevice) async -> Bool {
        guard let name = currentName, !isWorking, !device.isThisDevice,
              registeredDevices.contains(device) else { return false }
        var ok = false
        await run {
            if let binding = device.binding {
                try await service.revokeDevice(id: device.id, binding: binding, finish: false)
                guard currentName == name else { return }
                if let matrix = device.matrixDevice {
                    guard await revokeMatrixDevice?(name, matrix) == true else {
                        if currentName == name {
                            notice = "Account signed out. Messages couldn’t be signed out. Try again."
                        }
                        return
                    }
                }
                guard currentName == name else { return }
                try await service.revokeDevice(id: device.id, binding: binding, finish: true)
            } else {
                try await service.removeDevice(id: device.id)
            }
            guard currentName == name else { return }
            deviceRevision += 1
            registeredDevices.removeAll { $0.id == device.id }
            ok = true
        }
        return ok
    }

    @ObservationIgnored private var deletionRevision = 0

    public func loadDeletionStatus() async {
        let requestedFor = phase
        guard case .signedIn = requestedFor else { return }
        deletionRevision += 1
        let revision = deletionRevision
        deletionCheck = .checking
        do {
            let status = try await service.fetchAccountDeletionStatus()
            guard phase == requestedFor, revision == deletionRevision else { return }
            deletionStatus = status
            deletionCheck = .verified
        } catch {
            guard phase == requestedFor, revision == deletionRevision else { return }
            // A known deadline remains actionable even if this refresh failed.
            deletionCheck = .failed
        }
    }

    @discardableResult
    public func requestAccountDeletion(typedUsername: String) async -> Bool {
        guard case .signedIn(let username) = phase else { return false }
        guard !isWorking, deletionStatus == nil else { return false }
        if deletionCheck != .verified {
            await loadDeletionStatus()
            guard phase == .signedIn(username: username), !isWorking,
                  deletionCheck == .verified, deletionStatus == nil else { return false }
        }
        guard let blockers = ownedGroups?() else {
            notice = "Couldn’t check which groups you own. Wait for Groups to finish loading and try again."
            return false
        }
        guard blockers.isEmpty else {
            notice = "Hand over your groups before deleting your account."
            return false
        }
        guard AccountDeletionStatus.usernameMatches(typedUsername, expected: username),
              let name = Username(username) else {
            notice = "Type your username exactly to delete your account."
            return false
        }
        var ok = false
        await run {
            deletionRevision += 1
            let status = try await service.requestAccountDeletion(username: name)
            guard phase == .signedIn(username: username) else { return }
            deletionRevision += 1
            deletionStatus = status
            deletionCheck = .verified
            ok = true
        }
        return ok
    }

    @discardableResult
    public func cancelAccountDeletion() async -> Bool {
        guard !isWorking, deletionStatus?.canCancel(at: Date()) == true else { return false }
        var ok = false
        await run {
            let requestedFor = phase
            guard case .signedIn = requestedFor else { return }
            deletionRevision += 1
            try await service.cancelAccountDeletion()
            guard phase == requestedFor else { return }
            deletionRevision += 1
            deletionStatus = nil
            deletionCheck = .verified
            ok = true
        }
        return ok
    }

    /// Reads the sign-in-linked Home layout from the account server (no recovery key needed).
    public func loadHomeLayout(deviceKind: String = AccountModel.currentDeviceKind) async {
        let requestedFor = phase
        guard case .signedIn = requestedFor else { return }
        if let remote = try? await service.fetchHomeLayout(deviceKind: deviceKind), phase == requestedFor {
            syncedHomeLayout = remote
        }
    }

    /// Saves the sign-in-linked Home layout to the account server for future devices on sign-in.
    public func saveHomeLayout(_ layout: SyncedHomeLayout, deviceKind: String = AccountModel.currentDeviceKind) async {
        guard case .signedIn = phase else { return }
        if syncedHomeLayout == nil || layout.updatedAt >= (syncedHomeLayout?.updatedAt ?? .distantPast) {
            syncedHomeLayout = layout
        }
        try? await service.saveHomeLayout(layout, deviceKind: deviceKind)
    }

    private static func cleaned(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Waits for the steps after a sign-in or sign-up (claiming an empty device, adding it to the account,
    /// reading the profile) to finish. The app waits on this before opening the account's space, so the
    /// device is claimed before it's settled, as when signing in from the Account page.
    public func waitForSignIn() async {
        await finishing?.value
    }

    /// The account is in from this moment. What follows starts at once, in the same step, so anyone
    /// watching the phase change can wait for it with `waitForSignIn`.
    private func signedIn(as username: String) {
        forgetProfile()
        let key = resetKey
        backToPassword()
        phase = .signedIn(username: username)
        finishing = Task {
            await finishSigningIn {
                await backup?.accountSignedIn()
                // The recovery key is made, or used, before Home opens anything.
                await backup?.joinIfPossible(with: key)
            }
        }
    }

    private func finishSigningIn(first: () async -> Void) async {
        await first()
        await registerDevice()
        await loadProfile()
        await loadWebPage()
        await loadHomeLayout()
        await setUpMessagesIfNeeded()
    }

    /// Owner, 2026-11-20 ("Yes, at sign-up"): a new account can be found in Messages straight away, not
    /// only once it first opens Messages. This runs after the profile, since the Matrix pass is made from
    /// its handle. It's quiet: if the Matrix server is down, signing up or in still works and nothing shows,
    /// and the next sign-in or return to the app tries again.
    public func setUpMessagesIfNeeded() async {
        guard case .signedIn(let username) = phase, !settingUpMessages, !messagesReady.contains(username) else { return }
        settingUpMessages = true
        defer { settingUpMessages = false }
        do {
            // The account can change while this waits, so the name marked is the one the server set up.
            let done = try await service.setUpMessagesAccount()
            marks.set(Array(messagesReady.union([done])).sorted(), forKey: Self.messagesReadyKey)
        } catch {}
    }

    /// Whether this username's Matrix address is known to exist.
    func messagesIsReady(_ username: String) -> Bool { messagesReady.contains(username) }

    private var messagesReady: Set<String> {
        Set(marks.stringArray(forKey: Self.messagesReadyKey) ?? [])
    }

    private func rememberSignedInHere(_ value: Bool) {
        hasSignedInHere = value
        marks.set(value, forKey: Self.signedInHereKey)
    }

    private func registerDevice() async {
        do {
            try await service.registerDevice()
            deviceRegistered = true
        } catch {
            deviceRegistered = false
        }
    }

    private func run(_ work: () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            notice = nil
            try await work()
        } catch let error as AccountError {
            if error == .codeNeeded, currentName != nil { resetCodeRequested = true }
            notice = error.message
            problemField = switch error {
            case .usernameTaken: .username
            case .wrongPassword, .weakPassword: .password
            case .resetRefused, .wrongRecoveryKey: .recoveryKey
            default: nil
            }
        } catch {
            notice = AccountError.failed.message
        }
    }
}
