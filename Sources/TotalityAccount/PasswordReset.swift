import Foundation
import TotalityCore

extension SupabaseAccountService {
    private struct ResetChallenge: Decodable { let challenge: String }

    /// The recovery key stays here: only a signature made with a key derived from it is sent, and it's good for
    /// this username and this new password alone. The server ends every session (docs/simpler-setup.md).
    public func resetPassword(username: Username, recoveryKey: RecoveryKey, newPassword: String) async throws {
        try await mapErrors {
            guard let data = try await askPasswordReset(["step": "begin", "username": username.value]) else { throw AccountError.failed }
            let challenge = try JSONDecoder().decode(ResetChallenge.self, from: data).challenge
            let signature = try PasswordResetKey(recoveryKey).answer(username: username.value, challenge: challenge, newPassword: newPassword)
            do {
                _ = try await askPasswordReset([
                    "step": "finish", "username": username.value, "challenge": challenge, "signature": signature, "password": newPassword,
                ])
            } catch let error as AccountError where error != .failed {
                throw error
            } catch {
                // It was sent, so it may have been done.
                throw AccountError.resetUnsure
            }
        }
    }

    private func askPasswordReset(_ body: [String: String]) async throws -> Data? {
        var request = URLRequest(url: config.url.appending(path: "functions/v1/password-reset"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(config.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await MatrixSession.urlSession.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 204: return nil
        case 403: throw AccountError.resetRefused
        case 422: throw AccountError.weakPassword
        case 429: throw AccountError.rateLimited
        default: throw AccountError.failed
        }
    }
}
