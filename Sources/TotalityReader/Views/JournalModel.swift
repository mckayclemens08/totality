import Foundation
import LocalAuthentication

enum JournalAction: String, CaseIterable {
    case search = "Search", listen = "Listen", export = "Export"

    var icon: String {
        switch self {
        case .search: "magnifyingglass"
        case .listen: "play.fill"
        case .export: "square.and.arrow.up"
        }
    }
}

struct JournalDraft {
    let item: ReaderItem
    let text: String
    let base: String?
}

@MainActor
enum JournalExport {
    static func authenticate() async -> Bool {
        let context = LAContext()
        // Face ID alone where there is one. A device without it asks with Touch ID or the passcode,
        // so it can still export.
        var policy = LAPolicy.deviceOwnerAuthentication
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil), context.biometryType == .faceID {
            context.localizedFallbackTitle = ""
            policy = .deviceOwnerAuthenticationWithBiometrics
        }
        return (try? await context.evaluatePolicy(policy,
            localizedReason: "Export a readable copy of your private journal.")) == true
    }

    static func manuscript(confirmed: Bool, authenticate: () async -> Bool,
                           read: () async -> String) async -> String? {
        guard confirmed, await authenticate(), !Task.isCancelled else { return nil }
        return await read()
    }
}

/// The journal's side of the Reader's model (issue 128).
extension ReaderModel {
    func listenToJournal(_ item: ReaderItem, text: String) {
        guard !closed, !isJournalSample, item.kind == .journal,
              let track = ListenTrack(id: item.id, title: item.displayTitle, text: text,
                                      startOffset: item.listenPosition) else { return }
        if listen.current?.id != item.id || listen.current?.script.fingerprint != track.script.fingerprint {
            listen.play(track)
        }
        showsListenPlayer = true
    }

    func setJournalInHome(_ allowed: Bool) async {
        #if DEBUG
        if journalSample != nil { journalInHome = allowed; return }
        #endif
        do {
            try await vault.setJournalInHome(allowed)
            journalInHome = allowed
            if !allowed { clearJournalSearchResults?() }
        } catch {
            notice = "The search setting couldn’t be saved. Try again."
        }
    }

    var isJournalSample: Bool {
        #if DEBUG
        journalSample != nil
        #else
        false
        #endif
    }

    func loadJournal() async {
        #if DEBUG
        if let sample = journalSample {
            journal = sample.listing
            journalLoaded = true
            journalTodayWords = DocVersions.words(sample.texts[sample.today.id] ?? "")
            return
        }
        #endif
        journalInHome = await vault.journalInHome
        do {
            journal = try await vault.journal()
            let today = try await vault.journalToday()
            // Nothing written yet reads as empty. Writing that's there but won't open isn't "0 words".
            let text = try await vault.journalText(of: today.id)
            journalTodayWords = DocVersions.words(text)
            journalLoaded = true
        } catch {
            journalLoaded = false
        }
    }

    /// Today's entry, kept or not yet written.
    func journalToday() async throws -> ReaderItem {
        #if DEBUG
        if let sample = journalSample { return sample.today }
        #endif
        return try await vault.journalToday()
    }

    func journalNote(under day: String) async throws -> ReaderItem {
        #if DEBUG
        if journalSample != nil { return JournalSample.item(25, about: day) }
        #endif
        return try await vault.journalNote(under: day)
    }

    public func journalText(of id: UUID) async throws -> String {
        #if DEBUG
        if let sample = journalSample { return sample.texts[id] ?? "" }
        #endif
        return try await vault.journalText(of: id)
    }

    /// Saves from the journal's editor. A day that ended while the person was typing is refused, and
    /// what they typed is kept as a note under today, so nothing is lost.
    func saveJournal(_ draft: ReaderItem, text: String, basedOn: Date, baseText: String? = nil) async -> NoteSave? {
        #if DEBUG
        if let kept = journalSample?.save(draft, text) {
            await loadJournal()
            return .saved(kept)
        }
        #endif
        guard !closed else { return nil }
        let pending = JournalDraft(item: draft, text: text, base: baseText)
        journalDrafts[draft.id] = pending
        do {
            let result = try await vault.saveJournal(draft, body: text, basedOn: basedOn, baseBody: baseText)
            if journalDrafts[draft.id]?.text == text { journalDrafts[draft.id] = nil }
            await loadJournal()
            return result
        } catch ReaderError.journalClosed {
            if !text.isEmpty, let today = try? await vault.journalToday(), let day = draft.journal?.about ?? draft.journal?.day,
               let note = try? await vault.journalNote(under: day, now: Date(), zone: TimeZone(identifier: today.journal?.zone ?? "") ?? .current),
               case .saved(let kept)? = try? await vault.saveJournal(note, body: text, basedOn: note.updatedAt) {
                if journalDrafts[draft.id]?.text == text { journalDrafts[draft.id] = nil }
                notice = "That day ended, so what you'd just written was kept as a note under it."
                await loadJournal()
                return .keptAsCopy(kept)
            }
            notice = ReaderError.journalClosed.message
        } catch let error as ReaderError {
            notice = error.message
        } catch {
            notice = "Your journal wasn't saved. Try again."
        }
        return nil
    }

    static let unreadableEntry = "*This entry couldn't be opened on this device.*"

    func journalItem(_ id: UUID) -> ReaderItem? {
        journal.entries.first { $0.id == id } ?? journal.notes.values.joined().first { $0.id == id }
    }

    var journalStreak: Int {
        #if DEBUG
        if let day = journalSample?.today.journal?.day { return JournalClock.streak(days: journal.days, today: day) }
        #endif
        return JournalClock.streak(days: journal.days, today: JournalClock.day(of: Date(), in: .current))
    }

    /// The journal, or the days from `first` to `last`, as one Markdown manuscript for export: each day
    /// under its date, its notes after it with when they were added. `open` is the page being written, whose
    /// newest words may not be saved yet. Writing that can't be read is named, never skipped.
    func journalManuscript(from first: String? = nil, to last: String? = nil, open: (id: UUID, day: String?, text: String)? = nil) async -> String {
        var parts: [String] = []
        var writtenDays = journal.days.union(journal.notes.keys)
        if let open, !open.text.isEmpty, let day = open.day { writtenDays.insert(day) }
        let days = writtenDays.sorted().filter { day in
            (first.map { day >= $0 } ?? true) && (last.map { day <= $0 } ?? true)
        }
        for day in days {
            var section = ["# \(JournalClock.heading(day))"]
            // What's on the page wins, so words just erased don't come back from the kept entry.
            if let open, open.day == day {
                if !open.text.isEmpty { section.append(open.text) }
            } else if let entry = journal.entries.first(where: { $0.journal?.day == day }) {
                do {
                    let text = try await journalText(of: entry.id)
                    if !text.isEmpty { section.append(text) }
                } catch {
                    section.append(Self.unreadableEntry)
                }
            }
            for note in journal.notes[day] ?? [] {
                guard let added = note.journal?.day else { continue }
                let text = (try? await journalText(of: note.id)) ?? Self.unreadableEntry
                guard !text.isEmpty else { continue }
                let quoted = text.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
                section.append("> **Added \(JournalClock.short(added)):**\n>\n\(quoted)")
            }
            if section.count > 1 { parts.append(section.joined(separator: "\n\n")) }
        }
        return parts.joined(separator: "\n\n")
    }
}

/// Where the journal is showing (issue 128, owner 2026-11-20): today's page, the search, or one earlier
/// day on its own, opened from the calendar or a search result. Earlier days never stack above today.
struct JournalPlace: Equatable {
    /// The search is open, or a day was opened from it and going back returns to the results.
    var searching = false
    /// An earlier day, opened on its own. Nil is today's page or the search.
    var day: String?

    var isToday: Bool { day == nil && !searching }

    /// Opens a day. Today's own day is today's page.
    mutating func open(_ day: String, today: String?) {
        self.day = day == today ? nil : day
        if self.day == nil { searching = false }
    }

    mutating func search() {
        day = nil
        searching = true
    }

    /// One step back: from a day to the search it came from, or to today.
    mutating func back() {
        if day != nil { day = nil } else { searching = false }
    }

    mutating func goToToday() {
        self = JournalPlace()
    }

    var backLabel: String {
        if day != nil { return searching ? "Back to search" : "Back to today" }
        return searching ? "Back to today" : "Back to the Reader"
    }
}

/// A day the journal's search found, with a few words around the first match.
struct JournalHit: Identifiable, Equatable {
    let day: String
    let snippet: String
    var id: String { day }
}

/// Searching the journal's own words, on this device, after they're opened.
enum JournalSearch {
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// Each day with a match once, newest first: its entry's words first, then its notes'.
    static func hits(_ query: String, entries: [ReaderItem], notes: [String: [ReaderItem]], texts: [UUID: String]) -> [JournalHit] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var byDay: [String: [ReaderItem]] = notes
        for entry in entries {
            guard let day = entry.journal?.day else { continue }
            byDay[day, default: []].insert(entry, at: 0)
        }
        return byDay.keys.sorted(by: >).compactMap { day in
            for item in byDay[day] ?? [] {
                if let text = texts[item.id], let snippet = snippet(of: text, around: query) {
                    return JournalHit(day: day, snippet: snippet)
                }
            }
            return nil
        }
    }

    /// The words around the first match on one line, without Markdown's markers, cut at whole words.
    static func snippet(of text: String, around query: String, before: Int = 40, after: Int = 90) -> String? {
        let plain = text.split(separator: "\n").map { line in
            var line = Substring(line.trimmingCharacters(in: .whitespaces))
            while let first = line.first, "#>-*".contains(first) { line = line.dropFirst() }
            return line.trimmingCharacters(in: .whitespaces)
        }
        .filter { !$0.isEmpty }
        .joined(separator: " ")
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard let match = plain.range(of: query, options: options) else { return nil }
        var start = plain.index(match.lowerBound, offsetBy: -before, limitedBy: plain.startIndex) ?? plain.startIndex
        var end = plain.index(match.upperBound, offsetBy: after, limitedBy: plain.endIndex) ?? plain.endIndex
        if start > plain.startIndex, let space = plain[start..<match.lowerBound].firstIndex(of: " ") {
            start = plain.index(after: space)
        }
        if end < plain.endIndex, let space = plain[match.upperBound..<end].lastIndex(of: " ") {
            end = space
        }
        let words = String(plain[start..<end])
        return (start > plain.startIndex ? "…" : "") + words + (end < plain.endIndex ? "…" : "")
    }
}
