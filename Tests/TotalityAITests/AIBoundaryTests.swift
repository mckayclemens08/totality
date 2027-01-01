import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

@MainActor
private final class BoundaryBridge: AISourceBridge {
    var performed = 0
    func fetchItems(for module: ModuleID, limit: Int, access: AIReadAccess) async throws -> [AIContextItem] { [] }
    func fetchItem(_ selection: AIAskContext, access: AIReadAccess) async throws -> AIContextItem? { nil }
    func execute(_ action: AIProposedAction, editedBody: String?) async throws -> String {
        performed += 1
        return "Sent"
    }
}

private struct FixedEngine: AIInferenceEngine {
    let reply: AIEngineReply
    func answer(question: String, about: AIContextItem?, grantedRead: Set<ModuleID>, grantedPropose: Set<ModuleID>,
                context: [ModuleID: [AIContextItem]], now: Date) async throws -> AIEngineReply { reply }
}

private actor PlannedReminders: AIReminderScheduling {
    private(set) var last: [AIPlannedReminder] = []
    func replace(with reminders: [AIPlannedReminder]) async { last = reminders }
}

@MainActor
@Suite("What Ask must not keep or see")
struct AIBoundaryTests {
    private nonisolated static let now = Date(timeIntervalSince1970: 1_795_000_000)

    private func makeModel(_ proposal: AIProposedAction, store: AIMemoryStore, key: ContentRootKey,
                           bridge: BoundaryBridge, reminders: PlannedReminders) async -> AIModel {
        let model = AIModel(vault: AIVault(store: store, rootKey: key),
                            engine: FixedEngine(reply: AIEngineReply(answer: "Draft", proposal: proposal)),
                            modelStore: LocalOpenModelStore(directory: nil), bridge: bridge, reminders: reminders,
                            clock: { Self.now })
        await model.load()
        return model
    }

    @Test func turningEverythingOffEndsWhatWasScheduledAndWaiting() async throws {
        let store = AIMemoryStore(), key = try ContentRootKey.generate()
        let bridge = BoundaryBridge(), reminders = PlannedReminders()
        let model = await makeModel(AIScheduleTests.schedule, store: store, key: key, bridge: bridge, reminders: reminders)
        await model.setAccessMode(.messages, to: .act)
        await model.ask("Every Tuesday at 9am, ask me to send Jules the check-in")
        await model.approve(messageID: try #require(model.messages.last?.id))
        #expect(model.schedules.reviews.count == 1)
        #expect(await !reminders.last.isEmpty)
        await model.ask("Every Tuesday at 9am, ask me to send Jules the check-in")
        let waiting = try #require(model.messages.last { $0.proposal?.status == .pending }?.id)

        await model.turnEverythingOff()

        #expect(model.schedules == AISchedules())
        #expect(await reminders.last.isEmpty)
        await model.setAccessMode(.messages, to: .act)
        await model.approve(messageID: waiting)
        #expect(model.schedules.reviews.isEmpty)
        #expect(!model.messages.contains { $0.proposal?.status == .pending })
        let again = await makeModel(AIScheduleTests.schedule, store: store, key: key, bridge: bridge, reminders: reminders)
        #expect(again.schedules == AISchedules())
        #expect(!again.messages.contains { $0.proposal?.status == .pending })
    }

    @Test func aCancelThatCannotBeSavedKeepsTheItemListed() async throws {
        let store = AIMemoryStore()
        let model = await makeModel(AIScheduleTests.schedule, store: store, key: try .generate(),
                                    bridge: BoundaryBridge(), reminders: PlannedReminders())
        await model.setAccessMode(.messages, to: .act)
        await model.ask("Every Tuesday at 9am, ask me to send Jules the check-in")
        await model.approve(messageID: try #require(model.messages.last?.id))
        let id = try #require(model.schedules.reviews.first?.id)
        store.failWrites(endingIn: [AIVault.memorySuffix])
        await #expect(throws: (any Error).self) { try await model.cancelSchedule(id) }
        #expect(model.schedules.reviews.map(\.id) == [id])
    }

    @Test(arguments: ["My password is hunter2", "the passcode for the side gate is 4x9q", "pwd: tulip river",
                      "The wifi password is sunshine."])
    func aSpokenPasswordIsHidden(_ text: String) {
        let clean = AISecretRedactor.redact(text)
        #expect(clean.contains(AISecretRedactor.mask))
        for secret in ["hunter2", "4x9q", "tulip", "sunshine"] { #expect(!clean.contains(secret)) }
    }

    @Test(arguments: ["The password is wrong", "My password is on the fridge", "Is the passcode required?",
                      "Reset it if the password is not working"])
    func talkAboutAPasswordStays(_ text: String) {
        #expect(AISecretRedactor.redact(text) == text)
    }

    /// Ask may have read Apple Health, so its records stay on the phone: its store feeds only its own vault
    /// and the key change, and no sync names one of its files.
    @Test func noAskRecordIsInAnySyncSource() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../..").standardizedFileURL
        var uses: [String] = []
        for folder in ["App/Totality", "Sources"] {
            let files = try #require(FileManager.default.enumerator(at: root.appendingPathComponent(folder),
                                                                    includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let outsideAsk = !file.path.contains("/Sources/TotalityAI/")
                for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                    let line = line.trimmingCharacters(in: .whitespaces)
                    if line.contains("stores.ai") || (outsideAsk && line.contains("AIVault")) { uses.append(line) }
                    if outsideAsk {
                        #expect(![".aigrants", ".aiactivity", ".aimemory", ".aigrantchange"].contains { line.contains($0) },
                                "\(file.lastPathComponent)")
                    }
                }
            }
        }
        #expect(uses.sorted() == [
            "SealedArea(store: stores.ai, purposes: AIVault.sealedPurposes),",
            "let aiVault = AIVault(store: stores.ai, rootKey: rootKey)",
        ])
    }
}
