import CryptoKit
import Foundation
import WebKit

/// Ads and trackers, stopped by WebKit's own rule lists. A list ships with the app, and once a week a newer
/// one is asked for from our server. A new list takes over only once it's been checked and WebKit has
/// compiled it, so a broken one never costs the protection that was there.
@MainActor
public final class WebBlocker {
    /// The list's bytes and the day it was made. The request carries nothing about the person.
    public typealias Fetch = @Sendable () async throws -> (list: Data, made: Date?)

    public private(set) var rules: WKContentRuleList?
    /// The day the list in use was made.
    public private(set) var listDate: Date?

    /// The day the list in the app was made.
    static let bundledDate = Date(timeIntervalSince1970: 1_793_491_200) // 2026-11-01
    static let week: TimeInterval = 7 * 24 * 3_600
    /// Only identifiers that start like this are ever removed.
    private static let owned = "blocklist-"

    private let store: WKContentRuleListStore
    private let directory: URL?
    private let fetch: Fetch?
    private let fewest: Int
    private let now: @Sendable () -> Date
    private var isRefreshing = false
    /// Lists WebKit was asked to compile, as against ones it had kept from before.
    private(set) var compileCount = 0

    public init(
        store: WKContentRuleListStore = .default(), directory: URL? = nil, fetch: Fetch? = nil,
        fewest: Int = 50_000, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.directory = directory
        self.fetch = fetch
        self.fewest = fewest
        self.now = now
    }

    private var listFile: URL? { directory?.appendingPathComponent("list.json") }
    private var dateFile: URL? { directory?.appendingPathComponent("made") }
    private var checkedFile: URL? { directory?.appendingPathComponent("checked") }

    public func prepare() async {
        guard rules == nil else { return }
        // A downloaded list first. One that no longer compiles falls back to the app's own.
        if let listFile, let list = await Task.detached(operation: { Self.read(listFile) }).value {
            await prepare(encoded: list.encoded, identifier: list.identifier)
            if rules != nil {
                listDate = Self.date(in: dateFile)
                return
            }
        }
        guard let file = Bundle.module.url(forResource: "blocklist", withExtension: "json"),
              let list = await Task.detached(operation: { Self.read(file) }).value
        else { return }
        await prepare(encoded: list.encoded, identifier: list.identifier)
        if rules != nil { listDate = Self.bundledDate }
    }

    /// The identifier carries the list's hash, so each list is compiled once.
    func prepare(encoded: String, identifier: String) async {
        guard let list = await compiled(encoded: encoded, identifier: identifier) else { return }
        rules = list
        await retire(allBut: identifier)
    }

    /// Asks for a newer list when the last answer is a week old. Says whether a new list took over.
    @discardableResult
    public func refresh() async -> Bool {
        guard let fetch, let directory, let listFile, let dateFile, let checkedFile, !isRefreshing else { return false }
        if let checked = Self.date(in: checkedFile), now().timeIntervalSince(checked) < Self.week,
           checked <= now() { return false }
        isRefreshing = true
        defer { isRefreshing = false }
        guard let answer = try? await fetch() else { return false }
        let fewest = fewest
        let data = answer.list
        guard let identifier = await Task.detached(operation: { Self.checked(data, fewest: fewest) }).value else { return false }
        let unchanged = identifier == rules?.identifier
        var new: WKContentRuleList?
        if !unchanged {
            let text = await Task.detached(operation: { String(decoding: data, as: UTF8.self) }).value
            guard let list = await compiled(encoded: text, identifier: identifier) else { return false }
            new = list
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let new {
                let made = answer.made ?? now()
                try data.write(to: listFile, options: .atomic)
                try Data("\(made.timeIntervalSince1970)".utf8).write(to: dateFile, options: .atomic)
                rules = new
                listDate = made
                await retire(allBut: identifier)
            }
            try Data("\(now().timeIntervalSince1970)".utf8).write(to: checkedFile, options: .atomic)
        } catch {
            return new != nil && rules === new
        }
        return new != nil
    }

    private func compiled(encoded: String, identifier: String) async -> WKContentRuleList? {
        let found = await withCheckedContinuation { (done: CheckedContinuation<WKContentRuleList?, Never>) in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in done.resume(returning: list) }
        }
        if let found { return found }
        compileCount += 1
        return await withCheckedContinuation { (done: CheckedContinuation<WKContentRuleList?, Never>) in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: encoded) { list, _ in
                done.resume(returning: list)
            }
        }
    }

    private func retire(allBut identifier: String) async {
        let all = await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
            store.getAvailableContentRuleListIdentifiers { done.resume(returning: $0 ?? []) }
        }
        for old in all where old != identifier && old.hasPrefix(Self.owned) {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                store.removeContentRuleList(forIdentifier: old) { _ in done.resume() }
            }
        }
    }

    /// A list is only whole-site block rules, and about as many as expected. Anything else, like an error
    /// page or a rule that lets a tracker back in, is turned away.
    nonisolated static func checked(_ data: Data, fewest: Int) -> String? {
        guard let rules = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              rules.count >= fewest, rules.count < 150_000 else { return nil }
        let start = "^[^:]+://+([^:/]+\\.)?"
        let end = "[:/]"
        for rule in rules {
            guard rule.count == 2, rule["action"] as? [String: String] == ["type": "block"],
                  let trigger = rule["trigger"] as? [String: Any], trigger.count == 1,
                  let filter = trigger["url-filter"] as? String,
                  filter.hasPrefix(start), filter.hasSuffix(end), filter.count > start.count + end.count,
                  filter.dropFirst(start.count).dropLast(end.count).allSatisfy({ $0.isLetter || $0.isNumber || "\\.-".contains($0) })
            else { return nil }
        }
        return identifier(for: data)
    }

    private nonisolated static func identifier(for data: Data) -> String {
        "blocklist-" + SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func read(_ file: URL) -> (encoded: String, identifier: String)? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (String(decoding: data, as: UTF8.self), identifier(for: data))
    }

    private static func date(in file: URL?) -> Date? {
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8), let seconds = TimeInterval(text) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Our server's weekly list. Until it's deployed this fails, and the app's own list stays.
    public static let server: Fetch = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: WebSearchClient.server.appending(path: "web/blocklist"))
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw URLError(.badServerResponse) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return (data, response.value(forHTTPHeaderField: "Last-Modified").flatMap(format.date(from:)))
    }
}

/// How blocking names a site: the host, without the `www.` most sites answer on too.
enum WebSite {
    static func key(_ url: URL?) -> String? {
        guard let host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
