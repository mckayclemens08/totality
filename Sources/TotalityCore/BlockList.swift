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

/// What the one merged block list decides, apart from where each block is kept. Social names are lowercase handles.
public enum BlockMerge {
    /// Everyone blocked in either place, once each.
    public static func names(social: some Sequence<String>, messages: some Sequence<String>) -> [String] {
        Set(social.map { $0.lowercased() }).union(messages.map { $0.lowercased() }).sorted()
    }

    /// Blocks that reached only one place, to carry to the other.
    public static func missing(social: some Sequence<String>, messages: some Sequence<String>) -> (inMessages: [String], inSocial: [String]) {
        let social = Set(social.map { $0.lowercased() }), messages = Set(messages.map { $0.lowercased() })
        return (social.subtracting(messages).sorted(), messages.subtracting(social).sorted())
    }

    /// Unblocks Mail hasn't taken yet. Blocking someone again takes them off.
    public static func waiting(_ list: [String], _ name: String, waits: Bool) -> [String] {
        let others = list.filter { $0 != name.lowercased() }
        return waits ? others + [name.lowercased()] : others
    }
}
