import Foundation

/// Everyone you've blocked. Blocking a person covers Social, Messages and their Totality mail wherever you do it,
/// and unblocking lifts all of it.
@MainActor
public protocol BlockList: AnyObject {
    func names() async throws -> [String]
    /// Extends a block `account` made in Social to that account's Messages and Mail.
    func block(_ name: String, by account: String) async throws
    /// Extends a block made in Messages to Social and Mail. `account` is the ID of the account that made it.
    func extendFromMessages(_ name: String, by account: String) async throws
    func unblock(_ name: String) async throws
}
