import Foundation

/// An answer's words as they're written. Only what nothing later can change is let through: no stop mark,
/// nothing the secret redaction would hide and no narration the cleaner would drop is shown and taken back.
enum AskStream {
    /// Takes safe text, always the whole answer so far.
    @TaskLocal static var listener: (@Sendable (String) -> Void)?
    /// Takes the model's own text so far. Set only around the answer a person reads.
    @TaskLocal static var raw: (@Sendable (String) -> Void)?

    /// Set while an answer is being started before Send: it's held, never shown.
    @TaskLocal static var headStart = false

    /// Kept back behind the last shown sentence: a code word this far on can still hide a number before it.
    static let lookahead = 48

    /// The whole sentences and lines at the start of `text` that stay as they are however it goes on.
    static func safe(_ text: String) -> String {
        var text = Substring(text).drop(while: \.isWhitespace)
        for mark in ["<|", "</"] {
            if let range = text.range(of: mark) { text = text[..<range.lowerBound] }
        }
        let shown = Array(AISecretRedactor.redact(String(text)))
        var end = 0
        var lineStart = 0
        for index in shown.indices where shown.count - index >= lookahead {
            if index == lineStart, AIAnswerCleaner.mayNarrate(String(shown[index...].prefix(40))) { break }
            if shown[index] == "\n" {
                end = index
                lineStart = index + 1
            } else if shown[index] == " ", index > 0, ".!?".contains(shown[index - 1]) {
                end = index
            }
        }
        return String(shown[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// One answer started before Send, held in memory only and handed out only for exactly the same prompt, so
/// any change of words, sources or attachment misses it. It's never saved or logged.
final class AskDraft: @unchecked Sendable {
    struct Key: Equatable, Sendable {
        let file: String
        let system: String
        let user: String
    }

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var latest = ""
        private var listener: (@Sendable (String) -> Void)?
        var task: Task<String, Error>?

        func write(_ text: String) {
            lock.withLock {
                latest = text
                listener?(text)
            }
        }

        func listen(_ listener: (@Sendable (String) -> Void)?) {
            lock.withLock {
                self.listener = listener
                if !latest.isEmpty { listener?(latest) }
            }
        }
    }

    private let lock = NSLock()
    private var kept: (key: Key, running: Running)?

    func start(_ key: Key, generate: @escaping @Sendable () async throws -> String) {
        let running = Running()
        running.task = Task {
            try await AskStream.$raw.withValue({ running.write($0) }) { try await generate() }
        }
        lock.withLock {
            kept?.running.task?.cancel()
            kept = (key, running)
        }
    }

    func drop() {
        lock.withLock {
            kept?.running.task?.cancel()
            kept = nil
        }
    }

    /// The finished words if they were started for this very prompt, else nil and whatever was held is gone.
    func take(_ key: Key, listener: (@Sendable (String) -> Void)?) async -> String? {
        let taken: Running? = lock.withLock {
            defer { kept = nil }
            if kept?.key == key { return kept?.running }
            kept?.running.task?.cancel()
            return nil
        }
        guard let taken, let task = taken.task else { return nil }
        taken.listen(listener)
        return await withTaskCancellationHandler { try? await task.value } onCancel: { task.cancel() }
    }

    /// Waits for what's held to finish, for tests.
    func settle() async {
        _ = try? await lock.withLock { kept?.running.task }?.value
    }
}
