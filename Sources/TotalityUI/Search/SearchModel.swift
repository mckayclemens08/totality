import Foundation
import Observation
import TotalityCore

/// What the search screen shows. Kept in memory for the signed-in session so returning from a hit
/// restores your words, results, and scroll place (Stage 3 carry). Nothing is written to disk.
@MainActor
@Observable
public final class SearchModel {
    public enum Phase: Sendable, Equatable {
        case waiting, searching, finished
    }

    public var query = "" {
        didSet {
            if query != oldValue, !suppressAutoSearch { start() }
        }
    }
    @ObservationIgnored private var suppressAutoSearch = false
    public private(set) var phase = Phase.waiting
    /// Stay on screen during the next search, so results don't blink away between keystrokes.
    public private(set) var results = SearchResults()
    /// The last result row scrolled to or opened, so returning to Search keeps its place.
    public var lastScrollID: String?

    private let search: UniversalSearch
    private let pause: Duration
    @ObservationIgnored private var running: Task<Void, Never>?

    public init(search: UniversalSearch, pause: Duration = .milliseconds(200)) {
        self.search = search
        self.pause = pause
    }

    public var terms: [String] { SearchText.terms(in: query) }

    /// Ignore transient nil positions during sheet dismissal and rows from
    /// the previous query while its replacement is still loading.
    func rememberPosition(_ id: String?, for words: String) {
        guard words == query, phase == .finished, let id,
              results.groups.contains(where: { group in group.hits.contains { $0.id == id } })
        else { return }
        lastScrollID = id
    }

    public func reset() {
        running?.cancel()
        running = nil
        query = ""
        results = SearchResults()
        phase = .waiting
        lastScrollID = nil
    }

    #if DEBUG
    /// Populates the approved mockup's restored search state in memory only, with no network or disk writes.
    public func applyDebugSample() {
        running?.cancel()
        running = nil
        suppressAutoSearch = true
        query = "permit"
        suppressAutoSearch = false
        results = SearchResults(groups: [
            .init(module: .reader, hits: [
                SearchHit(
                    module: .reader,
                    itemID: "sample-permit-pdf",
                    title: "Backcountry permit",
                    detail: "PDF",
                    snippet: "Groups are limited to 14 people",
                    date: Date(timeIntervalSince1970: 1_766_534_400)
                )
            ]),
            .init(module: .messages, hits: [
                SearchHit(
                    module: .messages,
                    itemID: "sample-dana-msg",
                    title: "Dana Whitfield",
                    detail: "Oct 19",
                    snippet: "Did the permit come through?",
                    date: Date(timeIntervalSince1970: 1_760_832_000)
                )
            ]),
            .init(module: .mail, hits: [
                SearchHit(
                    module: .mail,
                    itemID: "sample-permit-mail",
                    title: "Permit approved",
                    detail: "Uinta Ranger District",
                    date: Date(timeIntervalSince1970: 1_766_651_460)
                )
            ]),
            .init(module: .tasks, hits: [
                SearchHit(
                    module: .tasks,
                    itemID: "sample-print-permit",
                    title: "Print permit",
                    detail: "Uintas trip",
                    date: Date(timeIntervalSince1970: 1_766_654_000)
                )
            ]),
        ])
        phase = .finished
        lastScrollID = "reader-sample-permit-pdf"
    }
    #endif

    private func start() {
        running?.cancel()
        running = nil
        lastScrollID = nil
        guard !terms.isEmpty else {
            results = SearchResults()
            phase = .waiting
            return
        }
        phase = .searching
        let query = query
        running = Task { [search, pause] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            // What's found so far shows as each module answers.
            for await found in search.stream(query) {
                guard !Task.isCancelled else { return }
                results = found
            }
            guard !Task.isCancelled else { return }
            phase = .finished
        }
    }
}
