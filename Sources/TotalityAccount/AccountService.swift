import Foundation
import OSLog
import Supabase
import TotalityCore
#if canImport(UIKit)
import UIKit
#endif

public enum AccountError: Error, Equatable {
    case wrongPassword
    case usernameTaken
    case weakPassword
    case backupExists
    case rateLimited
    case notChecked
    case offline
    case failed
    case passwordChangedSignOutFailed
    /// The password was right, and the account has two-factor on.
    case codeNeeded
    case wrongCode
    case codeExpired
    case clockOff
    case wrongRecoveryKey
    case recoveryKeyNotOnFile
    case signInEnded
    case twoFactorUnavailable
    case oldAuthenticatorStillWorks
    case moveNotFinished
    /// No such account, no key on file, or the wrong key. The server never says which.
    case resetRefused
    /// The new password is set, but signing in with it didn't finish.
    case passwordReset
    /// The new password was sent and no answer came back.
    case resetUnsure
    /// The server does not yet support replacing an existing recovery key atomically.
    case recoveryReplacementUnavailable
    /// Replacing a recovery key with two-factor on requires a fresh TOTP code.
    case freshCodeNeeded
}

extension AccountError {
    /// Written for the person using the app. Raw server errors are never shown.
    public var message: String {
        switch self {
        case .wrongPassword: "That username and password don't match."
        case .usernameTaken: "That username is taken."
        case .weakPassword: "Choose a harder password."
        case .backupExists: "Your account already has a recovery key."
        case .rateLimited: "Too many tries. Wait a while, then try again."
        case .notChecked: "Couldn’t check that you’re a person. Update Totality, or try again."
        case .offline: "You're offline. Connect and try again."
        case .failed: "That didn't work. Try again."
        case .passwordChangedSignOutFailed: "Your password was updated, but sign-out couldn’t be confirmed on every other device. Try again from Account → Devices."
        case .codeNeeded: "Enter the code from your authenticator app."
        case .wrongCode: "That code didn’t match. Try the newest one."
        case .codeExpired: "That took too long. Enter the newest code."
        case .clockOff: "This device’s clock is off, so codes won’t match. Set it automatically in Settings, then try the newest code."
        case .wrongRecoveryKey: "That's not the recovery key for this account."
        case .recoveryKeyNotOnFile: "No recovery key was confirmed for these codes. Enter a code instead."
        case .signInEnded: "You were signed out. Sign in again."
        case .twoFactorUnavailable: "Two-factor can’t be turned on yet. Nothing changed."
        case .oldAuthenticatorStillWorks: "Your new codes work, but the old ones still do too. Move to another app again to stop them."
        case .moveNotFinished: "Your new codes work, but your recovery key isn’t confirmed for them yet. Your old codes keep working until you confirm it."
        case .resetRefused: "That username and recovery key don’t match. If they’re right, open the newest Totality on a device that’s still signed in, then try again."
        case .passwordReset: "Your new password is saved. Sign in with it."
        case .resetUnsure: "Totality couldn’t tell if your password changed. Try signing in with the new one, then the old one."
        case .recoveryReplacementUnavailable: "Replacing your recovery key isn’t available yet. Your current key is unchanged."
        case .freshCodeNeeded: "Enter a new code from your authenticator app to replace your recovery key."
        }
    }
}

/// A registered phone or Mac on this account, for Account → Devices (ACC-07).
public struct AccountDevice: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let platform: String
    public let isThisDevice: Bool
    public let createdAt: Date?
    public let binding: UUID?
    public let matrixDevice: String?
    public var displayName: String {
        "\(isThisDevice ? "This " : "")\(name) · \(id.uuidString.prefix(6))"
    }

    public init(id: UUID, name: String, platform: String, isThisDevice: Bool, createdAt: Date? = nil,
                binding: UUID? = nil, matrixDevice: String? = nil) {
        self.id = id
        self.name = name
        self.platform = platform
        self.isThisDevice = isThisDevice
        self.createdAt = createdAt
        self.binding = binding
        self.matrixDevice = matrixDevice
    }
}

/// Summary row for Account → Connected accounts.
public struct ConnectedAccountSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let detail: String
    public let status: String
    public let icon: String

    public init(id: String, name: String, detail: String, status: String, icon: String) {
        self.id = id
        self.name = name
        self.detail = detail
        self.status = status
        self.icon = icon
    }
}

/// What the account screens need from a backend.
public protocol AccountService: Sendable {
    func currentUsername() async -> String?
    func signUp(username: Username, password: String) async throws
    func signIn(username: Username, password: String) async throws
    /// Replaces a forgotten password. Nobody is signed in, and this signs nobody in.
    func resetPassword(username: Username, recoveryKey: RecoveryKey, newPassword: String) async throws
    func registerDevice() async throws
    func signOut() async throws -> SignOutResult
    func loadProfile() async throws -> Profile
    func saveProfile(displayName: String?, bio: String?, links: [String]) async throws
    /// Replaces the public photo, or removes it when given nil. Returns where the new one is.
    func updatePhoto(_ jpeg: Data?) async throws -> URL?
    /// Whether this account's public web page is up.
    func webPageIsPublished() async throws -> Bool
    /// Puts the page up from the profile as the server reads it, or takes it down.
    func setWebPage(published: Bool) async throws
    /// Someone else's profile, if they have one this account is allowed to see. Its photo has been
    /// checked and rebuilt on this device, never shown as the server's file.
    func lookUpProfile(_ username: Username) async throws -> PublicProfile?
    /// Makes sure this account has its Matrix address, so other people can find and message it before it
    /// ever opens Messages. Safe to repeat. Returns the username the Matrix server set up, from its answer.
    func setUpMessagesAccount() async throws -> String
    /// Reads and saves the sign-in-linked Home grid layout per device kind (no recovery key needed).
    func fetchHomeLayout(deviceKind: String) async throws -> SyncedHomeLayout?
    func saveHomeLayout(_ layout: SyncedHomeLayout, deviceKind: String) async throws
    /// Registers the public reset key through a temporary sign-in for this owner.
    func enrollReset(owner: String, key: String, password: String, code: String) async throws -> Bool
    /// Decision A9 (X43): re-authenticates with the current password, updates the password, and optionally
    /// signs out every other session (default true). Passwords are never stored or logged.
    func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool, code: String) async throws
    func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool) async throws
    /// Decision B9: signs out every other device/session without ending the current one.
    func signOutOtherDevices() async throws
    /// The rest of a sign-in that threw `.codeNeeded`: a code, or the recovery key when the authenticator is lost.
    func finishSignIn(code: String) async throws
    func finishSignIn(recoveryKey: RecoveryKey) async throws
    func cancelSignIn() async
    /// Whether this device's session was ended somewhere else. False when it can't tell, as when offline.
    func sessionEnded() async -> Bool
    /// Lists registered devices for Account → Devices (ACC-07).
    func listDevices() async throws -> [AccountDevice]
    /// Removes a registered device entry.
    func removeDevice(id: UUID) async throws
    func revokeDevice(id: UUID, binding: UUID, finish: Bool) async throws
    /// Schedules account deletion after the 7-day grace period (GAP-05 / D5).
    func requestAccountDeletion(username: Username) async throws -> AccountDeletionStatus
    /// Cancels a pending account deletion request during the 7-day grace period.
    func cancelAccountDeletion() async throws
    /// Checks whether an account deletion request is currently scheduled.
    func fetchAccountDeletionStatus() async throws -> AccountDeletionStatus?
}

public extension AccountService {
    func enrollReset(owner: String, key: String, password: String, code: String) async throws -> Bool { throw AccountError.failed }
    func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool, code: String) async throws {
        try await changePassword(currentPassword: currentPassword, newPassword: newPassword, signOutOthers: signOutOthers)
    }
    func listDevices() async throws -> [AccountDevice] { [] }
    func removeDevice(id: UUID) async throws { throw AccountError.failed }
    func revokeDevice(id: UUID, binding: UUID, finish: Bool) async throws { throw AccountError.failed }
    func requestAccountDeletion(username: Username) async throws -> AccountDeletionStatus { throw AccountError.failed }
    func cancelAccountDeletion() async throws { throw AccountError.failed }
    func fetchAccountDeletionStatus() async throws -> AccountDeletionStatus? { nil }
    func fetchHomeLayout(deviceKind: String) async throws -> SyncedHomeLayout? { nil }
    func saveHomeLayout(_ layout: SyncedHomeLayout, deviceKind: String) async throws {}
    func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool) async throws {
        throw AccountError.failed
    }
    func signOutOtherDevices() async throws {
        throw AccountError.failed
    }
    func resetPassword(username: Username, recoveryKey: RecoveryKey, newPassword: String) async throws { throw AccountError.failed }
    func finishSignIn(code: String) async throws { throw AccountError.failed }
    func finishSignIn(recoveryKey: RecoveryKey) async throws { throw AccountError.failed }
    func cancelSignIn() async {}
    func sessionEnded() async -> Bool { false }
}

public enum SignOutResult: Equatable, Sendable {
    case complete
    /// Signed out on this device, but the server never heard, so the session is still live there.
    case serverNotReached
}

public struct SupabaseAccountService: AccountService, ProfileBackgroundStore {
    let client: SupabaseClient
    private let deviceStore: any KeyStore
    let config: AccountConfig
    let sessionStorage: SessionStorage
    /// A password sign-in waiting for its code.
    let pending = PendingSignIn()
    /// A pass that says a person is here, or nothing where the check is off or can't be shown.
    private let botCheck: @Sendable () async -> String? = {
        #if os(iOS)
        await BotCheck.pass()
        #else
        nil
        #endif
    }

    public init(config: AccountConfig, sessionStore: any KeyStore, deviceStore: any KeyStore) {
        self.deviceStore = deviceStore
        self.config = config
        let sessionStorage = SessionStorage(store: sessionStore)
        self.sessionStorage = sessionStorage
        client = SupabaseClient(
            supabaseURL: config.url,
            supabaseKey: config.publishableKey,
            options: SupabaseClientOptions(
                auth: .init(
                    storage: sessionStorage,
                    emitLocalSessionAsInitialSession: true
                )
            )
        )
    }

    /// A current sign-in token for the web search gateway. It's refreshed here if it has expired.
    public func accessToken() async throws -> String {
        try await client.auth.session.accessToken
    }

    /// A current sign-in token only if the active Supabase session still belongs to `account`.
    public func accessToken(forAccount account: String) async throws -> String {
        let session = try await client.auth.session
        guard session.user.id.uuidString.lowercased() == account.lowercased() else {
            throw URLError(.userAuthenticationRequired)
        }
        return session.accessToken
    }

    /// The signed-in Supabase user UUID from the active session.
    public func currentUserID() async throws -> UUID {
        try await client.auth.session.user.id
    }

    /// This device's 32-byte Ed25519 public key.
    public func devicePublicKey() throws -> Data {
        try DeviceKey.publicKey(in: deviceStore)
    }

    /// Signs `message` with this device's Ed25519 private key.
    public func signWithDeviceKey(_ message: Data) throws -> Data {
        try DeviceKey.sign(message, in: deviceStore)
    }

    public func currentUsername() async -> String? {
        client.auth.currentSession?.user.email.flatMap { Username(address: $0)?.value }
    }

    /// With confirmation off the server signs the new account straight in. No session means it didn't.
    public func signUp(username: Username, password: String) async throws {
        try await mapErrors {
            let response = try await client.auth.signUp(email: username.address, password: password, captchaToken: await botCheck())
            guard response.session != nil else { throw AccountError.failed }
        }
    }

    /// The password is checked by a client of its own, and only a whole sign-in moves into the app's session.
    public func signIn(username: Username, password: String) async throws {
        try await mapErrors {
            let side = sideClient()
            let session = try await side.auth.signIn(email: username.address, password: password, captchaToken: await botCheck())
            guard session.user.confirmedFactors.isEmpty else {
                await pending.hold(side)
                throw AccountError.codeNeeded
            }
            try await adopt(session)
        }
    }

    /// A client that keeps its session in memory and never refreshes it.
    private func sideClient() -> SupabaseClient {
        SupabaseClient(
            supabaseURL: config.url, supabaseKey: config.publishableKey,
            options: SupabaseClientOptions(auth: .init(
                storage: MemorySessionStorage(), autoRefreshToken: false, emitLocalSessionAsInitialSession: true
            ))
        )
    }

    func adopt(_ session: Session) async throws {
        try await client.auth.setSession(accessToken: session.accessToken, refreshToken: session.refreshToken)
    }

    private func provePassword(_ password: String, code: String, on side: SupabaseClient) async throws -> Session {
        guard let raw = await currentUsername(), let name = Username(raw) else { throw AccountError.wrongPassword }
        let checked = try await side.auth.signIn(email: name.address, password: password, captchaToken: await botCheck())
        do {
            guard try await client.auth.session.user.id == checked.user.id else { throw AccountError.signInEnded }
            let factors = checked.user.confirmedFactors
            if factors.isEmpty { return checked }
            guard !code.isEmpty else { throw AccountError.codeNeeded }
            return try await verify(code, on: side, factors: factors).session
        } catch {
            try? await side.auth.signOut(scope: .local)
            throw error
        }
    }

    public func enrollReset(owner: String, key: String, password: String, code: String) async throws -> Bool {
        try await mapErrors {
            let side = sideClient()
            let session = try await provePassword(password, code: code, on: side)
            do {
                guard UUID(uuidString: owner) == session.user.id else { throw AccountError.signInEnded }
                let match: Bool = try await side.rpc("set_password_reset_key", params: ["p_owner": owner, "p_key": key]).execute().value
                try? await side.auth.signOut(scope: .local)
                return match
            } catch {
                try? await side.auth.signOut(scope: .local)
                throw error
            }
        }
    }

    public func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool) async throws {
        try await changePassword(currentPassword: currentPassword, newPassword: newPassword, signOutOthers: signOutOthers, code: "")
    }

    public func changePassword(currentPassword: String, newPassword: String, signOutOthers: Bool, code: String) async throws {
        try await mapErrors {
            let checked = try await provePassword(currentPassword, code: code, on: sideClient())
            guard try await client.auth.session.user.id == checked.user.id else { throw AccountError.signInEnded }
            try await adopt(checked)
            try await registerDevice()
            _ = try await client.auth.update(user: UserAttributes(password: newPassword))
            if signOutOthers {
                do {
                    _ = try await client.auth.user()
                    try await client.auth.signOut(scope: .others)
                } catch {
                    throw AccountError.passwordChangedSignOutFailed
                }
            }
        }
    }

    public func signOutOtherDevices() async throws {
        try await mapErrors {
            // Confirm an active session before calling logout(scope: .others), since the SDK swallows missing/401/403/404.
            _ = try await client.auth.user()
            try await client.auth.signOut(scope: .others)
        }
    }

    public func listDevices() async throws -> [AccountDevice] {
        try await mapErrors {
            let owner = try await client.auth.session.user.id
            let key = try DeviceKey.publicKey(in: deviceStore)
            let localHex = "\\x" + key.map { String(format: "%02x", $0) }.joined()
            func fetch(_ columns: String) async throws -> [DeviceRow] {
                try await client.from("devices").select(columns)
                    .eq("owner_id", value: owner.uuidString.lowercased())
                    .order("created_at", ascending: false).execute().value
            }
            let columns = "id, name, platform, device_pub, created_at"
            let rows: [DeviceRow]
            do {
                rows = try await fetch(columns + ", native_binding, native_matrix")
            } catch let error as PostgrestError where error.code == "42703" {
                rows = try await fetch(columns)
            }
            return rows.map { row in
                AccountDevice(
                    id: row.id,
                    name: row.name,
                    platform: row.platform,
                    isThisDevice: row.device_pub == localHex,
                    createdAt: row.created_at.flatMap(Self.parseISO8601),
                    binding: row.native_binding, matrixDevice: row.native_matrix
                )
            }
        }
    }

    public func removeDevice(id: UUID) async throws {
        try await mapErrors {
            let owner = try await client.auth.session.user.id
            func remove(legacyServer: Bool) async throws -> [Registered] {
                let request = client.from("devices").delete()
                    .eq("id", value: id.uuidString.lowercased())
                    .eq("owner_id", value: owner.uuidString.lowercased())
                if !legacyServer { _ = request.is("native_binding", value: nil) }
                return try await request.select("id").execute().value
            }
            let removed: [Registered]
            do {
                removed = try await remove(legacyServer: false)
            } catch let error as PostgrestError where error.code == "42703" {
                removed = try await remove(legacyServer: true)
            }
            guard removed.first?.id == id else { throw AccountError.failed }
        }
    }

    public func revokeDevice(id: UUID, binding: UUID, finish: Bool) async throws {
        struct Request: Encodable {
            let p_id: UUID
            let p_binding: UUID
            let p_finish: Bool
        }
        try await mapErrors {
            let params = Request(p_id: id, p_binding: binding, p_finish: finish)
            _ = try await client.rpc("revoke_native_device", params: params).execute()
        }
    }

    public func requestAccountDeletion(username: Username) async throws -> AccountDeletionStatus {
        guard let status = try await callDeletionFunction(method: "POST", body: ["action": "request", "username": username.value]) else {
            throw AccountError.failed
        }
        return status
    }

    public func cancelAccountDeletion() async throws {
        guard try await callDeletionFunction(method: "POST", body: ["action": "cancel"]) == nil else {
            throw AccountError.failed
        }
    }

    public func fetchAccountDeletionStatus() async throws -> AccountDeletionStatus? {
        try await callDeletionFunction(method: "GET", body: nil)
    }

    private func callDeletionFunction(method: String, body: [String: String]?) async throws -> AccountDeletionStatus? {
        try await mapErrors {
            let token = try await accessToken()
            let url = config.url.appendingPathComponent("functions/v1/delete-account")
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = 15
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(config.publishableKey, forHTTPHeaderField: "apikey")
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode(body)
            }
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode else { throw AccountError.failed }
            if status == 204 { return nil }
            guard status == 200 else { throw AccountError.failed }
            return try Self.decodeDeletionStatus(data)
        }
    }

    static func decodeDeletionStatus(_ data: Data) throws -> AccountDeletionStatus {
        struct Payload: Decodable {
            let scheduledFor: String
            let completedSteps: [AccountDeletionStep]
            let pendingSteps: [AccountDeletionStep]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let date = parseISO8601(payload.scheduledFor) else { throw AccountError.failed }
        return AccountDeletionStatus(
            scheduledFor: date, completedSteps: payload.completedSteps, pendingSteps: payload.pendingSteps
        )
    }

    public func bindNativeDevice(owner: UUID, matrix: String?) async throws {
        let key = try DeviceKey.publicKey(in: deviceStore)
        var params = [
            "p_owner": owner.uuidString.lowercased(),
            "p_key": "\\x" + key.map { String(format: "%02x", $0) }.joined(),
            "p_name": await Self.deviceName, "p_platform": Self.platform
        ]
        params["p_matrix"] = matrix
        _ = try await client.rpc("bind_native_device", params: params).execute()
    }

    /// Older servers still accept the original registration before the migration lands.
    public func registerDevice() async throws {
        try await mapErrors {
            let owner = try await client.auth.session.user.id
            do {
                try await bindNativeDevice(owner: owner, matrix: nil)
                return
            } catch let error as PostgrestError where error.code == "PGRST202" {}
            let key = try DeviceKey.publicKey(in: deviceStore)
            let encoded = "\\x" + key.map { String(format: "%02x", $0) }.joined()
            let existing: [Registered] = try await client.from("devices")
                .select("id")
                .eq("device_pub", value: encoded)
                .execute()
                .value
            guard existing.isEmpty else { return }
            let name = await Self.deviceName
            try await client.from("devices")
                .insert(NewDevice(owner_id: owner, name: name, platform: Self.platform, device_pub: encoded))
                .execute()
        }
    }

    /// The SDK deletes the local session before it calls the server, so a failure there leaves the
    /// session live on the server. Checking first means being offline changes nothing.
    public func signOut() async throws -> SignOutResult {
        do {
            _ = try await client.auth.user()
        } catch AuthError.sessionMissing {
            return .complete
        } catch {
            let mapped = Self.accountError(from: error)
            if mapped == .offline { throw mapped }
        }
        do {
            try await client.auth.signOut(scope: .local)
            return .complete
        } catch AuthError.sessionMissing {
            return .complete
        } catch {
            return .serverNotReached
        }
    }

    /// Makes the profile the first time it's needed. The handle is the username, so there's nothing
    /// to ask. Two devices can race here, and whichever loses just reads what the other made.
    public func loadProfile() async throws -> Profile {
        try await mapErrors {
            let session = try await client.auth.session
            if let row = try await profileRow(of: session.user.id) { return try profile(from: row) }
            guard let username = session.user.email.flatMap({ Username(address: $0) }) else { throw AccountError.failed }
            do {
                try await client.rpc("claim_handle", params: ["p_handle": username.value]).execute()
            } catch let error as PostgrestError where error.code == "23505" {}
            guard let row = try await profileRow(of: session.user.id) else { throw AccountError.failed }
            return try profile(from: row)
        }
    }

    public func saveProfile(displayName: String?, bio: String?, links: [String]) async throws {
        try await mapErrors {
            let owner = try await client.auth.session.user.id
            let edit: [String: AnyJSON] = [
                "display_name": displayName.map(AnyJSON.string) ?? .null,
                "bio": bio.map(AnyJSON.string) ?? .null,
                "links": .array(links.map(AnyJSON.string)),
            ]
            try await client.from("profiles").update(edit).eq("id", value: owner.uuidString).execute()
        }
    }

    /// Photos get a new name each time, so a cached old one can't show. Removing has to really remove
    /// the file, so that goes first and a failure counts. When replacing, the swap has already worked
    /// by then, and a failed delete only leaves an unused file behind.
    public func updatePhoto(_ jpeg: Data?) async throws -> URL? {
        try await mapErrors {
            let owner = try await client.auth.session.user.id
            let previous = try await profileRow(of: owner)?.avatar_key
            var key: String?
            if let jpeg {
                let path = "\(owner.uuidString.lowercased())/\(UUID().uuidString.lowercased()).jpg"
                _ = try await photos.upload(path, data: jpeg, options: FileOptions(contentType: "image/jpeg"))
                key = path
            } else if let previous {
                _ = try await photos.remove(paths: [previous])
            }
            let edit: [String: AnyJSON] = ["avatar_key": key.map(AnyJSON.string) ?? .null]
            try await client.from("profiles").update(edit).eq("id", value: owner.uuidString).execute()
            if jpeg != nil, let previous { _ = try? await photos.remove(paths: [previous]) }
            return try key.map(photoURL)
        }
    }

    public func fetchHomeLayout(deviceKind: String) async throws -> SyncedHomeLayout? {
        guard let owner = client.auth.currentSession?.user.id else { return nil }
        do {
            let rows: [HomeLayoutRow] = try await client.from("account_home_layouts")
                .select("layout_json, updated_at")
                .eq("owner_id", value: owner.uuidString.lowercased())
                .eq("device_kind", value: deviceKind)
                .limit(1)
                .execute()
                .value
            guard let row = rows.first else { return nil }
            let stamp = Self.parseISO8601(row.updated_at) ?? row.layout_json.updatedAt ?? Date()
            return SyncedHomeLayout(
                tiles: row.layout_json.tiles,
                choices: row.layout_json.choices ?? HomeChoices(),
                updatedAt: stamp
            )
        } catch {
            // Live servers without 20261129000001_account_home_layout.sql fall back silently to local layout.
            return nil
        }
    }

    public func saveHomeLayout(_ layout: SyncedHomeLayout, deviceKind: String) async throws {
        guard client.auth.currentSession?.user.id != nil else { return }
        let params = SaveHomeLayoutParams(
            p_device_kind: deviceKind,
            p_layout: LayoutPayload(tiles: layout.tiles, choices: layout.choices, updatedAt: layout.updatedAt),
            p_updated_at: Self.formatISO8601(layout.updatedAt)
        )
        do {
            _ = try await client.rpc("save_home_layout", params: params).execute()
        } catch {
            // Safe no-op when the live database doesn't yet have the migration.
        }
    }

    private struct LayoutPayload: Codable, Sendable {
        let tiles: [SyncedHomeLayout.Tile]
        let choices: HomeChoices?
        let updatedAt: Date?
    }

    private struct HomeLayoutRow: Decodable, Sendable {
        let layout_json: LayoutPayload
        let updated_at: String
    }

    private struct SaveHomeLayoutParams: Encodable, Sendable {
        let p_device_kind: String
        let p_layout: LayoutPayload
        let p_updated_at: String
    }

    private static func formatISO8601(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: value) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    public func ownBackgroundKey() async throws -> String? {
        try await mapErrors {
            let owner = try await client.auth.session.user.id
            return try await profileRow(of: owner)?.background_key
        }
    }

    public func backgroundPhoto(_ key: String) async throws -> Data {
        let logger = Logger(subsystem: "Totality", category: "ProfileBackground")
        do {
            let parts = key.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let owner = UUID(uuidString: String(parts[0])),
                  AvatarKey.isOwned(key, by: owner) else {
                logger.error("Storage download skipped: invalid background key")
                throw AccountError.failed
            }

            let base = config.url.appending(path: "storage/v1/object/authenticated/profile-backgrounds")
            let url = base.appending(path: String(parts[0])).appending(path: String(parts[1]))
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
            request.setValue(config.publishableKey, forHTTPHeaderField: "apikey")
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let limit = ProfileBackgroundPhoto.outputLimit
            guard status == 200 else {
                logger.error("Authenticated storage download returned HTTP \(status, privacy: .public)")
                throw AccountError.failed
            }
            guard response.expectedContentLength <= Int64(limit) else {
                logger.error("Storage download exceeded the declared background size limit")
                throw AccountError.failed
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else {
                    logger.error("Storage download exceeded the background size limit")
                    throw AccountError.failed
                }
                data.append(byte)
            }
            guard !data.isEmpty else {
                logger.error("Storage download returned an empty background")
                throw AccountError.failed
            }
            logger.info("Authenticated storage download returned background bytes")
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            logger.error("Storage download transport error \(error.errorCode, privacy: .public)")
            throw Self.accountError(from: error)
        } catch let error as AccountError {
            throw error
        } catch {
            logger.error("Could not obtain a session for the background download")
            throw Self.accountError(from: error)
        }
    }

    public func updateBackground(_ jpeg: Data?, replacing previous: String?) async throws -> String? {
        let owner = try await mapErrors { try await client.auth.session.user.id.uuidString.lowercased() }
        var next: String?
        if let jpeg {
            guard !jpeg.isEmpty, jpeg.count <= ProfileBackgroundPhoto.outputLimit else { throw ProfileBackgroundSaveError.upload }
            let path = "\(owner)/\(UUID().uuidString.lowercased()).jpg"
            do {
                _ = try await backgrounds.upload(path, data: jpeg,
                    options: FileOptions(cacheControl: "0", contentType: "image/jpeg", upsert: false))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ProfileBackgroundSaveError.upload
            }
            next = path
        }

        let params: [String: AnyJSON] = [
            "p_previous": previous.map(AnyJSON.string) ?? .null,
            "p_next": next.map(AnyJSON.string) ?? .null,
        ]
        do {
            let changed: Bool = try await client.rpc("set_profile_background", params: params).execute().value
            if !changed {
                let current = try await ownBackgroundKey()
                if current != next {
                    throw current == previous ? ProfileBackgroundSaveError.update : ProfileBackgroundSaveError.conflict
                }
            }
        } catch {
            // A lost response can follow a committed save. Check the current pointer before cleaning up.
            do {
                let current = try await ownBackgroundKey()
                if current == next { return next }
            } catch { /* The storage policy protects the current object if the swap did succeed. */ }
            if let next { _ = try? await backgrounds.remove(paths: [next]) }
            if let problem = error as? ProfileBackgroundSaveError { throw problem }
            if error is CancellationError { throw CancellationError() }
            throw ProfileBackgroundSaveError.update
        }
        if let previous, previous != next { _ = try? await backgrounds.remove(paths: [previous]) }
        return next
    }

    private var backgrounds: StorageFileApi { client.storage.from("profile-backgrounds") }

    public func webPageIsPublished() async throws -> Bool {
        try await mapErrors { try await askProfileServer("mine", method: "GET") }
    }

    public func setWebPage(published: Bool) async throws {
        try await mapErrors {
            let now = try await askProfileServer(published ? "publish" : "unpublish", method: "POST")
            guard now == published else { throw AccountError.failed }
        }
    }

    public func lookUpProfile(_ username: Username) async throws -> PublicProfile? {
        try await otherProfiles([username], photos: [:])[username.value]
    }

    /// Several people's profiles in one query, so keeping a chat list's faces fresh costs one request.
    /// A photo is downloaded only when its file name isn't among `photos`, which are already rebuilt here.
    func otherProfiles(_ usernames: [Username], photos known: [String: Data]) async throws -> [String: PublicProfile] {
        let handles = Array(Set(usernames.map(\.value))).sorted()
        guard !handles.isEmpty else { return [:] }
        var rows: [OtherProfileRow] = []
        // A long list goes in parts, so the query stays a sensible length.
        for start in stride(from: 0, to: handles.count, by: 100) {
            let part = Array(handles[start..<min(start + 100, handles.count)])
            rows += try await mapErrors {
                try await client.from("profiles")
                    .select("id, handle, display_name, bio, avatar_key")
                    .in("handle", values: part)
                    .execute()
                    .value as [OtherProfileRow]
            }
        }
        return await withTaskGroup(of: PublicProfile?.self) { group in
            for row in rows where handles.contains(row.handle) {
                group.addTask {
                    // Only a file in the profile owner's own folder, named the way this app names it, is used.
                    guard let key = row.avatar_key, AvatarKey.isOwned(key, by: row.id) else {
                        return PublicProfile(username: row.handle, displayName: row.display_name, bio: row.bio, photo: nil)
                    }
                    var photo = known[key]
                    if photo == nil, let url = try? photoURL(key) { photo = await AvatarDownload.fetch(url) }
                    // A failed download keeps no name, so the next refresh tries again.
                    return PublicProfile(
                        username: row.handle, displayName: row.display_name, bio: row.bio, photo: photo,
                        photoKey: photo == nil ? nil : key
                    )
                }
            }
            var found: [String: PublicProfile] = [:]
            for await case let profile? in group { found[profile.username] = profile }
            return found
        }
    }

    private struct OtherProfileRow: Decodable, Sendable {
        let id: UUID
        let handle: String
        let display_name: String?
        let bio: String?
        let avatar_key: String?
    }

    /// The profile server answers with whether the page is up. It takes the username from the sign-in.
    private func askProfileServer(_ action: String, method: String) async throws -> Bool {
        var request = URLRequest(url: Self.profileServer.appending(path: "profile/\(action)"))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw AccountError.failed }
        guard status == 200 else { throw status == 429 ? AccountError.rateLimited : AccountError.failed }
        return try JSONDecoder().decode(PageState.self, from: data).published
    }

    private static let profileServer = URL(string: "https://\(MailDomain.name)")!

    private struct PageState: Decodable {
        let published: Bool
    }

    private var photos: StorageFileApi { client.storage.from("avatars") }

    private func photoURL(_ key: String) throws -> URL {
        try photos.getPublicURL(path: key)
    }

    private func profileRow(of owner: UUID) async throws -> ProfileRow? {
        let rows: [ProfileRow] = try await client.from("profiles")
            .select("handle, display_name, bio, avatar_key, links, background_key")
            .eq("id", value: owner.uuidString)
            .execute()
            .value
        return rows.first
    }

    private func profile(from row: ProfileRow) throws -> Profile {
        Profile(username: row.handle, displayName: row.display_name, bio: row.bio, avatarURL: try row.avatar_key.map(photoURL), links: ProfileLinks.safe(row.links).map(\.absoluteString), backgroundKey: row.background_key)
    }

    private struct ProfileRow: Decodable {
        let handle: String
        let display_name: String?
        let bio: String?
        let avatar_key: String?
        let links: [String]?
        let background_key: String?
    }

    private struct Registered: Decodable {
        let id: UUID
    }

    private struct DeviceRow: Decodable {
        let id: UUID
        let name: String
        let platform: String
        let device_pub: String
        let created_at: String?
        let native_binding: UUID?
        let native_matrix: String?
    }

    private struct NewDevice: Encodable {
        let owner_id: UUID
        let name: String
        let platform: String
        let device_pub: String
    }

    // Hardware model name only (never the user's personal device name, which often holds their real name).
    @MainActor static var deviceName: String {
        var sysinfo = utsname()
        uname(&sysinfo)
        let machine = withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return readableModelName(machine)
    }

    static func readableModelName(_ identifier: String) -> String {
        let known: [String: String] = [
            "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13",
            "iPhone14,6": "iPhone SE", "iPhone14,7": "iPhone 14",
            "iPhone14,8": "iPhone 14 Plus", "iPhone15,2": "iPhone 14 Pro",
            "iPhone15,3": "iPhone 14 Pro Max", "iPhone15,4": "iPhone 15",
            "iPhone15,5": "iPhone 15 Plus", "iPhone16,1": "iPhone 15 Pro",
            "iPhone16,2": "iPhone 15 Pro Max", "iPhone17,1": "iPhone 16 Pro",
            "iPhone17,2": "iPhone 16 Pro Max", "iPhone17,3": "iPhone 16",
            "iPhone17,4": "iPhone 16 Plus", "iPhone17,5": "iPhone 16e",
        ]
        if let mapped = known[identifier] { return mapped }
        if identifier == "arm64" || identifier == "x86_64" {
            #if canImport(UIKit)
            return UIDevice.current.userInterfaceIdiom == .pad ? "iPad Simulator" : "iPhone Simulator"
            #else
            return "Mac"
            #endif
        }
        #if canImport(UIKit)
        if identifier.hasPrefix("iPhone") || identifier.hasPrefix("iPad") { return identifier }
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        return "Mac"
        #endif
    }

    private static var platform: String {
        #if os(iOS)
        "ios"
        #else
        "macos"
        #endif
    }

    @discardableResult
    func mapErrors<Result>(_ work: () async throws -> Result) async throws -> Result {
        do {
            return try await work()
        } catch {
            throw Self.accountError(from: error)
        }
    }

    static func accountError(from error: any Error) -> AccountError {
        switch error {
        case let error as AccountError:
            return error
        case let error as URLError:
            let offline: Set<URLError.Code> = [
                .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
            ]
            return offline.contains(error.code) ? .offline : .failed
        case let error as AuthError:
            switch error.errorCode {
            case .invalidCredentials: return .wrongPassword
            case .userAlreadyExists, .emailExists: return .usernameTaken
            case .weakPassword: return .weakPassword
            case .overRequestRateLimit, .mfaVerificationRejected: return .rateLimited
            case .captchaFailed: return .notChecked
            case .mfaVerificationFailed:
                if case .api(_, _, _, let response) = error, ClockCheck.isOff(serverDate: response.value(forHTTPHeaderField: "Date")) {
                    return .clockOff
                }
                return .wrongCode
            case .mfaChallengeExpired, .mfaIPAddressMismatch: return .codeExpired
            case .insufficientAAL, .sessionNotFound: return .signInEnded
            case .mfaTOTPEnrollDisabled, .mfaTOTPVerifyDisabled: return .twoFactorUnavailable
            default: return .failed
            }
        case let error as PostgrestError where error.code == "PT401":
            // gate.check_session refused a session that never gave its code.
            return .signInEnded
        case let error as PostgrestError where error.code == "PT403":
            return .freshCodeNeeded
        default:
            return .failed
        }
    }
}

extension SupabaseAccountService: ProfileDirectory {
    public func profiles(of usernames: [String], photos: [String: Data]) async throws -> [String: PublicProfile] {
        try await otherProfiles(usernames.compactMap { Username($0) }, photos: photos)
    }

    public func suggestions(matching typed: String, limit: Int) async throws -> [ProfileSuggestion] {
        let query = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty, query.count <= 24 else { return [] }
        let rows: [SuggestionRow] = try await mapErrors {
            try await client.rpc("social_search_people", params: SuggestionParams(p_query: query, p_limit: min(max(limit, 1), 20)))
                .execute().value as [SuggestionRow]
        }
        return rows.map { ProfileSuggestion(handle: $0.handle, displayName: $0.display_name) }
    }

    private struct SuggestionParams: Encodable, Sendable {
        let p_query: String
        let p_limit: Int
    }

    private struct SuggestionRow: Decodable, Sendable {
        let handle: String
        let display_name: String?
    }
}

/// Where someone's photo may be: in their own folder, under a name this app gives it. Anything else in
/// the column is ignored, so a crafted value can't point the device at another file or path.
enum AvatarKey {
    static func isOwned(_ key: String, by owner: UUID) -> Bool {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == owner.uuidString.lowercased() else { return false }
        return parts[1].wholeMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg/) != nil
    }
}

/// Downloads another person's photo with a size cap, then hands the bytes to `SafeAvatar`.
enum AvatarDownload {
    static func fetch(_ url: URL, session: URLSession = .shared) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (bytes, response) = try? await session.bytes(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= Int64(SafeAvatar.maximumBytes)
        else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > SafeAvatar.maximumBytes { return nil }
            }
        } catch {
            return nil
        }
        return SafeAvatar.prepare(data)
    }
}
