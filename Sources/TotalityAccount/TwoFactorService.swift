import Foundation
import Supabase
import TotalityCore

/// A new authenticator, before its first code. The key makes every code there will ever be, so it's only
/// ever shown on the setup screen and never printed, kept or logged.
public struct TwoFactorSetup: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let id: String
    let key: String
    let username: String

    public init(id: String, key: String, username: String) {
        self.id = id
        self.key = key
        self.username = username
    }

    /// What the QR code holds. Named with the username, since the account's address is a placeholder.
    var link: URL? { url(scheme: "otpauth") }
    /// The same, opened by Apple's Passwords.
    var passwordsLink: URL? { url(scheme: "apple-otpauth") }

    /// The key in fours, for typing.
    var groupedKey: String {
        stride(from: 0, to: key.count, by: 4).map { String(key.dropFirst($0).prefix(4)) }.joined(separator: " ")
    }

    private func url(scheme: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "totp"
        parts.path = "/Totality:\(username)"
        parts.queryItems = [
            .init(name: "secret", value: key), .init(name: "issuer", value: "Totality"),
            .init(name: "algorithm", value: "SHA1"), .init(name: "digits", value: "6"), .init(name: "period", value: "30"),
        ]
        return parts.url
    }

    public var description: String { "TwoFactorSetup" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Turning two-factor on and off. Supabase makes the authenticator's key and checks every code.
public protocol TwoFactorService: Sendable {
    func signedInAccountID() async -> String?
    /// When it was turned on, or nil while it's off.
    func twoFactorSince() async throws -> Date?
    /// Whether the server would refuse a password alone and could take a recovery key in place of a code. Nobody
    /// turns this on without both.
    func recoveryIsReady() async throws -> Bool
    /// The key that would work now, or nil when none has been confirmed for the authenticator in use.
    func twoFactorResetKey() async throws -> String?
    /// Needs a code from the last five minutes.
    func setTwoFactorResetKey(_ key: String) async throws
    func startTwoFactor() async throws -> TwoFactorSetup
    /// Drops an authenticator that never gave its first code.
    func cancelTwoFactor(_ setup: TwoFactorSetup) async
    /// The new authenticator's first code. An older one keeps working until `removeOldAuthenticators`.
    func finishTwoFactor(_ setup: TwoFactorSetup, code: String) async throws
    /// Leaves only the newest. Called once the recovery key is confirmed for it, never before.
    func removeOldAuthenticators() async throws
    /// A code from the newest authenticator.
    func proveTwoFactor(code: String) async throws
    func turnOffTwoFactor(code: String) async throws
}

/// A password sign-in that still needs its code. It never reaches the app's own session, or the Keychain, so
/// nothing in the app can mistake it for being signed in.
actor PendingSignIn {
    private(set) var client: SupabaseClient?

    func hold(_ client: SupabaseClient) { self.client = client }
    func clear() { client = nil }
}

/// Codes depend on the time, so a clock that's off explains a code that won't match.
enum ClockCheck {
    static func isOff(serverDate: String?, now: Date = .now) -> Bool {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let serverDate, let date = format.date(from: serverDate) else { return false }
        return abs(date.timeIntervalSince(now)) > 45
    }
}

extension SupabaseAccountService: TwoFactorService {
    public func twoFactorSince() async throws -> Date? {
        try await mapErrors { try await client.auth.user().confirmedFactors.map(\.createdAt).min() }
    }

    public func recoveryIsReady() async throws -> Bool {
        try await mapErrors {
            var request = URLRequest(url: resetEndpoint)
            request.setValue("Bearer \(try await client.auth.session.accessToken)", forHTTPHeaderField: "Authorization")
            request.setValue(config.publishableKey, forHTTPHeaderField: "apikey")
            let (_, response) = try await MatrixSession.urlSession.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 204
        }
    }

    public func twoFactorResetKey() async throws -> String? {
        try await mapErrors {
            let key: String? = try await client.rpc("two_factor_reset_key").execute().value
            return key
        }
    }

    public func setTwoFactorResetKey(_ key: String) async throws {
        try await mapErrors { try await client.rpc("set_two_factor_reset_key", params: ["p_key": key]).execute() }
    }

    public func startTwoFactor() async throws -> TwoFactorSetup {
        try await mapErrors {
            let user = try await client.auth.user()
            // Ones left behind when a setup wasn't finished.
            for factor in user.factors ?? [] where factor.status == .unverified {
                try await client.auth.mfa.unenroll(params: MFAUnenrollParams(factorId: factor.id))
            }
            let made = try await client.auth.mfa.enroll(params: MFATotpEnrollParams(issuer: "Totality"))
            guard let key = made.totp?.secret, let name = user.email.flatMap({ Username(address: $0) }) else { throw AccountError.failed }
            return TwoFactorSetup(id: made.id, key: key, username: name.value)
        }
    }

    public func cancelTwoFactor(_ setup: TwoFactorSetup) async {
        _ = try? await client.auth.mfa.unenroll(params: MFAUnenrollParams(factorId: setup.id))
    }

    public func finishTwoFactor(_ setup: TwoFactorSetup, code: String) async throws {
        try await mapErrors {
            _ = try await client.auth.mfa.challengeAndVerify(params: MFAChallengeAndVerifyParams(factorId: setup.id, code: code))
        }
    }

    public func removeOldAuthenticators() async throws {
        try await mapErrors {
            for old in try await client.auth.user().confirmedFactors.dropFirst() {
                try await client.auth.mfa.unenroll(params: MFAUnenrollParams(factorId: old.id))
            }
        }
    }

    public func proveTwoFactor(code: String) async throws {
        try await mapErrors {
            // Only the newest: an older one is removed next, and a session loses its code with its authenticator.
            _ = try await verify(code, on: client, factors: Array(try await client.auth.user().confirmedFactors.prefix(1)))
        }
    }

    public func turnOffTwoFactor(code: String) async throws {
        try await mapErrors {
            let factors = try await client.auth.user().confirmedFactors
            guard !factors.isEmpty else { return }
            let used = try await verify(code, on: client, factors: factors).factor
            // The one this session used goes last, because removing it takes away the right to remove the others.
            for factor in factors.filter({ $0.id != used }) + factors.filter({ $0.id == used }) {
                try await client.auth.mfa.unenroll(params: MFAUnenrollParams(factorId: factor.id))
            }
        }
    }

    // MARK: - The second half of signing in

    public func finishSignIn(code: String) async throws {
        try await mapErrors {
            guard let side = await pending.client else { throw AccountError.signInEnded }
            // Moving into the app's own session can fail after the code was right, so a second try skips the code.
            var session = try await side.auth.session
            if JWTClaims.level(session.accessToken) != "aal2" {
                session = try await verify(code, on: side, factors: session.user.confirmedFactors).session
            }
            try await adopt(session)
            await pending.clear()
        }
    }

    /// The recovery key stays here: only a signature made with a key derived from it is sent, over a challenge
    /// the server takes once. That turns two-factor off and ends every other session. It touches no other key.
    public func finishSignIn(recoveryKey: RecoveryKey) async throws {
        try await mapErrors {
            guard let side = await pending.client else { throw AccountError.signInEnded }
            let session = try await side.auth.session
            if let data = try await askReset(["step": "begin"], token: session.accessToken) {
                let challenge = try JSONDecoder().decode(ResetChallenge.self, from: data).challenge
                let signature = try TwoFactorResetKey(recoveryKey).answer(account: session.user.id, challenge: challenge)
                _ = try await askReset(["step": "finish", "signature": signature], token: session.accessToken)
            }
            try await adopt(session)
            await pending.clear()
        }
    }

    public func cancelSignIn() async {
        let side = await pending.client
        await pending.clear()
        try? await side?.auth.signOut(scope: .local)
    }

    /// The account server ends a session when another device turns two-factor on or signs this one out. Asking
    /// who's signed in is what finds out, and the SDK then drops the session it kept.
    public func sessionEnded() async -> Bool {
        // The SDK may have found out first and dropped the session. Not being able to read it isn't the same.
        guard client.auth.currentSession != nil else { return sessionStorage.wasRemoved }
        do {
            let user = try await client.auth.user()
            guard let token = client.auth.currentSession?.accessToken else { return true }
            guard !user.confirmedFactors.isEmpty, JWTClaims.level(token) != "aal2" else { return false }
            // Every server refuses this session, so it isn't kept.
            try? await client.auth.signOut(scope: .local)
            return true
        } catch {
            guard Self.saysSessionIsOver(error) else { return false }
            try? await client.auth.signOut(scope: .local)
            return true
        }
    }

    /// Only the account server's own answer that the session or the account is gone. No connection, a busy server
    /// or an answer that isn't the account server's says nothing about the session.
    static func saysSessionIsOver(_ error: any Error) -> Bool {
        guard let code = (error as? AuthError)?.errorCode else { return false }
        return [.sessionNotFound, .sessionExpired, .refreshTokenNotFound, .refreshTokenAlreadyUsed, .userNotFound].contains(code)
    }

    /// Tries the code on each authenticator, since there are two for a moment while moving to another app.
    private func verify(_ code: String, on client: SupabaseClient, factors: [Factor]) async throws -> (session: Session, factor: String) {
        var refused: any Error = AccountError.failed
        for factor in factors {
            do {
                return (try await client.auth.mfa.challengeAndVerify(params: MFAChallengeAndVerifyParams(factorId: factor.id, code: code)), factor.id)
            } catch let error as AuthError where error.errorCode == .mfaVerificationFailed {
                refused = error
            }
        }
        throw refused
    }

    private var resetEndpoint: URL { config.url.appending(path: "functions/v1/two-factor-reset") }

    private struct ResetChallenge: Decodable { let challenge: String }
    private struct ResetProblem: Decodable { let error: String }

    /// Nil when two-factor turned out to be off already, so there's nothing to reset.
    private func askReset(_ body: [String: String], token: String) async throws -> Data? {
        var request = URLRequest(url: resetEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(config.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await MatrixSession.urlSession.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200, 204: return data
        case 401: throw AccountError.signInEnded
        case 403: throw AccountError.wrongRecoveryKey
        case 409:
            if (try? JSONDecoder().decode(ResetProblem.self, from: data))?.error == "off" { return nil }
            throw AccountError.recoveryKeyNotOnFile
        case 429: throw AccountError.rateLimited
        default: throw AccountError.failed
        }
    }
}

extension User {
    /// Authenticators that have given a first code, newest first. Only these count.
    var confirmedFactors: [Factor] {
        (factors ?? []).filter { $0.status == .verified }.sorted { $0.createdAt > $1.createdAt }
    }
}

/// What a session token says about itself. Read only to decide what to show; the servers check the real thing.
enum JWTClaims {
    private struct Claims: Decodable { let aal: String? }

    static func level(_ token: String) -> String? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var text = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: text).flatMap { try? JSONDecoder().decode(Claims.self, from: $0) }?.aal
    }
}
