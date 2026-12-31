import Foundation
import os

/// How the phone is doing. Short on memory, hot or in Low Power Mode, Ask gets nothing ready ahead of time.
struct AskPhone: Sendable {
    var lowPower = false
    var hot = false
    /// What the app may still take, or nil where the system doesn't say.
    var freeBytes: Int?

    static func current() -> AskPhone {
        let process = ProcessInfo.processInfo
        var phone = AskPhone(lowPower: process.isLowPowerModeEnabled,
                             hot: process.thermalState == .serious || process.thermalState == .critical)
        #if os(iOS)
        phone.freeBytes = os_proc_available_memory()
        #endif
        return phone
    }

    /// How many contexts may stay ready: one for plans and one for answers, one of them if memory is short.
    var contextsToKeep: Int {
        if lowPower || hot { return 0 }
        guard let freeBytes else { return 2 }
        return freeBytes > 1_200_000_000 ? 2 : freeBytes > 500_000_000 ? 1 : 0
    }

    func mayLoadEarly(modelBytes: Int) -> Bool {
        !lowPower && !hot && freeBytes.map { $0 > modelBytes + 600_000_000 } != false
    }
}

/// One load at a time: whoever asks while it runs waits for the same one, and a drop throws it away.
actor LoadOnce<Key: Equatable & Sendable, Value: Sendable> {
    private var kept: (key: Key, value: Value)?
    private var pending: (key: Key, task: Task<Value, Error>)?
    private var generation = 0

    func value(for key: Key, load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        if let kept, kept.key == key { return kept.value }
        if pending?.key != key {
            drop()
            pending = (key, Task { try await load() })
        }
        guard let task = pending?.task else { throw CancellationError() }
        let started = generation
        do {
            let value = try await task.value
            guard started == generation else { throw CancellationError() }
            kept = (key, value)
            pending = nil
            return value
        } catch {
            if started == generation { pending = nil }
            throw error
        }
    }

    func drop() {
        generation += 1
        kept = nil
        pending = nil
    }
}

/// Contexts kept with only the standing instructions decoded, one for plans and one for answers. Only the
/// inference queue takes and puts them; forgetting is safe from anywhere and also covers the one in use.
final class KeptContexts<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(plan: Bool, value: Value)] = []
    private var current = 0

    var epoch: Int { lock.withLock { current } }

    /// Nothing from before this may be put back.
    func invalidate() { lock.withLock { current += 1 } }
    func removeAll() { lock.withLock { kept = [] } }

    func take(plan: Bool) -> Value? {
        lock.withLock {
            guard let index = kept.firstIndex(where: { $0.plan == plan }) else { return nil }
            return kept.remove(at: index).value
        }
    }

    func put(_ value: Value, plan: Bool, since epoch: Int, limit: Int) {
        lock.withLock {
            guard epoch == current, limit > 0 else { return }
            kept.removeAll { $0.plan == plan }
            kept.append((plan, value))
            kept.removeFirst(max(0, kept.count - limit))
        }
    }

    func trim(to limit: Int) { lock.withLock { kept.removeFirst(max(0, kept.count - max(0, limit))) } }
}

/// What goes into a context for one prompt. A context that's kept holds `standing`, the start of the prompt
/// that is the same whatever is asked, and is cut back to exactly that afterwards.
enum AskPromptFeed {
    /// The tokens `prompt` shares with the instructions asked of nothing, always leaving one to decode.
    static func standing<Token: Equatable>(prompt: [Token], envelope: [Token]) -> [Token] {
        let shared = zip(prompt, envelope).prefix { $0 == $1 }.count
        return Array(prompt.prefix(min(shared, max(0, prompt.count - 1))))
    }

    /// Returns how many tokens were already there, or nil when the context can't be cut and must be dropped.
    static func feed<Token: Equatable>(prompt: [Token], standing: [Token], kept: [Token],
                                       cut: (Int) -> Bool, decode: ([Token]) throws -> Void) rethrows -> Int? {
        let reused = zip(kept, standing).prefix { $0 == $1 }.count
        if reused < kept.count, !cut(reused) { return nil }
        if reused < standing.count { try decode(Array(standing[reused...])) }
        try decode(Array(prompt[standing.count...]))
        return reused
    }
}
