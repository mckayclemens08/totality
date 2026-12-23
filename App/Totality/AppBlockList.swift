import Foundation
import TotalityCore
import TotalityMessages
import TotalitySocial

/// Social keeps its blocks on Totality's server and Messages keeps its own on the chat server. This joins them.
@MainActor
final class AppBlockList: BlockList {
    private weak var messages: MessagesModel?
    weak var social: SocialModel?
    /// Catching up and unblocking take turns, so one never undoes the other.
    private var working: Task<Void, Never>?

    init(messages: MessagesModel) { self.messages = messages }

    private func server() throws -> RestSocialServer {
        guard let config = AccountSetup.config, let token = AccountSetup.accessTokenForAccount, let username = AccountSetup.username,
              let account = SignedInAccount.shared.id else { throw SocialError.signedOut }
        // Tied to this account, so a request that outlives it fails instead of using the next one's.
        return RestSocialServer(base: config.url, publishableKey: config.publishableKey, token: { try await token(account) }, username: username)
    }

    /// Nil where this build has no Messages, so there's nothing there to lift.
    private func chats() throws -> (any MessagesService)? {
        if case .unavailable = messages?.phase { return nil }
        guard let service = messages?.connectedService else { throw MessagesError.failed("Messages is still connecting.") }
        return service
    }

    private static func matrixID(_ name: String) -> String { "@\(name.lowercased()):usetotality.com" }

    func names() async throws -> [String] {
        let account = SignedInAccount.shared.id
        let service = try chats()
        let inSocial = try await server().blockedPeople().keys
        try check(account, service)
        let inMessages = try await service?.blocked().map { MessagesUsername.display($0).lowercased() } ?? []
        try check(account, service)
        return Set(inSocial).union(inMessages).sorted()
    }

    func block(_ name: String, by account: String) async throws {
        guard let service = try chats() else { return }
        guard MessagesUsername.display(service.userID).lowercased() == account.lowercased() else { throw SocialError.signedOut }
        try await service.block(person: Self.matrixID(name), leaving: nil)
        await messages?.loadBlocked()
    }

    /// Social first: if the second half fails they're still listed, so Unblock can be pressed again.
    func unblock(_ name: String) async throws {
        let account = SignedInAccount.shared.id
        let server = try server(), service = try chats()
        let before = working
        let lifting = Task {
            await before?.value
            try await lift(name, account, server, service)
        }
        working = Task { _ = try? await lifting.value }
        try await lifting.value
    }

    private func lift(_ name: String, _ account: String?, _ server: RestSocialServer, _ service: (any MessagesService)?) async throws {
        try check(account, service)
        let id = try await server.blockedPeople()[name.lowercased()]
        try check(account, service)
        if let id { try await server.setBlocked(false, id) }
        if let service, try await service.blocked().contains(Self.matrixID(name)) {
            try await service.unblock(Self.matrixID(name))
        }
        try check(account, service)
        await messages?.loadBlocked()
        await social?.blockLifted(name)
    }

    /// Carries over blocks made in Social while Messages wasn't connected.
    func catchUp() {
        let before = working
        working = Task {
            await before?.value
            let account = SignedInAccount.shared.id
            guard let server = try? server(), let service = try? chats(),
                  let blocked = try? await server.blockedPeople().keys, !blocked.isEmpty,
                  let known = try? await service.blocked() else { return }
            for name in blocked where !known.contains(Self.matrixID(name)) {
                guard !Task.isCancelled, (try? check(account, service)) != nil else { return }
                try? await service.block(person: Self.matrixID(name), leaving: nil)
            }
            await messages?.loadBlocked()
        }
    }

    /// One account's blocks never reach another's.
    private func check(_ account: String?, _ service: (any MessagesService)?) throws {
        guard account != nil, SignedInAccount.shared.id == account else { throw SocialError.signedOut }
        guard let service else { return }
        guard service.account == account, messages?.connectedService === service else { throw SocialError.signedOut }
    }
}
