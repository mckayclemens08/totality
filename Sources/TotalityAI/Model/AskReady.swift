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
