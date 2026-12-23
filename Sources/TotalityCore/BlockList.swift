import Foundation

/// Everyone you've blocked, in Social and in Messages. There's one list, so unblocking someone lifts all of it.
@MainActor
public protocol BlockList: AnyObject {
    func names() async throws -> [String]
    /// Extends a block `account` made in Social to that account's Messages.
    func block(_ name: String, by account: String) async throws
    func unblock(_ name: String) async throws
}
