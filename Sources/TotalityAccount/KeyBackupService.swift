import Foundation
import Supabase
import TotalityCore

/// A backup as found on the servers, and whether Supabase's copy is in place.
public struct FetchedBackup: Sendable, Equatable {
    public let backup: KeyBackup
    public let inSupabase: Bool
    public let savedAt: Date?

    public init(backup: KeyBackup, inSupabase: Bool, savedAt: Date? = nil) {
        self.backup = backup
        self.inSupabase = inSupabase
        self.savedAt = savedAt
    }
}

/// Definite outcomes returned by the server when replacing a recovery key backup (ACC-05, Closing item 25).
public enum ReplaceBackupOutcome: Equatable, Sendable {
    case replaced
    case conflict
    case refused
    case freshCodeNeeded
    case unavailable
}

/// Where the locked key is kept. Everything here is ciphertext to the servers, because only the
/// recovery key opens it, and that never leaves the person's hands.
/// Each call names the account it's for, and does nothing once someone else is signed in.
public protocol KeyBackupService: Sendable {
    /// The signed-in account, which a device's key gets tied to. Read locally, so it works offline.
    func signedInAccountID() async -> String?
    /// Nil only when both servers answered that there's nothing. Any failure throws, because treating
    /// an outage as "no backup" could lead to a second recovery key over the first.
    func fetchBackup(for account: String) async throws -> FetchedBackup?
    /// Whether the account has ever put anything encrypted on the server. If it has, and its backup is gone, only a
    /// device that already has the content key may make a new one.
    func hasUploadedContent(for account: String) async throws -> Bool
    /// Throws `.backupExists` when another device got there first.
    func saveBackup(_ backup: KeyBackup, for account: String) async throws
    /// Returns whether Supabase now holds its copy.
    func restoreSupabaseCopy(_ backup: KeyBackup, for account: String) async -> Bool
    /// Returns whether the Matrix server now holds its copy.
    func copyBackupToMatrix(_ backup: KeyBackup, for account: String) async -> Bool
    /// Requests a one-time challenge bound to `account` and `expectedKeyID` for replacing the recovery key.
    func beginReplaceBackup(replacing expectedKeyID: String, for account: String) async throws -> String
    /// Submits a replacement backup signed by the OLD recovery key's password-reset credential.
    /// Transport/5xx failures throw so the caller treats the commit outcome as uncertain and retains both keys.
    func finishReplaceBackup(
        challenge: String,
        replacing expectedKeyID: String,
        backup: KeyBackup,
        passwordResetKey: String,
        twoFactorResetKey: String?,
        signature: String,
        for account: String
    ) async throws -> ReplaceBackupOutcome
    /// Swaps Matrix's secret-storage copy from `expectedKeyID` to `backup.keyID` and drops the old ciphertext.
    func replaceBackupInMatrix(_ backup: KeyBackup, replacing expectedKeyID: String, for account: String) async -> Bool
    /// Puts the public half of the password-reset key on file, where there's none. False when a different one
    /// is there, and nil when the server couldn't be asked.
    func setPasswordResetKey(_ key: String, for account: String) async throws -> Bool?
    func signedInUsername() async -> String?
}

public extension KeyBackupService {
    func beginReplaceBackup(replacing expectedKeyID: String, for account: String) async throws -> String {
        throw AccountError.recoveryReplacementUnavailable
    }
    func finishReplaceBackup(
        challenge: String,
        replacing expectedKeyID: String,
        backup: KeyBackup,
        passwordResetKey: String,
        twoFactorResetKey: String?,
        signature: String,
        for account: String
    ) async throws -> ReplaceBackupOutcome {
        .unavailable
    }
    func replaceBackupInMatrix(_ backup: KeyBackup, replacing expectedKeyID: String, for account: String) async -> Bool {
        false
    }
    func setPasswordResetKey(_ key: String, for account: String) async throws -> Bool? { nil }
    func signedInUsername() async -> String? { nil }
}

/// The device's content key, as the app exposes it.
public protocol ContentKeyAccess: Sendable {
    func rootKey() async throws -> ContentRootKey
    func adopt(_ key: ContentRootKey) async throws -> KeyMoveReport
    func keyOwner() async throws -> String?
    func claim(for account: String) async throws
    func settleExistingInstall(signedInAccount: String?) async throws
    func reassign(to account: String, provenBy key: ContentRootKey) async throws
    func release(by account: String) async throws
    func resetEmptyDevice() async throws
    func hasSealedContent() async throws -> Bool
    func joinedBackup() async throws -> String?
    func markJoined(_ fingerprint: String) async throws
}

extension SupabaseAccountService: KeyBackupService {
    private struct BackupRow: Codable {
        let key_id: String
        let backup: KeyBackup
        let created_at: String?
    }

    private struct NewBackupRow: Encodable {
        let owner_id: UUID
        let key_id: String
        let backup: KeyBackup
    }

    private struct BeginReplaceRequest: Encodable {
        let step = "begin"
        let oldKeyID: String
    }

    private struct BeginReplaceResponse: Decodable {
        let challenge: String
    }

    private struct FinishReplaceRequest: Encodable {
        let step = "finish"
        let oldKeyID: String
        let challenge: String
        let backup: KeyBackup
        let newResetKey: String
        let newTwoFactorResetKey: String?
        let signature: String
    }

    private struct ReplaceErrorBody: Decodable {
        let error: String?
    }

    private struct AnyRow: Decodable { let id: UUID }

    private struct Pass: Decodable {
        let token: String
    }

    public func signedInAccountID() async -> String? {
        client.auth.currentSession?.user.id.uuidString.lowercased()
    }

    public func signedInUsername() async -> String? { await currentUsername() }

    /// Supabase first, because it answers even when the Oracle server is down. A backup with a bad ID
    /// isn't one this app wrote, so it counts as a failure, not as nothing.
    public func fetchBackup(for account: String) async throws -> FetchedBackup? {
        try await mapErrors {
            let rows: [BackupRow] = try await client.from("key_backups").select("key_id, backup, created_at")
                .eq("owner_id", value: account).execute().value
            // Under someone else's sign-in, no rows says nothing about this account.
            guard await signedInAccountID() == account else { throw AccountError.failed }
            if let row = rows.first {
                guard row.backup.hasValidID, row.key_id == row.backup.keyID else { throw AccountError.failed }
                return FetchedBackup(backup: row.backup, inSupabase: true, savedAt: row.created_at.flatMap(Self.timestamp))
            }
            guard let backup = try await withMatrix(for: account, { try await $0.readBackup() }) else { return nil }
            guard backup.hasValidID else { throw AccountError.failed }
            return FetchedBackup(backup: backup, inSupabase: false)
        }
    }

    public func hasUploadedContent(for account: String) async throws -> Bool {
        try await mapErrors {
            let rows: [AnyRow] = try await client.from("content_objects").select("id").eq("owner_id", value: account).limit(1).execute().value
            guard await signedInAccountID() == account else { throw AccountError.failed }
            return !rows.isEmpty
        }
    }

    public func saveBackup(_ backup: KeyBackup, for account: String) async throws {
        try await mapErrors {
            let owner = try await client.auth.session.user.id
            // The database refuses a row for anyone but whoever is signed in, too.
            guard owner.uuidString.lowercased() == account else { throw AccountError.failed }
            do {
                try await client.from("key_backups")
                    .insert(NewBackupRow(owner_id: owner, key_id: backup.keyID, backup: backup))
                    .execute()
            } catch let error as PostgrestError where error.code == "23505" {
                throw AccountError.backupExists
            }
        }
    }

    public func restoreSupabaseCopy(_ backup: KeyBackup, for account: String) async -> Bool {
        do {
            try await saveBackup(backup, for: account)
            return true
        } catch {
            return false
        }
    }

    public func copyBackupToMatrix(_ backup: KeyBackup, for account: String) async -> Bool {
        do {
            try await withMatrix(for: account) { try await $0.writeBackup(backup) }
            return true
        } catch {
            return false
        }
    }

    private var replaceBackupEndpoint: URL { config.url.appending(path: "functions/v1/replace-key-backup") }

    public func beginReplaceBackup(replacing expectedKeyID: String, for account: String) async throws -> String {
        try await mapErrors {
            let session = try await client.auth.session
            guard session.user.id.uuidString.lowercased() == account else { throw AccountError.failed }
            var request = URLRequest(url: replaceBackupEndpoint)
            request.httpMethod = "POST"
            request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue(config.publishableKey, forHTTPHeaderField: "apikey")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(BeginReplaceRequest(oldKeyID: expectedKeyID))
            let (data, response) = try await MatrixSession.urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200:
                return try JSONDecoder().decode(BeginReplaceResponse.self, from: data).challenge
            case 404, 501:
                throw AccountError.recoveryReplacementUnavailable
            case 401:
                throw AccountError.signInEnded
            default:
                throw AccountError.failed
            }
        }
    }

    public func finishReplaceBackup(
        challenge: String,
        replacing expectedKeyID: String,
        backup: KeyBackup,
        passwordResetKey: String,
        twoFactorResetKey: String?,
        signature: String,
        for account: String
    ) async throws -> ReplaceBackupOutcome {
        try await mapErrors {
            let session = try await client.auth.session
            guard session.user.id.uuidString.lowercased() == account else { throw AccountError.failed }
            var request = URLRequest(url: replaceBackupEndpoint)
            request.httpMethod = "POST"
            request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue(config.publishableKey, forHTTPHeaderField: "apikey")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(FinishReplaceRequest(
                oldKeyID: expectedKeyID,
                challenge: challenge,
                backup: backup,
                newResetKey: passwordResetKey,
                newTwoFactorResetKey: twoFactorResetKey,
                signature: signature
            ))
            let (data, response) = try await MatrixSession.urlSession.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200:
                return .replaced
            case 409:
                return .conflict
            case 404, 501:
                return .unavailable
            case 403:
                let reason = (try? JSONDecoder().decode(ReplaceErrorBody.self, from: data))?.error
                return reason == "fresh_code_needed" ? .freshCodeNeeded : .refused
            case 400, 410:
                return .refused
            case 401:
                throw AccountError.signInEnded
            default:
                // 5xx or unexpected response: outcome is uncertain, caller must reconcile via readback.
                throw AccountError.failed
            }
        }
    }

    public func replaceBackupInMatrix(_ backup: KeyBackup, replacing expectedKeyID: String, for account: String) async -> Bool {
        do {
            try await withMatrix(for: account) { try await $0.replaceBackup(backup, replacing: expectedKeyID) }
            return true
        } catch {
            return false
        }
    }

    public func setPasswordResetKey(_ key: String, for account: String) async throws -> Bool? {
        do {
            let match: Bool = try await client.rpc("set_password_reset_key", params: ["p_owner": account, "p_key": key]).execute().value
            return match
        } catch let error as PostgrestError where error.code == "PT428" {
            throw ResetProofRequired()
        } catch { return nil }
    }

    /// A one-minute pass that signs this account in to the Matrix server. The password never leaves the
    /// account server: this asks with the current sign-in token only.
    public func matrixPass() async throws -> String {
        try await mapErrors {
            let pass: Pass = try await client.functions.invoke("matrix-login", options: FunctionInvokeOptions(method: .post))
            return pass.token
        }
    }

    /// The Matrix server makes an account the first time a pass signs it in (`register_user` in
    /// server/tuwunel.toml), so this signs in and straight back out. Nothing is left behind: no token is
    /// kept, the device is removed at once, and no keys are made. Messages makes this device's own keys on
    /// the device when it first opens. The password plays no part; the pass comes from the sign-in token.
    public func setUpMessagesAccount() async throws -> String {
        try await mapErrors {
            let session = try await MatrixSession.signIn(with: try await matrixPass(), deviceName: "Totality setup")
            await session.signOut()
            // "@name:usetotality.com" -> "name": whoever the pass really was for, even if the account changed.
            guard session.userID.hasPrefix("@"), let colon = session.userID.firstIndex(of: ":") else { throw AccountError.failed }
            return String(session.userID[session.userID.index(after: session.userID.startIndex)..<colon])
        }
    }

    /// A key-backup Matrix session lasts for one job and is then thrown away, so its token is never stored.
    /// (Messages keeps its own long-lived session, in the Keychain, under App/Totality.)
    private func withMatrix<Result: Sendable>(for account: String, _ work: @Sendable (MatrixSession) async throws -> Result) async throws -> Result {
        let pass = try await matrixPass()
        guard await signedInAccountID() == account else { throw AccountError.failed }
        let session = try await MatrixSession.signIn(with: pass)
        do {
            let result = try await work(session)
            await session.signOut()
            return result
        } catch {
            await session.signOut()
            throw error
        }
    }
}

/// Just enough of Matrix's client API to read and write account data, in the standard secret storage
/// layout. Private messaging will use a real Matrix SDK when Phase 2 opens.
struct MatrixSession: Sendable {
    static let server = URL(string: "https://matrix.usetotality.com")!
    static let urlSession = URLSession(configuration: .ephemeral)
    private static let defaultKeyType = "m.secret_storage.default_key"

    private struct Login: Decodable {
        let access_token: String
        let user_id: String
    }

    private struct DefaultKey: Codable {
        let key: String
    }

    private struct KeyDescription: Codable {
        let algorithm: String
        let iv: String
        let mac: String
    }

    private struct SecretContent: Codable {
        let encrypted: [String: LockedSecret.Stored]
    }

    let accessToken: String
    let userID: String

    static func signIn(with pass: String, deviceName: String = "Totality key backup") async throws -> MatrixSession {
        var request = URLRequest(url: server.appendingPathComponent("_matrix/client/v3/login"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "type": "org.matrix.login.jwt", "token": pass, "initial_device_display_name": deviceName,
        ])
        let (data, response) = try await urlSession.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AccountError.failed }
        let login = try JSONDecoder().decode(Login.self, from: data)
        return MatrixSession(accessToken: login.access_token, userID: login.user_id)
    }

    func signOut() async {
        var request = authorized(path: "_matrix/client/v3/logout", method: "POST")
        request.httpBody = Data("{}".utf8)
        _ = try? await Self.urlSession.data(for: request)
    }

    /// Refuses to replace a different backup. It may be the only copy of a key someone still needs.
    func writeBackup(_ backup: KeyBackup) async throws {
        guard backup.hasValidID else { throw AccountError.failed }
        if let current = try await get(DefaultKey.self, type: Self.defaultKeyType), current.key != backup.keyID {
            throw AccountError.backupExists
        }
        try await put(
            KeyDescription(algorithm: KeyBackup.algorithm, iv: backup.check.iv, mac: backup.check.mac),
            type: "m.secret_storage.key.\(backup.keyID)"
        )
        try await put(SecretContent(encrypted: [backup.keyID: .init(backup.secret)]), type: KeyBackup.secretName)
        try await put(DefaultKey(key: backup.keyID), type: Self.defaultKeyType)
    }

    /// Swaps `default_key` from `expectedKeyID` to `backup.keyID`, keeping the old secret alive until the
    /// default pointer moves, then drops the old secret ciphertext.
    func replaceBackup(_ backup: KeyBackup, replacing expectedKeyID: String) async throws {
        guard backup.hasValidID, Self.isValidID(expectedKeyID) else { throw AccountError.failed }
        if let current = try await get(DefaultKey.self, type: Self.defaultKeyType)?.key,
           current != expectedKeyID, current != backup.keyID {
            throw AccountError.backupExists
        }
        var secrets: [String: LockedSecret.Stored] = [:]
        if expectedKeyID != backup.keyID,
           let existingSecrets = try await get(SecretContent.self, type: KeyBackup.secretName)?.encrypted,
           let oldSecret = existingSecrets[expectedKeyID] {
            secrets[expectedKeyID] = oldSecret
        }
        secrets[backup.keyID] = .init(backup.secret)
        try await put(
            KeyDescription(algorithm: KeyBackup.algorithm, iv: backup.check.iv, mac: backup.check.mac),
            type: "m.secret_storage.key.\(backup.keyID)"
        )
        try await put(SecretContent(encrypted: secrets), type: KeyBackup.secretName)
        try await put(DefaultKey(key: backup.keyID), type: Self.defaultKeyType)
        if expectedKeyID != backup.keyID {
            try await put(SecretContent(encrypted: [backup.keyID: .init(backup.secret)]), type: KeyBackup.secretName)
        }
    }

    /// Nil only when there's no default key at all. A default key with parts missing means a backup
    /// exists and is damaged, and that must never look like there being no backup. The ID is checked
    /// first, because it's about to go into a URL.
    func readBackup() async throws -> KeyBackup? {
        guard let id = try await get(DefaultKey.self, type: Self.defaultKeyType)?.key else { return nil }
        guard Self.isValidID(id),
              let description = try await get(KeyDescription.self, type: "m.secret_storage.key.\(id)"),
              let secret = try await get(SecretContent.self, type: KeyBackup.secretName)?.encrypted[id]
        else { throw AccountError.failed }
        return KeyBackup(
            keyID: id,
            check: LockedSecret(iv: description.iv, ciphertext: "", mac: description.mac),
            secret: secret.locked
        )
    }

    static func isValidID(_ id: String) -> Bool {
        id.count == 32 && id.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
    }

    private func put(_ value: some Encodable, type: String) async throws {
        var request = authorized(path: accountDataPath(type), method: "PUT")
        request.httpBody = try JSONEncoder().encode(value)
        let (_, response) = try await Self.urlSession.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AccountError.failed }
    }

    private func get<Value: Decodable>(_ value: Value.Type, type: String) async throws -> Value? {
        let (data, response) = try await Self.urlSession.data(for: authorized(path: accountDataPath(type), method: "GET"))
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try JSONDecoder().decode(value, from: data)
        case 404: return nil
        default: throw AccountError.failed
        }
    }

    private func accountDataPath(_ type: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let user = userID.addingPercentEncoding(withAllowedCharacters: allowed) ?? userID
        return "_matrix/client/v3/user/\(user)/account_data/\(type)"
    }

    func authorized(path: String, method: String) -> URLRequest {
        var components = URLComponents(url: Self.server, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = "/" + path
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }
}

extension LockedSecret {
    /// A locked secret in the shape Matrix account data stores it.
    fileprivate struct Stored: Codable {
        let iv: String
        let ciphertext: String
        let mac: String

        init(_ secret: LockedSecret) {
            iv = secret.iv
            ciphertext = secret.ciphertext
            mac = secret.mac
        }

        var locked: LockedSecret {
            LockedSecret(iv: iv, ciphertext: ciphertext, mac: mac)
        }
    }
}

struct ResetProofRequired: Error {}
