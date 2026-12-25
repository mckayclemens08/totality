import Foundation
import TotalityCore

/// Calls on their way into People's history. It can't be written with the phone locked or while an account opens
/// or closes, so each call waits in this iPhone's Keychain, which can, until the history has kept it.
public enum WaitingCalls {
    static func item(_ account: String) -> String { "waiting." + account }

    /// False when it couldn't be kept.
    @discardableResult
    public static func add(_ record: CallRecord, account: String, keys: any KeyStore = CallerBook.keys) -> Bool {
        save([record] + all(account: account, keys: keys), account: account, keys: keys)
    }

    /// Newest first.
    public static func all(account: String, keys: any KeyStore = CallerBook.keys) -> [CallRecord] {
        guard let data = (try? keys.load(item(account))).flatMap({ $0 }) else { return [] }
        return (try? JSONDecoder().decode(CallHistory.self, from: data))?.calls ?? []
    }

    /// The history has it now.
    public static func kept(_ id: UUID, account: String, keys: any KeyStore = CallerBook.keys) {
        let calls = all(account: account, keys: keys)
        guard calls.contains(where: { $0.id == id }) else { return }
        save(calls.filter { $0.id != id }, account: account, keys: keys)
    }

    public static func clear(account: String, keys: any KeyStore = CallerBook.keys) { try? keys.delete(item(account)) }

    @discardableResult
    private static func save(_ calls: [CallRecord], account: String, keys: any KeyStore) -> Bool {
        do {
            if calls.isEmpty { try keys.delete(item(account)) } else { try keys.save(try JSONEncoder().encode(CallHistory(calls: calls)), as: item(account)) }
            return true
        } catch {
            return false
        }
    }
}
