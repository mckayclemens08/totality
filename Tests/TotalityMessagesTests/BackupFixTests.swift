import Foundation
import Testing
@testable import TotalityMessages

private let account = "8b3c1f0e-2d4a-4c6b-9e8f-0a1b2c3d4e5f"

/// A backup the recovery secret can't open, until the person chooses Start new backup.
private final class PausedBackupService: MessagesService, @unchecked Sendable {
    let account = "8b3c1f0e-2d4a-4c6b-9e8f-0a1b2c3d4e5f"
    let userID = "@mckay_clemens:usetotality.com"
    private let lock = NSLock()
    private var _started: [String] = []
    var startResult: MessageKeys = .backedUp
    var started: [String] { lock.withLock { _started } }

    func observeChats(_ onChange: @escaping @Sendable ([ChatSummary]) -> Void) async throws { onChange([]) }
    func observeConnection(_ onChange: @escaping @Sendable (Connection) -> Void) { onChange(.online) }
    func accept(_ chat: String) async throws {}
    func decline(_ chat: String) async throws {}
    func block(_ chat: String) async throws {}
    func startChat(with username: String) async throws -> String { "!dm" }
    func openChat(_ chat: String) async throws -> any ChatChannel { throw MessagesError.failed("unused") }
    func startGroup(with usernames: [String], name: String?, photo: GroupPhoto?) async throws -> String { "!group" }
    func groupPhoto(_ location: String) async throws -> Data { Data() }
    func block(person: String, leaving chat: String?) async throws {}
    func blocked() async throws -> [String] { [] }
    func unblock(_ person: String) async throws {}
    func leave(_ chat: String) async throws {}
    func settleKeys(recoverySecret: String?) async -> MessageKeys { .doesntOpen }
    func startNewBackup(recoverySecret: String) async -> MessageKeys {
        lock.withLock { _started.append(recoverySecret) }
        return startResult
    }
    func stop() async {}
}

@MainActor
private func connected(_ service: PausedBackupService, secret: String?) async -> MessagesModel {
    let model = MessagesModel(account: { account }, connector: { _ in service }, recoverySecret: { _ in secret })
    await model.connect()
    return model
}

@MainActor @Test func startingANewBackupUsesThisPhonesSecretAndClearsThePause() async {
    let service = PausedBackupService()
    let model = await connected(service, secret: "device-secret")
    #expect(model.keys == .doesntOpen)
    #expect(await model.startNewBackup())
    #expect(model.keys == .backedUp)
    #expect(service.started == ["device-secret"])
}

@MainActor @Test func aFailedNewBackupSaysWhyAndKeepsThePause() async {
    let service = PausedBackupService()
    service.startResult = .failed("Messages couldn't start the new backup. Check your connection and try again.")
    let model = await connected(service, secret: "device-secret")
    #expect(await model.startNewBackup() == false)
    #expect(model.keys == .doesntOpen)
    #expect(model.backupProblem?.contains("try again") == true)
}

@MainActor @Test func withoutTheSecretNothingIsResetAndItAsksForTheRecoveryKey() async {
    let service = PausedBackupService()
    let model = await connected(service, secret: nil)
    // No secret: settleKeys reports what the service says, and Start new backup never reaches it.
    #expect(await model.startNewBackup() == false)
    #expect(service.started.isEmpty)
}
