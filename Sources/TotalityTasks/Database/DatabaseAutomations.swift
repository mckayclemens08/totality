import Foundation
import Observation
import TotalityCore

/// A rule on one database (step 6 mockup, Databases screens 14–16): when a row's select changes to a value,
/// draft a post for a group channel. It runs on this iPhone only, when this iPhone sees the change, and
/// every post waits for the person to approve it.
public struct DBAutomation: Codable, Equatable, Identifiable, Sendable {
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

    public static let maxTemplate = 1_000

    public init(id: UUID = UUID(), name: String, docID: UUID, property: UUID, value: String, channelRoom: String,
                channelName: String, template: String, enabled: Bool = true) {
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

    /// The post for a row: each `{Name}` becomes that property's value, people as @handles.
    public func draft(for row: DBRow, properties: [DBProperty]) -> String {
        var text = template
        for property in properties {
            var value = row.value(property) ?? ""
            if property.kind == .person, !value.isEmpty { value = "@" + value }
            if property.kind == .checkbox { value = value == "true" ? "Yes" : "No" }
            if property.kind == .date { value = DBDay.short(value) ?? value }
            text = text.replacingOccurrences(of: "{\(property.name)}", with: value)
        }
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
}

/// Finds rows whose watched value just changed to the rule's value, against what this iPhone saw last.
public enum DBAutomationTrigger {
    /// The rows that newly match. `seen` is the value each row had last time, by row ID; a row this
    /// iPhone has never seen before doesn't count, so opening an old database posts nothing.
    public static func fired(_ rule: DBAutomation, rows: [DBRow], seen: [String: String]?) -> [(row: DBRow, from: String)] {
        guard rule.enabled, let seen else { return [] }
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

/// Rules and their history, per account. They stay on this iPhone: a file with complete protection, left
/// out of backups, and deleted when the account signs out.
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
    }

    public private(set) var rules: [DBAutomation] = []
    public private(set) var runs: [DBAutomationRun] = []
    @ObservationIgnored private var seen: [String: [String: String]] = [:]
    @ObservationIgnored private var owner: String?
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var posting = Set<UUID>()

    public init(folder: URL = URL.applicationSupportDirectory.appending(path: "DatabaseAutomations", directoryHint: .isDirectory)) {
        self.folder = folder
    }

    public func open(owner: String) {
        guard self.owner != owner else { return }
        self.owner = owner
        let stored = (try? Data(contentsOf: file(owner))).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
        rules = stored.rules
        runs = stored.runs
        seen = stored.seen
    }

    public func close() {
        owner = nil
        rules = []
        runs = []
        seen = [:]
    }

    public func erase(owner: String) {
        if self.owner == owner { close() }
        try? FileManager.default.removeItem(at: file(owner))
    }

    public func rules(for docID: UUID) -> [DBAutomation] { rules.filter { $0.docID == docID } }
    public func runs(for rule: UUID) -> [DBAutomationRun] { runs.filter { $0.rule == rule } }

    public func save(_ rule: DBAutomation, rows: [DBRow]) {
        guard owner != nil else { return }
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule } else { rules.append(rule) }
        // Counting starts now: rows already at the value don't fire.
        seen[rule.id.uuidString] = DBAutomationTrigger.snapshot(rule, rows: rows)
        write()
    }

    public func remove(_ rule: DBAutomation) {
        rules.removeAll { $0.id == rule.id }
        runs.removeAll { $0.rule == rule.id }
        seen[rule.id.uuidString] = nil
        write()
    }

    /// Looks at the database as this iPhone sees it now, and drafts a post for each row that just changed
    /// to a rule's value. Nothing is posted here.
    public func observe(docID: UUID, rows: [DBRow], properties: [DBProperty], now: Date = Date()) {
        guard owner != nil else { return }
        var changed = false
        for rule in rules(for: docID) {
            let key = rule.id.uuidString
            for (row, from) in DBAutomationTrigger.fired(rule, rows: rows, seen: seen[key]) {
                let title = properties.first { $0.kind == .text }.flatMap { row.value($0) } ?? "A row"
                let name = properties.first { $0.id == rule.property }?.name ?? "Status"
                runs.insert(DBAutomationRun(
                    id: UUID(), rule: rule.id, row: row.id, rowTitle: title, date: now,
                    change: "\(title) changed \(name.lowercased()) from \(from.isEmpty ? "empty" : from) to \(rule.value).",
                    post: rule.draft(for: row, properties: properties), status: .waiting
                ), at: 0)
                changed = true
            }
            let next = DBAutomationTrigger.snapshot(rule, rows: rows)
            if seen[key] != next { seen[key] = next; changed = true }
        }
        if changed {
            runs = Array(runs.prefix(Self.historyLimit))
            write()
        }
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
            let data = try JSONEncoder().encode(Stored(rules: rules, runs: runs, seen: seen))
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
