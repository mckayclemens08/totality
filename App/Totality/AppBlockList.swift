import Foundation
import TotalityCore
import TotalityMail
import TotalityMessages
import TotalitySocial

/// Social keeps its blocks on Totality's server, Messages on the chat server, and Mail in its own sealed
/// settings. This joins them, so a block made anywhere covers the person everywhere.
@MainActor
final class AppBlockList: BlockList {
    private weak var messages: MessagesModel?
    weak var social: SocialModel?
    weak var mail: MailAccountModel?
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
        await coverMail(name)
        guard let service = try chats() else { return }
        guard MessagesUsername.display(service.userID).lowercased() == account.lowercased() else { throw SocialError.signedOut }
        try await service.block(person: Self.matrixID(name), leaving: nil)
        await messages?.loadBlocked()
    }

    func extendFromMessages(_ name: String) async throws {
        let before = working
        let extending = Task {
            await before?.value
            let account = SignedInAccount.shared.id
            await coverMail(name)
            try await coverSocial(name, server(), account)
        }
        working = Task { _ = try? await extending.value }
        try await extending.value
    }

    /// The friendship ends with the block, both ways, so unblocking someone later doesn't bring it back.
    private func coverSocial(_ name: String, _ server: RestSocialServer, _ account: String?) async throws {
        guard let id = try await server.profile(name)?.id else { return }
        try check(account, nil)
        try? await server.setFollowing(false, name)
        try? await server.removeFollower(name)
        try check(account, nil)
        try await server.setBlocked(true, id)
        try check(account, nil)
        await social?.blockMade(name)
    }

    private func coverMail(_ name: String) async {
        guard let mail, mail.account != nil, mail.account == SignedInAccount.shared.id else { return }
        await mail.current.setPersonBlocked(name, true)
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
        if let mail, mail.account == account { await mail.current.setPersonBlocked(name, false) }
        try check(account, service)
        await messages?.loadBlocked()
        await social?.blockLifted(name)
    }

    /// Carries over blocks that couldn't reach the other places when they were made.
    func catchUp() {
        let before = working
        working = Task {
            await before?.value
            let account = SignedInAccount.shared.id
            guard let server = try? server(), let service = try? chats(),
                  let blocked = try? await server.blockedPeople().keys, (try? check(account, service)) != nil,
                  let known = try? await service.blocked(), (try? check(account, service)) != nil else { return }
            for name in blocked where !known.contains(Self.matrixID(name)) {
                guard !Task.isCancelled, (try? check(account, service)) != nil else { return }
                try? await service.block(person: Self.matrixID(name), leaving: nil)
            }
            let inMessages = known.map { MessagesUsername.display($0).lowercased() }
            for name in inMessages where !blocked.contains(name) {
                guard !Task.isCancelled, (try? check(account, service)) != nil else { return }
                try? await coverSocial(name, server, account)
            }
            for name in Set(blocked).union(inMessages) {
                guard !Task.isCancelled, (try? check(account, service)) != nil else { return }
                await coverMail(name)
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
