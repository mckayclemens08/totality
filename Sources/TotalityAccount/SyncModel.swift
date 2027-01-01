import Foundation
import Observation
import TotalityCore

/// When sync runs and how it went. Only one runs at a time, and a key move waits for it to stop,
/// because sync reads and writes the same sealed files.
@MainActor
@Observable
public final class SyncModel {
    public enum Status: Equatable {
        case idle
        case syncing
        case failed
    }

    /// Supabase's free plan.
    public static let storageLimit = 1_073_741_824
    private static let warningShare = 0.8

    private static let lastSuccessKey = "sync.lastSuccess"
    private static let lastRunKey = "sync.lastRun"

    public private(set) var status = Status.idle
    public private(set) var lastSynced: Date?
    /// When a sync last finished at all, even with some items stuck.
    public private(set) var lastRun: Date?
    public private(set) var lastReport: SyncReport?
    /// True once this device can sync at all, which is when its status is worth showing.
    public private(set) var isAvailable = false

    /// How far the run in progress has got, from 0 to 1.
    public private(set) var progress = 0.0
    public func made(progress: Double) { self.progress = progress }

    /// The app supplies this once content is open. It's told whether a large removal has been agreed,
    /// and it returns nil when this device can't sync yet.
    public var run: (@MainActor (_ allowLargeRemoval: Bool) async throws -> SyncReport?)?
    /// Called when a sync changed something here, so screens can reload.
    public var onChanged: (@MainActor () async -> Void)?
    /// Called after every run, so screens can say what's now true.
    public var onFinished: (@MainActor () -> Void)?

    private var current: Task<Void, Never>?
    private var isPaused = false
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        lastSynced = defaults.object(forKey: Self.lastSuccessKey) as? Date
        lastRun = defaults.object(forKey: Self.lastRunKey) as? Date
    }

    var storage: StorageModel?

    var unresolvedCount: Int {
        guard let lastReport else { return 0 }
        return lastReport.failed + lastReport.rejected + lastReport.heldRemovals
    }

    public var isNearlyFull: Bool {
        if let storage {
            guard let quota = storage.combinedQuota else { return false }
            return quota.level != .fine
        }
        guard let lastReport else { return false }
        return Double(lastReport.byteCount) >= Double(Self.storageLimit) * Self.warningShare
    }

    /// True only when a sync has really finished cleanly, so a label can claim the content is safe.
    public var isProtected: Bool {
        guard isAvailable, lastSynced != nil, status != .failed else { return false }
        return (lastReport?.failed ?? 0) == 0 && (lastReport?.rejected ?? 0) == 0
    }

    /// Which kind of item didn't sync, and why, for the Sync screen. Only the item's type and the error's
    /// type and code, never its content (owner, 2026-12-05: "1 item won't sync").
    public var failureDetails: [String] {
        guard let lastReport, lastReport.failed > 0 else { return [] }
        return lastReport.failures.map(Self.describe)
    }

    nonisolated static func describe(_ failure: String) -> String {
        let parts = failure.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let kinds = Set((parts.first ?? "").split(separator: "/").map(String.init))
        let reason = parts.count > 1 ? parts[1] : ""
        let area: String
        if !kinds.isDisjoint(with: ["file", "doc", "note", "reader_places"]) { area = "A Reader item" }
        else if !kinds.isDisjoint(with: ["doc_version", "doc_versions"]) { area = "A doc’s version history" }
        else if kinds.contains("reader_drive") { area = "Your Drive folders" }
        else if !kinds.isDisjoint(with: ["mail_marks", "mail_settings", "mail_keys", "mail_draft", "mail_outside"]) { area = "A Mail item" }
        else if !kinds.isDisjoint(with: ["task", "task_list"]) { area = "A task" }
        else if kinds.contains("db_rules") { area = "Your database rules" }
        else if kinds.contains("event") { area = "A calendar event" }
        else if kinds.contains("calendar_alerts") { area = "Your Google event alerts" }
        else if kinds.contains("bookmark") { area = "A bookmark" }
        else if !kinds.isDisjoint(with: ["music_catalog", "audio"]) { area = "Your music library" }
        else if kinds.contains("contact") { area = "A contact" }
        else if kinds.contains("call_log") { area = "Your call history" }
        else if !kinds.isDisjoint(with: ["clock_items", "clock_alarms"]) { area = "Your clocks and alarms" }
        else if kinds.contains("weather_places") { area = "Your weather places" }
        else if !kinds.isDisjoint(with: ["hike", "hike_trail", "hike_groups", "hike_template"]) { area = "Your hikes and trails" }
        else if kinds.contains("news_library") { area = "Your News choices and saved stories" }
        else if kinds.contains("home_layout") { area = "Your Home layout" }
        else { area = "An item" }
        let why: String
        if reason.contains("changedOnServer") || reason.contains("changedLocally") { why = "it changed while syncing, and the next sync sorts it out" }
        else if reason.contains("NSURLErrorDomain") { why = "the server couldn’t be reached" }
        else if reason.contains("AccountError") { why = "the server turned it down" }
        else { why = "something went wrong" }
        return "\(area) didn’t sync: \(why). (\(reason))"
    }

    public var heldRemovals: Int {
        lastReport?.heldRemovals ?? 0
    }

    /// A plain statement for the settings screen, or nil if there's nothing to say yet.
    public var summary: String? {
        guard isAvailable else { return nil }
        if status == .syncing { return "Syncing." }
        var text = lastSynced.map { "Last synced \($0.ago())." } ?? "This device hasn't finished a sync yet."
        if status == .failed, (lastReport?.failed ?? 0) == 0 {
            text += " The last sync didn't finish. Your content is safe here, and it will try again."
        }
        if let lastReport {
            if lastReport.failed > 0 {
                if let lastRun, lastRun != lastSynced {
                    text += " Last tried \(lastRun.ago())."
                }
                let items = lastReport.failed == 1 ? "1 item" : "\(lastReport.failed) items"
                text += " \(items) didn't sync. They're safe here and will be tried again."
            }
            if lastReport.rejected > 0 {
                text += " \(lastReport.rejected) items couldn't be opened, so they were left as they are."
            }
            if lastReport.heldRemovals > 0 {
                text += " \(lastReport.heldRemovals) items were deleted somewhere else. They stay here until you agree."
            }
        }
        if isNearlyFull { text += " Your storage is at least 80% full." }
        return text
    }

    public func syncNow() async {
        await perform(allowLargeRemoval: false)
    }

    /// The person agreed that the items deleted elsewhere should go here too.
    public func applyHeldRemovals() async {
        await perform(allowLargeRemoval: true)
    }

    private func perform(allowLargeRemoval: Bool) async {
        if let current {
            await current.value
            return
        }
        guard !isPaused, let run else { return }
        status = .syncing
        progress = 0
        let task = Task { @MainActor in
            do {
                guard let report = try await run(allowLargeRemoval) else {
                    isAvailable = false
                    status = .idle
                    return
                }
                isAvailable = true
                lastReport = report
                let ran = Date()
                lastRun = ran
                defaults.set(ran, forKey: Self.lastRunKey)
                status = report.failed > 0 ? .failed : .idle
                if report.failed == 0, report.rejected == 0 {
                    let now = Date()
                    lastSynced = now
                    defaults.set(now, forKey: Self.lastSuccessKey)
                }
                if report.changedThisDevice { await onChanged?() }
            } catch {
                isAvailable = true
                status = .failed
            }
        }
        current = task
        await task.value
        current = nil
        onFinished?()
    }

    /// Cuts a run short, because signing out shouldn't wait for a whole library to sync.
    public func stopForSignOut() async {
        isPaused = true
        current?.cancel()
        await current?.value
    }

    /// Nothing here describes the next person to sign in.
    public func forget() {
        isAvailable = false
        status = .idle
        lastSynced = nil
        lastReport = nil
        defaults.removeObject(forKey: Self.lastSuccessKey)
        onFinished?()
    }

    /// Stops new runs and waits for one in progress, so a key move has the files to itself.
    public func pause() async {
        isPaused = true
        await current?.value
    }

    public func resume() {
        isPaused = false
    }
}
