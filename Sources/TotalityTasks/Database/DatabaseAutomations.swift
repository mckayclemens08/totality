import TotalityUI
import Foundation
import Observation
import TotalityCore
#if canImport(UIKit)
import UIKit
#endif

/// When a scheduled rule runs, in the person's own time zone: every day, or one day a week.
public struct DBSchedule: Codable, Equatable, Sendable {
    /// 1 for Sunday to 7 for Saturday, as `Calendar` counts them. Nil runs every day.
    public var weekday: Int?
    public var hour: Int
    public var minute: Int

    public init(weekday: Int? = 2, hour: Int = 8, minute: Int = 0) {
        self.weekday = weekday
        self.hour = hour
        self.minute = minute
    }

    private var components: DateComponents { DateComponents(hour: hour, minute: minute, weekday: weekday) }

    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime)
    }

    /// The latest time it should have run, up to and including `date`.
    public func latest(before date: Date, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: date.addingTimeInterval(1), matching: components, matchingPolicy: .nextTime, direction: .backward)
    }
}

/// A rule on one database: when a row's select changes to a value, or at a set time, draft a post for a
/// group channel; or a button that changes matching rows. Rule definitions sync sealed across devices;
/// every post waits for the person to approve it on the executing device.
public struct DBAutomation: Codable, Equatable, Identifiable, Sendable {
    public enum Trigger: String, Codable, CaseIterable, Sendable {
        case rowChange, schedule, button

        public var name: String {
            switch self {
            case .rowChange: "Row change"
            case .schedule: "Schedule"
            case .button: "Button"
            }
        }
    }

    public var id: UUID
    public var name: String
    public var docID: UUID
    /// The select property watched, and the value that sets it off.
    public var property: UUID
    public var value: String
    public var channelRoom: String
    public var channelName: String
    /// The post, with `{Property name}` filled in from the row.
    public var template: String
    public var enabled: Bool
    public var trigger: Trigger
    public var schedule: DBSchedule?
    /// A button changes rows whose property is `value` to this.
    public var changeTo: String?
    /// Last edit time for sealed sync (GAP-38).
    public var updatedAt: Date?
    /// Name of the device that created/runs this rule, preserved across sync (GAP-38).
    public var executionDevice: String?
    /// Stable per-install identifier of the owning execution device (GAP-38).
    public var executionDeviceID: String?

    /// Filled in with how many rows have each value of the watched property.
    public static let summaryToken = "{Summary}"
    public static let maxTemplate = 1_000

    public init(id: UUID = UUID(), name: String, docID: UUID, property: UUID, value: String, channelRoom: String,
                channelName: String, template: String, enabled: Bool = true, trigger: Trigger = .rowChange,
                schedule: DBSchedule? = nil, changeTo: String? = nil, updatedAt: Date? = nil,
                executionDevice: String? = nil, executionDeviceID: String? = nil) {
        self.trigger = trigger
        self.schedule = schedule
        self.changeTo = changeTo
        self.updatedAt = updatedAt
        self.executionDevice = executionDevice
        self.executionDeviceID = executionDeviceID
        self.id = id
        self.name = name
        self.docID = docID
        self.property = property
        self.value = value
        self.channelRoom = channelRoom
        self.channelName = channelName
        self.template = template
        self.enabled = enabled
    }

    /// Rules saved before schedules and buttons existed watch a row change.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        docID = try c.decode(UUID.self, forKey: .docID)
        property = try c.decode(UUID.self, forKey: .property)
        value = try c.decode(String.self, forKey: .value)
        channelRoom = try c.decode(String.self, forKey: .channelRoom)
        channelName = try c.decode(String.self, forKey: .channelName)
        template = try c.decode(String.self, forKey: .template)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        trigger = try c.decodeIfPresent(Trigger.self, forKey: .trigger) ?? .rowChange
        schedule = try c.decodeIfPresent(DBSchedule.self, forKey: .schedule)
        changeTo = try c.decodeIfPresent(String.self, forKey: .changeTo)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        executionDevice = try c.decodeIfPresent(String.self, forKey: .executionDevice)
        executionDeviceID = try c.decodeIfPresent(String.self, forKey: .executionDeviceID)
    }

    /// The post for a scheduled run: "4 To do · 2 Ready", in the order the property lists its choices.
    public func scheduledDraft(rows: [DBRow], properties: [DBProperty]) -> String {
        guard let watched = properties.first(where: { $0.id == property }) else { return "" }
        let counts = Dictionary(grouping: rows.compactMap { $0.value(watched) }, by: { $0 }).mapValues(\.count)
        let known = watched.options.filter { counts[$0] != nil }
        let other = counts.keys.filter { !watched.options.contains($0) }.sorted()
        let summary = (known + other).map { "\(counts[$0] ?? 0) \($0)" }.joined(separator: " · ")
        let text = template.replacingOccurrences(of: Self.summaryToken, with: summary.isEmpty ? "No rows" : summary)
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxTemplate))
    }

    /// The rows a button changes, already changed.
    public func buttonChanges(_ rows: [DBRow]) -> [DBRow] {
        guard trigger == .button, let changeTo, changeTo != value else { return [] }
        let key = property.uuidString
        return rows.filter { ($0.values[key] ?? "") == value }.map { row in
            var row = row
            row.values[key] = changeTo
            return row
        }
    }

    /// The post for a row: each `{Name}` becomes that property's value, people as @handles. One pass over
    /// the template, so a value that itself holds `{Other}` stays as typed.
    public func draft(for row: DBRow, properties: [DBProperty]) -> String {
        var values: [String: String] = [:]
        for property in properties where values[property.name] == nil {
            var value = row.value(property) ?? ""
            if property.kind == .person, !value.isEmpty { value = "@" + value }
            if property.kind == .checkbox { value = value == "true" ? "Yes" : "No" }
            if property.kind == .date { value = DBDay.short(value) ?? value }
            values[property.name] = value
        }
        var text = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            text += rest[..<open]
            let after = rest[rest.index(after: open)...]
            if let close = after.firstIndex(of: "}"), let value = values[String(after[..<close])] {
                text += value
                rest = after[after.index(after: close)...]
            } else {
                text += "{"
                rest = after
            }
        }
        text += rest
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxTemplate))
    }
}

/// One time a rule went off, and what happened.
public struct DBAutomationRun: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case waiting, posted, declined, failed }
    public var id: UUID
    public var rule: UUID
    public var row: UUID
    public var rowTitle: String
    public var date: Date
    /// "Press kit changed from In progress to Done."
    public var change: String
    public var post: String
    public var status: Status
    public var note: String?
    /// When a scheduled run was due, if this iPhone couldn't run it then.
    public var missed: Date?
}

/// Finds rows whose watched value just changed to the rule's value, against what this iPhone saw last.
public enum DBAutomationTrigger {
    /// The rows that newly match. `seen` is the value each row had last time, by row ID; a row this
    /// iPhone has never seen before doesn't count, so opening an old database posts nothing.
    public static func fired(_ rule: DBAutomation, rows: [DBRow], seen: [String: String]?) -> [(row: DBRow, from: String)] {
        guard rule.enabled, rule.trigger == .rowChange, let seen else { return [] }
        let key = rule.property.uuidString
        return rows.compactMap { row in
            let now = row.values[key] ?? ""
            guard now == rule.value, let before = seen[row.id.uuidString], before != now else { return nil }
            return (row, before)
        }
    }

    public static func snapshot(_ rule: DBAutomation, rows: [DBRow]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: rows.map { ($0.id.uuidString, $0.values[rule.property.uuidString] ?? "") })
    }
}

/// What the app lends the database for rules: the doc's group text channels, and posting after approval.
@MainActor
public final class DatabaseAutomationHooks {
    public static let shared = DatabaseAutomationHooks()
    /// Text channels of the group a database room belongs to: (room, name).
    public var channels: ((_ docRoom: String) -> [(room: String, name: String)])?
    /// Posts as the person. Throws when it didn't go.
    public var post: ((_ text: String, _ channelRoom: String) async throws -> Void)?
}

/// Rule definitions sync sealed across devices. Execution history, snapshots and schedule timestamps
/// stay on this iPhone: a file with complete protection, left out of backups, and deleted on sign-out.
@MainActor
@Observable
public final class DatabaseAutomations {
    public static let shared = DatabaseAutomations()
    static let historyLimit = 100

    struct Stored: Codable {
        var rules: [DBAutomation] = []
        var runs: [DBAutomationRun] = []
        /// Last values seen per rule, by row ID.
        var seen: [String: [String: String]] = [:]
        /// The last scheduled time dealt with, per rule. Missing from files saved before schedules existed.
        var handled: [String: Date]?
    }

    /// A scheduled run seen later than this was missed, and says so.
    static let missedAfter: TimeInterval = 5 * 60

    public private(set) var rules: [DBAutomation] = []
    public private(set) var runs: [DBAutomationRun] = []
    @ObservationIgnored private var seen: [String: [String: String]] = [:]
    @ObservationIgnored private var handled: [String: Date] = [:]
    @ObservationIgnored private var owner: String?
    /// The account whose file couldn't be read yet (the phone was locked); opening is tried again later.
    @ObservationIgnored private var waitingOwner: String?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var posting = Set<UUID>()
    /// Rules waiting out their Undo. Their history goes only when they do.
    @ObservationIgnored private(set) var held = HeldDeletions("tasks.rule")
    @ObservationIgnored public var rulesBook: DatabaseRulesBook?
    @ObservationIgnored private var pendingPush: Task<Void, Never>?
    @ObservationIgnored private var removedRules: [String: Date] = [:]
    @ObservationIgnored public var currentDeviceName: String = "this iPhone"
    @ObservationIgnored public var currentDeviceID: String

    private static let deviceIDKey = "database.automations.deviceID"

    private static let hardwareIDKey = "database.automations.hardwareID"

    /// A backup carries the saved ID to another iPhone, which would then run the same rules. `hardware`
    /// isn't carried, so a different one makes a new ID, and the rules stay with the old iPhone.
    static func stableDeviceID(defaults: UserDefaults, hardware: String?) -> String {
        let kept = defaults.string(forKey: hardwareIDKey)
        let same = hardware == nil || kept == nil || kept == hardware
        if let hardware { defaults.set(hardware, forKey: hardwareIDKey) }
        if same, let existing = defaults.string(forKey: deviceIDKey), !existing.isEmpty { return existing }
        let created = UUID().uuidString
        defaults.set(created, forKey: deviceIDKey)
        return created
    }

    private static func hardwareID() -> String? {
        #if os(iOS)
        UIDevice.current.identifierForVendor?.uuidString
        #else
        nil
        #endif
    }

    /// The iPhone a rule runs on, for one that isn't this one. Older rules saved "this iPhone" as the
    /// name, which only meant the iPhone that saved it.
    public func otherDeviceName(_ rule: DBAutomation) -> String {
        guard let name = rule.executionDevice, !name.isEmpty, name.lowercased() != "this iphone", name.lowercased() != "this device"
        else { return "another device" }
        return name
    }

    public init(
        folder: URL = URL.applicationSupportDirectory.appending(path: "DatabaseAutomations", directoryHint: .isDirectory),
        deviceID: String? = nil
    ) {
        self.folder = folder
        self.currentDeviceID = deviceID ?? Self.stableDeviceID(defaults: .standard, hardware: Self.hardwareID())
        use(held)
    }

    func use(_ deletions: HeldDeletions) {
        held = deletions
        held.delete = { [weak self] id in
            guard let self, owner != nil else { return false }
            if let rule = rules.first(where: { $0.id.uuidString == id }) { remove(rule) }
            return true
        }
    }

    public func removeWithUndo(_ rule: DBAutomation) {
        held.hold(rule.id.uuidString, said: "Deleted “\(rule.name)”")
    }

    public func open(owner: String) {
        guard self.owner != owner else { return }
        let url = file(owner)
        let stored: Stored
        if FileManager.default.fileExists(atPath: url.path) {
            // A file that's there but can't be read now (locked phone) is never replaced with an empty one.
            guard let data = try? Data(contentsOf: url) else {
                self.owner = nil
                waitingOwner = owner
                rules = []
                runs = []
                seen = [:]
                handled = [:]
                return
            }
            stored = (try? JSONDecoder().decode(Stored.self, from: data)) ?? Stored()
        } else {
            stored = Stored()
        }
        self.owner = owner
        waitingOwner = nil
        rules = stored.rules
        runs = stored.runs
        seen = stored.seen
        handled = stored.handled ?? [:]
        Task { await held.finishLeftOver() }
    }

    /// Opens the account whose file couldn't be read before, once it can be.
    private func retryOpen() {
        if owner == nil, let waitingOwner { open(owner: waitingOwner) }
    }

    public func close() {
        waitingOwner = nil
        owner = nil
        rulesBook = nil
        removedRules = [:]
        rules = []
        runs = []
        seen = [:]
        handled = [:]
    }

    /// Attaches the sealed sync book and merges/seeds existing untouched legacy rules before initial sync (GAP-38).
    public func attachRulesBook(_ book: DatabaseRulesBook, now: Date = Date()) async {
        rulesBook = book
        await migrateAndReloadFromSync(now: now)
    }

    /// Merges synced rule definitions from `rulesBook` into this device while keeping local runs & snapshots.
    /// Seeds untouched legacy rules into `rulesBook` if they aren't present there yet.
    public func reloadFromSync() async {
        await migrateAndReloadFromSync(now: Date())
    }

    public func flushSyncedRules() async {
        await pendingPush?.value
    }

    private func migrateAndReloadFromSync(now: Date) async {
        await pendingPush?.value
        guard let rulesBook, owner != nil else { return }
        // Stamp legacy rules that have no timestamp or owning device ID so they survive sync deterministically.
        var stampedAny = false
        for idx in rules.indices {
            if rules[idx].updatedAt == nil {
                rules[idx].updatedAt = now
                stampedAny = true
            }
            if rules[idx].executionDeviceID == nil {
                rules[idx].executionDeviceID = currentDeviceID
                if rules[idx].executionDevice == nil || rules[idx].executionDevice?.isEmpty == true {
                    rules[idx].executionDevice = currentDeviceName
                }
                stampedAny = true
            }
        }
        let localRecord = DatabaseRulesRecord(
            rules: Dictionary(uniqueKeysWithValues: rules.map { ($0.id.uuidString, $0) }),
            removed: removedRules
        )
        let remoteRecord = (try? await rulesBook.load()) ?? DatabaseRulesRecord()
        let merged = DatabaseRulesRecord.merged(localRecord, remoteRecord)
        removedRules = merged.removed
        rules = merged.rules.values.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
        if stampedAny || rules.count != localRecord.rules.count || merged != localRecord {
            write()
        }
        if merged != remoteRecord {
            _ = try? await rulesBook.save(merged)
        }
    }

    private func pushSyncedRules() {
        guard let rulesBook else { return }
        let record = DatabaseRulesRecord(
            rules: Dictionary(uniqueKeysWithValues: rules.map { ($0.id.uuidString, $0) }),
            removed: removedRules
        )
        let previous = pendingPush
        pendingPush = Task {
            await previous?.value
            _ = try? await rulesBook.save(record)
        }
    }

    public func erase(owner: String) {
        if self.owner == owner || waitingOwner == owner { close() }
        try? FileManager.default.removeItem(at: file(owner))
    }

    public func rules(for docID: UUID) -> [DBAutomation] {
        rules.filter { $0.docID == docID && !held.hides($0.id.uuidString) }
    }
    public func runs(for rule: UUID) -> [DBAutomationRun] { runs.filter { $0.rule == rule } }

    public func save(_ rule: DBAutomation, rows: [DBRow], now: Date = Date()) {
        retryOpen()
        guard owner != nil else { return }
        var rule = rule
        rule.updatedAt = now
        if rule.executionDeviceID == nil || rule.executionDeviceID?.isEmpty == true {
            rule.executionDeviceID = currentDeviceID
        }
        if rule.executionDevice == nil || rule.executionDevice?.isEmpty == true {
            rule.executionDevice = currentDeviceName
        }
        removedRules[rule.id.uuidString] = nil
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule } else { rules.append(rule) }
        // Counting starts now: rows already at the value don't fire.
        seen[rule.id.uuidString] = DBAutomationTrigger.snapshot(rule, rows: rows)
        handled[rule.id.uuidString] = now
        write()
        pushSyncedRules()
    }

    /// Turns a rule on or off, keeping what it has seen, so the next change still fires it.
    /// A scheduled rule turned back on starts from now, so time spent off never counts as missed.
    public func setEnabled(_ rule: DBAutomation, _ on: Bool, now: Date = Date()) {
        guard owner != nil, let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        rules[index].enabled = on
        rules[index].updatedAt = now
        if on { handled[rule.id.uuidString] = now }
        write()
        pushSyncedRules()
    }

    public func remove(_ rule: DBAutomation, now: Date = Date()) {
        rules.removeAll { $0.id == rule.id }
        runs.removeAll { $0.rule == rule.id }
        seen[rule.id.uuidString] = nil
        handled[rule.id.uuidString] = nil
        removedRules[rule.id.uuidString] = now
        write()
        pushSyncedRules()
    }

    /// True when this install evaluates automatic triggers for `rule`.
    public func runsOnThisDevice(_ rule: DBAutomation) -> Bool {
        if rule.trigger == .button { return true }
        guard let ownerDevice = rule.executionDeviceID, !ownerDevice.isEmpty else { return true }
        return ownerDevice == currentDeviceID
    }

    /// Transfers automatic rule ownership to this device and re-initializes trigger state so old rows don't replay.
    public func transferToThisDevice(_ rule: DBAutomation, rows: [DBRow], now: Date = Date()) {
        retryOpen()
        guard owner != nil, let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        rules[index].executionDeviceID = currentDeviceID
        rules[index].executionDevice = currentDeviceName
        rules[index].updatedAt = now
        let key = rule.id.uuidString
        seen[key] = DBAutomationTrigger.snapshot(rules[index], rows: rows)
        handled[key] = now
        write()
        pushSyncedRules()
    }

    /// Looks at the database as this iPhone sees it now, and drafts a post for each row that just changed
    /// to a rule's value. Nothing is posted here.
    public func observe(docID: UUID, rows: [DBRow], properties: [DBProperty], now: Date = Date()) {
        retryOpen()
        guard owner != nil else { return }
        var changed = false
        for rule in rules(for: docID) {
            // Only the owning execution device evaluates automatic triggers, preventing duplicate approval drafts.
            if rule.trigger != .button, let ownerDevice = rule.executionDeviceID, !ownerDevice.isEmpty, ownerDevice != currentDeviceID {
                continue
            }
            let key = rule.id.uuidString
            for (row, from) in DBAutomationTrigger.fired(rule, rows: rows, seen: seen[key]) {
                // The title property is the first text one, as `DBSchema.titleProperty` defines it.
                let titleProperty = properties.first { $0.kind == .text }
                let title = titleProperty.flatMap { row.value($0) }.flatMap { $0.isEmpty ? nil : $0 } ?? "A row"
                let name = properties.first { $0.id == rule.property }?.name ?? "Status"
                runs.insert(DBAutomationRun(
                    id: UUID(), rule: rule.id, row: row.id, rowTitle: title, date: now,
                    change: "\(title) changed \(name.lowercased()) from \(from.isEmpty ? "empty" : from) to \(rule.value).",
                    post: rule.draft(for: row, properties: properties), status: .waiting
                ), at: 0)
                changed = true
            }
            if schedule(rule, rows: rows, properties: properties, now: now) { changed = true }
            let next = DBAutomationTrigger.snapshot(rule, rows: rows)
            if seen[key] != next { seen[key] = next; changed = true }
        }
        if changed {
            // Posts still waiting for approval are never dropped; only finished runs are trimmed.
            var finished = 0
            runs = runs.filter { run in
                guard run.status != .waiting else { return true }
                finished += 1
                return finished <= Self.historyLimit
            }
            write()
        }
    }

    /// Drafts the post for a schedule's latest time, if it hasn't been dealt with yet. However many times were
    /// missed, only one run waits, and it shows the rows as they are now.
    private func schedule(_ rule: DBAutomation, rows: [DBRow], properties: [DBProperty], now: Date) -> Bool {
        guard rule.trigger == .schedule, let schedule = rule.schedule else { return false }
        let post = rule.scheduledDraft(rows: rows, properties: properties)
        let waiting = runs.firstIndex { $0.rule == rule.id && $0.status == .waiting }
        let key = rule.id.uuidString
        guard rule.enabled, let due = schedule.latest(before: now), due > handled[key] ?? now else {
            guard let waiting, runs[waiting].post != post, !posting.contains(runs[waiting].id) else { return false }
            runs[waiting].post = post
            return true
        }
        handled[key] = now
        // One being posted now stays until it's gone out; the new time waits beside it.
        if let waiting, !posting.contains(runs[waiting].id) { runs.remove(at: waiting) }
        runs.insert(DBAutomationRun(
            id: UUID(), rule: rule.id, row: rule.id, rowTitle: rule.name, date: now, change: "", post: post, status: .waiting,
            note: nil, missed: now.timeIntervalSince(due) > Self.missedAfter ? due : nil
        ), at: 0)
        return true
    }

    /// The next time any scheduled rule on this database runs.
    public func nextRun(for docID: UUID, after now: Date = Date()) -> Date? {
        rules(for: docID).filter { $0.enabled && $0.trigger == .schedule }.compactMap { $0.schedule?.next(after: now) }.min()
    }

    /// Scheduled runs waiting to be approved, whether they came on time or were missed.
    public func scheduledRuns(for docID: UUID) -> [DBAutomationRun] {
        let ids = Set(rules(for: docID).filter { $0.trigger == .schedule }.map(\.id))
        return runs.filter { ids.contains($0.rule) && $0.status == .waiting }
    }

    /// Posts a waiting draft, after the person approved it.
    public func approve(_ run: DBAutomationRun) async {
        guard let index = runs.firstIndex(where: { $0.id == run.id }), runs[index].status != .posted,
              !posting.contains(run.id), let rule = rules.first(where: { $0.id == run.rule }) else { return }
        posting.insert(run.id)
        defer { posting.remove(run.id) }
        do {
            guard let post = DatabaseAutomationHooks.shared.post else { throw SharedRoomError.notAllowed }
            try await post(run.post, rule.channelRoom)
            set(run.id, .posted, note: "Approved by you")
        } catch {
            set(run.id, .failed, note: "Couldn’t post. Nothing went to #\(rule.channelName).")
        }
    }

    public func decline(_ run: DBAutomationRun) { set(run.id, .declined, note: "Nothing posted") }

    /// A failed run goes back to waiting for approval.
    public func retry(_ run: DBAutomationRun) { set(run.id, .waiting, note: nil) }

    public func isPosting(_ run: DBAutomationRun) -> Bool { posting.contains(run.id) }

    private func set(_ id: UUID, _ status: DBAutomationRun.Status, note: String?) {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
        runs[index].status = status
        runs[index].note = note
        write()
    }

    private func file(_ owner: String) -> URL {
        let safe = owner.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "account"
        return folder.appending(path: "\(safe).json")
    }

    private func write() {
        guard let owner else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Stored(rules: rules, runs: runs, seen: seen, handled: handled))
            var url = file(owner)
            #if os(iOS)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: url, options: .atomic)
            #endif
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            // The rules still run this session; they'll save on the next change.
        }
    }
}
