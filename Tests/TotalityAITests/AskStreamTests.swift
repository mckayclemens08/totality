import CryptoKit
import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

@Suite("Ask streams")
struct AskStreamTests {
    private static let filler = " That is everything I found in what you let me read, and nothing more than that."
    /// Looks like a payment key without being written as one here.
    private static let madeUpKey: String = ["sk", "live", String(repeating: "aB3", count: 10)].joined(separator: "_")
    static let tricky = [
        "Your lease ends in May. The key is K7QF-9M2X-PL4T-8RWD-33AB and it opens nothing else." + filler,
        "It is on the fridge. Password: correct horse. Battery staple too." + filler,
        "The number is 482913. That is your sign-in code, so keep it." + filler,
        "It's 4821 today. Use that as the verification code." + filler,
        "Done. The token is \(madeUpKey) for now." + filler,
        "Here you go. My password is hunter2. Nothing else changed." + filler,
        "You have two tasks. Call Sam and pack.<|im_end|>" + filler,
        "Buy milk. Then call. </s>" + filler,
        "Two things are due.\nThe user is asking about rent. Rent is due Friday." + filler,
        "The secret\n- is in the sauce. Stir it well.\n- Serve warm." + filler,
    ]

    /// Cut anywhere, what's shown is the start of what the unstreamed answer would be.
    @Test(arguments: tricky) func nothingShownIsTakenBack(_ full: String) {
        var raw = full
        for marker in ["<|im_end|>", "</s>"] {
            if let range = raw.range(of: marker) { raw = String(raw[..<range.lowerBound]) }
        }
        let final = AISecretRedactor.redact(AIAnswerCleaner.clean(raw))
        var shown = ""
        for length in 0...full.count {
            let next = AskStream.safe(String(full.prefix(length)))
            #expect(final.hasPrefix(next), "\(length): \(next)")
            if next.count > shown.count { shown = next }
            #expect(final.hasPrefix(shown))
        }
    }

    @Test func wholeSentencesComeThroughAsTheyGo() {
        let text = "Rent is due Friday. " + String(repeating: "Then more words follow here. ", count: 4)
        #expect(AskStream.safe(String(text.prefix(75))).hasPrefix("Rent is due Friday."))
        #expect(AskStream.safe(text).hasSuffix("here."))
        #expect(AskStream.safe("Rent is due Friday.").isEmpty)
    }
}

/// Holds the model mid-answer until a test lets it go.
final class AskGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var said: [String] = []
    private var total = 0
    var open: Bool { lock.withLock { isOpen } }
    var prompts: [String] { lock.withLock { said } }
    var calls: Int { lock.withLock { total } }
    func release() { lock.withLock { isOpen = true } }
    func add(_ prompt: String) { lock.withLock { said.append(prompt); total += 1 } }
}

@MainActor
func askModel(_ gate: AskGate, answer: String, store: AIMemoryStore = AIMemoryStore(), key: ContentRootKey,
              bridge: (any AISourceBridge)? = nil, folder: URL,
              clock: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_900_000_000) }) async throws -> AIModel {
    let weights = Data("GGUF model test".utf8)
    let hash = SHA256.hash(data: weights).map { String(format: "%02x", $0) }.joined()
    let files = LocalOpenModelStore(directory: folder, requirements: [
        .qwen1_5B: GGUFVerification(byteCount: Int64(weights.count), sha256: hash),
    ]) { _, destination, _ in try weights.write(to: destination) }
    _ = try await files.prepareLocalEngine()
    let engine = LocalOpenModelEngine(modelStore: files, generate: { _, system, user, _ in
        gate.add(system + "\n" + user)
        AskStream.raw?(String(answer.prefix(answer.count / 2 + 30)))
        while !gate.open { try await Task.sleep(for: .milliseconds(5)) }
        AskStream.raw?(answer)
        return answer
    })
    let model = AIModel(vault: AIVault(store: store, rootKey: key), engine: engine, modelStore: files,
                        bridge: bridge, clock: clock)
    await model.load()
    return model
}

@Suite("Ask streams into the chat")
@MainActor
struct AskStreamModelTests {
    private let answer = "Water boils at a hundred degrees. It freezes at zero, as you would expect of water. "
        + "Salt lowers the freezing point, which is why roads get salted in winter."

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ask-stream-\(UUID().uuidString)")
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<600 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    @Test func wordsShowThenTheSameAnswerTakesTheirPlace() async throws {
        let gate = AskGate(), folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await askModel(gate, answer: answer, key: try .generate(), folder: folder)
        let asking = Task { await model.ask("Tell me about water") }
        try await wait { model.partial != nil }
        let shown = try #require(model.partial)
        #expect(answer.hasPrefix(shown.text))
        gate.release()
        await asking.value
        #expect(model.partial == nil)
        #expect(model.messages.last?.id == shown.id)
        #expect(model.messages.last?.text == answer)
    }

    @Test func stopKeepsWhatWasShownAndSaysSo() async throws {
        let gate = AskGate(), folder = folder(), store = AIMemoryStore(), key = try ContentRootKey.generate()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await askModel(gate, answer: answer, store: store, key: key, folder: folder)
        let asking = Task { await model.ask("Tell me about water") }
        try await wait { model.partial != nil }
        let shown = try #require(model.partial).text
        model.stopThinking()
        #expect(model.partial == nil)
        #expect(model.phase == .ready)
        #expect(model.messages.last?.text == shown + "\n\nStopped here.")
        await asking.value
        #expect(model.messages.count == 2)
    }

    @Test func signingOutMidAnswerKeepsNothing() async throws {
        let gate = AskGate(), folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await askModel(gate, answer: answer, key: try .generate(), folder: folder)
        let asking = Task { await model.ask("Tell me about water") }
        try await wait { model.partial != nil }
        await model.close()
        await asking.value
        #expect(model.partial == nil)
        #expect(model.messages.isEmpty)
    }
}
