import Foundation
import TotalityAccount
import TotalityCore
import TotalityMessages

/// Connects sign-in to this device's Keychain. Nil when the build has no backend settings.
@MainActor
enum AccountSetup {
    /// The app's sign-in token for web search, or nil when the build has no backend settings.
    private(set) static var searchToken: (@Sendable () async throws -> String)?
    /// A sign-in token verified against the requesting module's bound account ID.
    private(set) static var accessTokenForAccount: (@Sendable (String) async throws -> String)?
    /// The signed-in username, which is also the mail address's first half.
    private(set) static var username: (@Sendable () async -> String?)?
    /// The one-minute Matrix pass for Messages, and the account its stores belong to.
    private(set) static var matrixPass: (@Sendable () async throws -> String)?
    private(set) static var accountID: (@Sendable () async -> String?)?
    /// Where one account's photos keep their rows, and the sealed store's sign-in for that account.
    private(set) static var photoRows: ((String) -> SupabasePhotoRows)?
    /// What locks Messages' key backup: derived from the content key, and only once that key is the
    /// account's backed-up one, which the recovery key restores. Never from the password.
    private(set) static var messagesRecovery: (@Sendable (String) async -> String?)?
    /// How much of the account's sealed storage is used, of how much.
    private(set) static var storageUsage: (@Sendable () async throws -> SealedStoreUsage)?
    /// Other people's public profiles, which Messages reaches through the `ModuleRegistry`.
    private(set) static var profiles: (any ProfileDirectory)?
    /// Where Social's public side is: the backend and its publishable key, never a secret.
    private(set) static var config: AccountConfig?
    /// Active Supabase user ID, device public key, device signer, and device registration for Group invite links.
    private(set) static var currentUserID: (@Sendable () async throws -> UUID)?
    private(set) static var devicePublicKey: (@Sendable () throws -> Data)?
    private(set) static var signWithDeviceKey: (@Sendable (Data) throws -> Data)?
    private(set) static var registerDevice: (@Sendable () async throws -> Void)?
    private(set) static var bindMessagesDevice: (@Sendable (UUID, String) async throws -> Void)?

    static func makeModel(content: any ContentKeyAccess) -> AccountModel? {
        guard let config = AccountConfig.fromBundle() else { return nil }
        self.config = config
        let service = SupabaseAccountService(
            config: config,
            sessionStore: KeychainKeyStore(service: "app.totality.session"),
            deviceStore: KeychainKeyStore(service: "app.totality.device")
        )
        searchToken = { try await service.accessToken() }
        accessTokenForAccount = { account in try await service.accessToken(forAccount: account) }
        username = { await service.currentUsername() }
        matrixPass = { try await service.matrixPass() }
        accountID = { await service.signedInAccountID() }
        currentUserID = { try await service.currentUserID() }
        devicePublicKey = { try service.devicePublicKey() }
        signWithDeviceKey = { try service.signWithDeviceKey($0) }
        registerDevice = { try await service.registerDevice() }
        bindMessagesDevice = { try await service.bindNativeDevice(owner: $0, matrix: $1) }
        photoRows = { service.photoRows(for: $0) }
        let sealedStore = SealedStoreClient(token: { try await service.accessToken() })
        storageUsage = { try await sealedStore.usage() }
        profiles = service
        messagesRecovery = { account in
            let joined = (try? await content.joinedBackup()) != nil
            let owner = try? await content.keyOwner()
            guard RecoverySecretRule.allows(keyOwner: owner, account: account, joinedBackup: joined),
                  let key = try? await content.rootKey() else { return nil }
            return key.matrixRecoverySecret()
        }
        let backup = BackupModel(
            service: service, content: content,
            saved: SavedRecoveryKeys(store: KeychainKeyStore(syncedService: "app.totality.recovery-key"))
        )
        let model = AccountModel(service: service, backup: backup, sync: SyncModel(), syncRemote: service.syncRemote)
        // A browser is only ever given a key the recovery key can also restore.
        model.pairing = PairBrowserModel(
            service: service, rootKey: { try await content.rootKey() },
            keyIsBackedUp: { if case .ready = backup.phase { true } else { false } }
        )
        model.browsers = BrowsersModel(service: service)
        model.twoFactor = TwoFactorModel(service: service, backup: backup)
        return model
    }

    /// Messages for whoever is signed in. The Matrix SDK is linked for iPhone only.
    static func makeMessages() -> MessagesModel {
        #if canImport(MatrixRustSDK)
        var connector: MessagesConnector?
        if let pass = matrixPass {
            connector = { account in try await MatrixMessagesService.open(account: account, pass: pass) }
        }
        let recovery: @Sendable (String) async -> String? = { account in
            let secret = await MainActor.run { AccountSetup.messagesRecovery }
            return await secret?(account)
        }
        // "Who can message me" and message requests, with the signed-in person's own Supabase token.
        var privacy: (any MessagePrivacyService)?
        if let config, let token = searchToken {
            privacy = RestMessagePrivacy(base: config.url, publishableKey: config.publishableKey, token: token)
        }
        return MessagesModule.makeModel(account: accountID, connector: connector, recoverySecret: recovery, privacy: privacy)
        #else
        return MessagesModule.makeModel(
            account: accountID, connector: nil,
            unavailableReason: "Messages runs in the iPhone app. Open Totality's iPhone version on this Mac to use it."
        )
        #endif
    }
}
