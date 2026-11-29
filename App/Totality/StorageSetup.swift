import Foundation
import TotalityCore
import TotalityMail

/// Gives settings' storage bars their numbers. The app reads them, so Account doesn't need to know
/// about Photos or Mail: the sealed store and the mailbox each say how full they are, and this device
/// counts each module's share from what it already holds.
@MainActor
enum StorageSetup {
    /// Nil when the build has no backend settings.
    static func makeModel() -> StorageModel? {
        guard let token = AccountSetup.searchToken, let account = AccountSetup.accountID else { return nil }
        let sealed = SealedStoreClient(token: token)
        let mail = MailServerClient(token: token)
        return StorageModel(sources: .init(
            account: account,
            sealed: {
                let usage = try await sealed.usage()
                return StorageQuota(used: usage.used, limit: usage.limit)
            },
            mailbox: {
                do {
                    let list = try await mail.list()
                    return StorageQuota(used: list.used, limit: list.limit)
                } catch MailServerError.offline {
                    throw StorageReadError.offline
                }
            },
            parts: { @MainActor in
                async let photos = folderSize("Photos")
                async let reader = folderSize("Reader")
                async let mailbox = folderSize("Mail")
                return await [
                    StoragePart(name: "Photos", bytes: photos),
                    StoragePart(name: "Reader", bytes: reader),
                    StoragePart(name: "Mail", bytes: mailbox),
                ]
            }
        ))
    }

    /// The sealed copy a module keeps on this device, which is what it syncs.
    private nonisolated static func folderSize(_ name: String) async -> Int {
        await Task.detached(priority: .utility) { folderSizeNow(name) }.value
    }

    /// Synchronous, because newer SDKs forbid iterating a directory enumerator in async code.
    private nonisolated static func folderSizeNow(_ name: String) -> Int {
        // Only the signed-in account's own copy, which is what it syncs.
        guard let account = SignedInAccount.shared.id, let shared = try? ContentSetup.sharedBase(),
            case let base = AccountDataMigration.folder(for: account, in: shared).appendingPathComponent(name, isDirectory: true),
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        else { return 0 }
        var total = 0
        for case let file as URL in files {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += values?.fileSize ?? 0 }
        }
        return total
    }
}
