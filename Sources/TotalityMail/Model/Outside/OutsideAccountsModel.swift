import AuthenticationServices
import Foundation
import Observation
import TotalityCore

/// Opens a provider's own sign-in page and hands back the address it returned to. The screen supplies
/// this, from SwiftUI's web authentication session.
public typealias OutsideWebSignIn = @MainActor (_ page: URL, _ callbackScheme: String) async throws -> URL

/// How adding an account ended.
public enum OutsideAddOutcome: Equatable, Sendable {
    case added
    /// The person closed the sign-in page, so nothing needs saying.
    case cancelled
    case failed(String)
}

/// The outside accounts screen's state. Nothing is shown as added until the provider accepted the
/// sign-in and it was kept, and a change that fails says why and leaves things as they were.
@MainActor
@Observable
public final class OutsideAccountsModel {
    public enum Phase: Equatable { case loading, ready, failed }

    public private(set) var phase = Phase.loading
    public private(set) var accounts: [OutsideAccount] = []
    /// Accounts with a change on its way, so their controls wait.
    public private(set) var busy = Set<UUID>()
    public private(set) var isAdding = false
    /// What went wrong with the last change to an account already here.
    public var notice: String?

    @ObservationIgnored private let store: any OutsideAccountStore

    public init(store: any OutsideAccountStore) {
        self.store = store
    }

    public var canAddMore: Bool { accounts.count < OutsideAccountLimits.most }

    public func load() async {
        do {
            accounts = try await store.outsideAccounts()
            phase = .ready
        } catch {
            phase = accounts.isEmpty ? .failed : .ready
        }
    }

    /// Nil when it was added. Otherwise what to tell the person, and nothing was kept.
    public func add(_ provider: OutsideProvider, address: String, appPassword: String) async -> String? {
        guard let signIn = OutsideSignIn(provider: provider, address: address, appPassword: appPassword) else {
            return "Enter the full address and the app password."
        }
        guard !isAdding else { return "Still checking the last one." }
        isAdding = true
        defer { isAdding = false }
        do {
            _ = try await store.addOutside(signIn)
            await load()
            return nil
        } catch let error as OutsideAccountError {
            return OutsideWording.problem(error, provider: provider)
        } catch {
            return OutsideWording.problem(.unavailable, provider: provider)
        }
    }

    /// Nil when the new app password was accepted and kept. Otherwise what to say, and the old one is still here.
    func renew(_ account: OutsideAccount, appPassword: String) async -> String? {
        guard !busy.contains(account.id) else { return "Still checking the last one." }
        busy.insert(account.id)
        defer { busy.remove(account.id) }
        do {
            try await store.renewAppPassword(account.id, appPassword: appPassword)
            notice = nil
            await load()
            return nil
        } catch {
            return OutsideWording.problem(error as? OutsideAccountError ?? .unavailable, provider: account.provider)
        }
    }

    /// Signs in on Google's own page, asking only to read, then keeps the account.
    public func addGoogle(signingIn web: OutsideWebSignIn) async -> OutsideAddOutcome {
        guard !isAdding else { return .failed("Still checking the last one.") }
        isAdding = true
        defer { isAdding = false }
        do {
            let request = try await store.googleSignIn(for: nil, sending: false)
            let callback = try await web(request.url, request.callbackScheme)
            _ = try await store.addGoogle(request, callback: callback)
            await load()
            return .added
        } catch {
            guard let error = Self.accountError(error) else { return .cancelled }
            return .failed(OutsideWording.problem(error, provider: .gmail))
        }
    }

    /// What else removing this account ends, for the screen to say first.
    public func alsoEnds(_ account: OutsideAccount) async -> Set<GoogleUse> {
        guard account.provider.signsInWithGoogle else { return [] }
        return await store.googleSharing(account.id).subtracting([.mail])
    }

    public func remove(_ account: OutsideAccount) async {
        await change(account) { try await self.store.removeOutside(account.id) }
    }

    /// Turning a Gmail account's sending on asks Google first, on its own page.
    public func setSending(_ account: OutsideAccount, on: Bool, signingIn web: @escaping OutsideWebSignIn) async {
        guard on, account.provider.signsInWithGoogle else {
            await change(account) { try await self.store.setOutsideSending(account.id, on: on) }
            return
        }
        await change(account) {
            let request = try await self.store.googleSignIn(for: account.id, sending: true)
            let callback = try await web(request.url, request.callbackScheme)
            try await self.store.allowGoogleSending(account.id, request, callback: callback)
        }
    }

    /// Regrant the same address. Closing Google leaves the account untouched.
    @discardableResult
    public func allowChanges(_ account: OutsideAccount, signingIn web: @escaping OutsideWebSignIn) async -> Bool {
        await change(account) {
            let request = try await self.store.googleSignIn(for: account.id, sending: false)
            let callback = try await web(request.url, request.callbackScheme)
            try await self.store.allowGoogleChanges(account.id, request, callback: callback)
        }
    }

    /// Asks Google once more for a Gmail account added before instant sync, so its sign-in carries the ID
    /// token push needs. Sending stays as it was.
    public func allowInstant(_ account: OutsideAccount, signingIn web: @escaping OutsideWebSignIn) async {
        await change(account) {
            let request = try await self.store.googleSignIn(for: account.id, sending: account.canSend)
            let callback = try await web(request.url, request.callbackScheme)
            if account.canSend {
                try await self.store.allowGoogleSending(account.id, request, callback: callback)
            } else {
                try await self.store.allowGoogleChanges(account.id, request, callback: callback)
            }
            GmailWatchBook.shared.setNeedsAllow(account.id, false)
        }
    }

    /// Nil for a closed sign-in page, which isn't a problem to show.
    static func accountError(_ error: any Error) -> OutsideAccountError? {
        if let error = error as? OutsideAccountError { return error == .cancelled ? nil : error }
        if let error = error as? ASWebAuthenticationSessionError {
            return error.code == .canceledLogin ? nil : .problem(.unexpected)
        }
        if error is CancellationError { return nil }
        return .unavailable
    }

    @discardableResult
    private func change(_ account: OutsideAccount, _ work: @escaping () async throws -> Void) async -> Bool {
        guard !busy.contains(account.id) else { return false }
        busy.insert(account.id)
        defer { busy.remove(account.id) }
        do {
            try await work()
            notice = nil
        } catch {
            notice = Self.accountError(error).map { OutsideWording.problem($0, provider: account.provider) }
            await load()
            return false
        }
        await load()
        return true
    }
}
