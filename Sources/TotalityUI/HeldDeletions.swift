import Foundation
import Observation
import SwiftUI
import TotalityCore

/// Deletions waiting out their Undo. Nothing is deleted until the time is up, so Undo puts the thing back whole
/// and works offline. Only IDs are written to the device, under the account that asked: what was still waiting
/// when the app closed is deleted the next time it's open, and another account's are left alone.
@MainActor
@Observable
public final class HeldDeletions {
    private struct Held {
        let id: String
        let said: String
        let account: String
    }

    private var bar: [Held] = []
    public private(set) var until: Date?
    private var revision = 0
    @ObservationIgnored private let kind: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let account: () -> String?
    @ObservationIgnored private let wait: Duration?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var running: Set<String> = []
    /// Does the real deletion. False means it didn't happen: it stays hidden and is tried again.
    @ObservationIgnored public var delete: (@MainActor (String) async -> Bool)?

    public init(
        _ kind: String, defaults: UserDefaults = .standard, wait: Duration? = nil,
        account: @escaping () -> String? = { SharedContainer.signedInAccount }
    ) {
        self.kind = kind
        self.defaults = defaults
        self.wait = wait
        self.account = account
    }

    private var current: String { account() ?? "" }
    private func key(_ account: String) -> String { "held.\(kind).\(account)" }
    private func written(_ account: String) -> [String] { defaults.stringArray(forKey: key(account)) ?? [] }

    private func write(_ ids: [String], _ account: String) {
        if ids.isEmpty { defaults.removeObject(forKey: key(account)) } else { defaults.set(ids, forKey: key(account)) }
        revision += 1
    }

    /// Whether this one is on its way out, and so isn't shown.
    public func hides(_ id: String) -> Bool {
        _ = revision
        return written(current).contains(id)
    }

    /// What the Undo bar says, or nothing when there's nothing to take back.
    public var message: String? {
        let mine = bar.filter { $0.account == current }
        guard let last = mine.last else { return nil }
        return mine.count == 1 ? last.said : "Deleted \(mine.count) items"
    }

    /// Hides it at once. One that follows another while the bar is up joins it, so one Undo puts back all.
    public func hold(_ id: String, said: String) {
        let account = current
        bar.removeAll { $0.id == id }
        bar.append(Held(id: id, said: said, account: account))
        write(written(account).filter { $0 != id } + [id], account)
        let seconds = NoticeDuration.undo
        until = Date().addingTimeInterval(seconds)
        timer?.cancel()
        let wait = wait ?? .seconds(seconds)
        timer = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await self?.finish()
        }
    }

    /// Wanted again before it went, such as a trail saved a second time.
    public func release(_ id: String) {
        bar.removeAll { $0.id == id }
        write(written(current).filter { $0 != id }, current)
    }

    public func undo() {
        timer?.cancel()
        let account = current
        let back = Set(bar.filter { $0.account == account }.map(\.id))
        bar = []
        write(written(account).filter { !back.contains($0) }, account)
    }

    /// Deletes everything waiting for this account now: the time is up, or it was left when the app closed.
    public func finish() async {
        timer?.cancel()
        bar = []
        await run(written(current))
    }

    /// For each load: what's waiting with no bar over it.
    public func finishLeftOver() async {
        let shown = Set(bar.map(\.id))
        await run(written(current).filter { !shown.contains($0) })
    }

    private func run(_ ids: [String]) async {
        let account = current
        for id in ids where !running.contains(id) {
            // Signing out between two of them leaves the rest for that account's next visit.
            guard current == account, written(account).contains(id), let delete else { continue }
            running.insert(id)
            if await delete(id) { write(written(account).filter { $0 != id }, account) }
            running.remove(id)
        }
    }
}

/// The shared bar over a held deletion.
public struct HeldUndoBar: View {
    let held: HeldDeletions
    let onUndo: () -> Void

    public init(_ held: HeldDeletions, onUndo: @escaping () -> Void = {}) {
        self.held = held
        self.onUndo = onUndo
    }

    public var body: some View {
        if let message = held.message {
            UndoBar(message, until: held.until) {
                held.undo()
                onUndo()
            }
            .transition(.opacity)
        }
    }
}
