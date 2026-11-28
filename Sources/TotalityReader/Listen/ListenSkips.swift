import Foundation
import PDFKit

/// What Listen leaves out, as places in the text it reads. A PDF's running heads, running feet and page
/// numbers are never read: they're the same few words at the top or foot of page after page. Headings
/// are left out too unless the person turns on Read headings, so a book doesn't start every chapter, or a
/// PDF every page, with its title. Nothing is removed from the text, so every offset stays the same.
enum ListenSkips {
    static let readHeadingsKey = "reader.listen.readHeadings"

    /// Everything to skip in an item's text. `file` is the file, read a page or a part at a time, and
    /// `mime` says what kind it is.
    static func ranges(text: String, file: any ByteSource, mime: String?, readHeadings: Bool) -> [Range<Int>] {
        if mime == "application/pdf" {
            guard let pdf = PDFSource.open(file), !pdf.isLocked else { return [] }
            let pages = pdf.pages
            let map = PDFPageMap(whole: text, pages: pages)
            var found = furniture(pages: pages, map: map)
            // A PDF too big to hold whole has no chapter list read, only its running heads and feet.
            if !readHeadings, let document = pdf.document { found += outlineHeadings(document, pages: pages, map: map) }
            return merged(found)
        }
        guard !readHeadings else { return [] }
        let titles: [String]
        if mime == MarkdownText.mime {
            let data = (try? ReadableText.whole(file)) ?? Data()
            titles = MarkdownText.headings(String(decoding: data, as: UTF8.self)).map(\.text).map(MarkdownText.plainText)
        } else if let document = try? ReadableText.document(file, mime: mime) {
            titles = document.sections.flatMap(\.blocks).filter(\.isHeading).map(\.text)
        } else {
            titles = []
        }
        return headings(in: text, titles: titles)
    }

    /// The lines of `text` that are one of `titles`, each title used as many times as it's listed.
    static func headings(in text: String, titles: [String]) -> [Range<Int>] {
        var wanted: [String: Int] = [:]
        for title in titles {
            let key = normalized(title)
            if !key.isEmpty { wanted[key, default: 0] += 1 }
        }
        guard !wanted.isEmpty else { return [] }
        var found: [Range<Int>] = []
        for line in lines(text) {
            let key = normalized(line.text)
            guard let left = wanted[key], left > 0 else { continue }
            wanted[key] = left - 1
            found.append(line.range)
        }
        return found
    }

    // MARK: PDF pages

    /// How far into a page a running head can be, and how far from its foot a running foot.
    private static let edgeLines = 2

    /// Lines at the top or foot of a page that repeat, give or take their numbers, across a good share of
    /// the pages, and any line there that's only a page number.
    static func furniture(pages: [String], map: PDFPageMap) -> [Range<Int>] {
        struct Edge {
            let key: String
            let range: Range<Int>
            let isNumber: Bool
        }
        var edges: [[Edge]] = []
        var counts: [String: Int] = [:]
        for page in map.pages where pages.indices.contains(page.index) {
            let all = lines(pages[page.index]).filter { !$0.text.allSatisfy(\.isWhitespace) }
            let picked = Array(all.prefix(edgeLines)) + Array(all.dropFirst(edgeLines).suffix(edgeLines))
            let here = picked.map { line in
                Edge(
                    key: shape(line.text),
                    range: (page.start + line.range.lowerBound)..<(page.start + line.range.upperBound),
                    isNumber: isPageNumber(line.text)
                )
            }
            for key in Set(here.map(\.key)) { counts[key, default: 0] += 1 }
            edges.append(here)
        }
        let enough = max(3, Int((Double(map.pages.count) * 0.3).rounded(.up)))
        return edges.flatMap { $0 }.filter { edge in
            edge.isNumber || (map.pages.count >= 3 && (counts[edge.key] ?? 0) >= enough)
        }
        .map(\.range)
    }

    /// A PDF's own chapter list names its headings, and each one's page. The line on that page that
    /// reads the same is the heading.
    static func outlineHeadings(_ document: PDFDocument, pages: [String], map: PDFPageMap) -> [Range<Int>] {
        var found: [Range<Int>] = []
        func visit(_ outline: PDFOutline, depth: Int) {
            guard depth < 8 else { return }
            for index in 0..<outline.numberOfChildren {
                guard let child = outline.child(at: index) else { continue }
                if let label = child.label, let page = child.destination?.page {
                    let number = document.index(for: page)
                    if let place = map.pages.first(where: { $0.index == number }), pages.indices.contains(number) {
                        let wanted = normalized(label)
                        if let line = lines(pages[number]).prefix(8).first(where: { normalized($0.text) == wanted && !wanted.isEmpty }) {
                            found.append((place.start + line.range.lowerBound)..<(place.start + line.range.upperBound))
                        }
                    }
                }
                visit(child, depth: depth + 1)
            }
        }
        if let root = document.outlineRoot { visit(root, depth: 0) }
        return found
    }

    /// "12", "Page 12", "12 of 300", "- 12 -", "xii".
    static func isPageNumber(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 16 else { return false }
        if trimmed.wholeMatch(of: /(page\s*)?[-–—\s]*\d{1,4}[-–—\s]*((of|\/)\s*\d{1,4})?/) != nil { return true }
        // Only a well-formed numeral, so a lone word like "civil" isn't taken for one.
        return trimmed.wholeMatch(of: /c{0,3}(xc|xl|l?x{0,3})(ix|iv|v?i{0,3})/) != nil
    }

    // MARK: Lines

    /// Each line of `text`, without its line break, with where it sits in UTF-16 units.
    static func lines(_ text: String) -> [(text: String, range: Range<Int>)] {
        var found: [(String, Range<Int>)] = []
        let words = text as NSString
        words.enumerateSubstrings(in: NSRange(location: 0, length: words.length), options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            found.append((words.substring(with: range), range.location..<(range.location + range.length)))
        }
        return found
    }

    /// Spaces collapsed and case ignored, for comparing a heading with a line.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// The line with its numbers made alike, so "Chapter 3 · 47" and "Chapter 3 · 48" count as one.
    private static func shape(_ text: String) -> String {
        String(normalized(text).map { $0.isNumber ? "#" : $0 })
    }

    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    // MARK: Paragraph and chapter skipping

    /// Target sentence index when skipping backward (`direction < 0`) or forward (`direction > 0`) by paragraph.
    static func paragraphSkipIndex(in script: ListenScript, from current: Int, direction: Int) -> Int {
        guard !script.sentences.isEmpty else { return 0 }
        let clamped = min(max(0, current), script.sentences.count - 1)
        let starts = script.paragraphStarts.isEmpty ? [0] : script.paragraphStarts
        if direction >= 0 {
            return starts.first(where: { $0 > clamped }) ?? (script.sentences.count - 1)
        }
        let currentStart = starts.last(where: { $0 <= clamped }) ?? 0
        if clamped > currentStart {
            return currentStart
        }
        return starts.last(where: { $0 < currentStart }) ?? 0
    }

    /// Which chapter index (0-based into `script.chapterStarts`) `sentence` sits inside, or nil when the
    /// document has no chapter markers.
    static func chapterIndex(in script: ListenScript, at sentence: Int) -> Int? {
        guard !script.chapterStarts.isEmpty else { return nil }
        return script.chapterStarts.lastIndex(where: { $0 <= sentence })
    }

    /// Target sentence index when skipping backward or forward by chapter, or nil when there are no
    /// chapter boundaries to jump between.
    static func chapterSkipIndex(in script: ListenScript, from current: Int, direction: Int) -> Int? {
        let starts = script.chapterStarts
        guard starts.count >= 2 || (starts.count == 1 && starts[0] > 0) else { return nil }
        let clamped = min(max(0, current), max(0, script.sentences.count - 1))
        if direction >= 0 {
            return starts.first(where: { $0 > clamped }) ?? starts.last
        }
        if let currentStart = starts.last(where: { $0 <= clamped }) {
            if clamped > currentStart {
                return currentStart
            }
            return starts.last(where: { $0 < currentStart }) ?? 0
        }
        return 0
    }
}

/// Persisted listening preferences stored locally on this device.
public enum ListenPreferences {
    public static let speedKey = "reader.listen.speed"
    public static let availableSpeeds: [Double] = [0.75, 1, 1.25, 1.5, 1.75, 2, 2.5]

    public static func savedSpeed(in defaults: UserDefaults = .standard) -> Double {
        let raw = defaults.double(forKey: speedKey)
        guard raw > 0 else { return 1.0 }
        return min(3.0, max(0.5, raw))
    }

    public static func saveSpeed(_ speed: Double, to defaults: UserDefaults = .standard) {
        let clamped = min(3.0, max(0.5, speed))
        defaults.set(clamped, forKey: speedKey)
    }

    @MainActor
    public static func applySavedSpeed(to listen: ListenController, defaults: UserDefaults = .standard) {
        let saved = savedSpeed(in: defaults)
        if abs(listen.speed - saved) > 0.001 {
            listen.setSpeed(saved)
        }
    }
}

extension ListenController {
    /// True when the active track has at least one chapter marker (including for "End of chapter" sleep timer).
    public var hasChapters: Bool {
        guard let track = current else { return false }
        return !track.script.chapterStarts.isEmpty
    }

    /// True when chapter skip buttons have distinct chapter boundaries to move between.
    public var hasChapterBoundaries: Bool {
        guard let track = current else { return false }
        let starts = track.script.chapterStarts
        return starts.count >= 2 || (starts.count == 1 && starts[0] > 0)
    }

    public var currentChapterIndex: Int? {
        guard let track = current else { return nil }
        return ListenSkips.chapterIndex(in: track.script, at: sentence)
    }

    public func skipParagraph(by direction: Int) {
        guard let track = current else { return }
        jump(to: ListenSkips.paragraphSkipIndex(in: track.script, from: sentence, direction: direction))
    }

    public func skipChapter(by direction: Int) {
        guard let track = current,
              let target = ListenSkips.chapterSkipIndex(in: track.script, from: sentence, direction: direction)
        else { return }
        jump(to: target)
    }
}

/// Countdown and end-of-chapter sleep timer that pauses Listen automatically without interrupting playback state.
@MainActor
@Observable
public final class ListenSleepTimer {
    public enum Preset: Equatable, Hashable, Sendable {
        case off
        case minutes(Int)
        case endOfChapter
    }

    public static let timedMinutes: [Int] = [15, 30, 60]

    public private(set) var preset: Preset = .off
    public private(set) var remainingSeconds: Int = 0
    @ObservationIgnored private var deadline: Date?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var startChapter: Int?
    @ObservationIgnored private var startTrackID: UUID?

    public init() {}

    public var isActive: Bool {
        preset != .off
    }

    public var formattedRemaining: String? {
        switch preset {
        case .off:
            return nil
        case .endOfChapter:
            return "End of ch."
        case .minutes:
            let mins = remainingSeconds / 60
            let secs = remainingSeconds % 60
            return "\(mins):\(String(format: "%02d", secs))"
        }
    }

    public func start(_ preset: Preset, listen: ListenController, now: Date = Date()) {
        ticker?.cancel()
        ticker = nil
        deadline = nil
        startChapter = nil
        startTrackID = nil

        switch preset {
        case .off:
            self.preset = .off
            self.remainingSeconds = 0
        case .minutes(let minutes):
            let clamped = max(1, minutes)
            startTimed(duration: .seconds(clamped * 60), preset: .minutes(clamped), listen: listen, now: now)
        case .endOfChapter:
            guard listen.current != nil, listen.hasChapters else {
                self.preset = .off
                self.remainingSeconds = 0
                return
            }
            self.preset = .endOfChapter
            self.remainingSeconds = 0
            self.startTrackID = listen.current?.id
            self.startChapter = listen.currentChapterIndex
        }
    }

    /// Starts a timed sleep countdown with an arbitrary duration (used in tests for fast deterministic expiry).
    func start(duration: Duration, listen: ListenController, now: Date = Date()) {
        ticker?.cancel()
        ticker = nil
        let seconds = max(0, Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
        let mins = max(1, Int((seconds / 60).rounded(.up)))
        startTimed(duration: duration, preset: .minutes(mins), listen: listen, now: now)
    }

    private func startTimed(duration: Duration, preset: Preset, listen: ListenController, now: Date) {
        let totalSeconds = max(0, Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
        self.preset = preset
        self.remainingSeconds = max(1, Int(totalSeconds.rounded(.up)))
        let target = now.addingTimeInterval(totalSeconds)
        self.deadline = target
        ticker = Task { [weak self, weak listen] in
            while !Task.isCancelled {
                let step: Duration = totalSeconds < 1 ? .milliseconds(15) : .seconds(1)
                try? await Task.sleep(for: step)
                guard !Task.isCancelled, let self, let listen else { return }
                self.evaluate(now: Date(), listen: listen)
            }
        }
    }

    /// Checks whether a timed countdown has expired and pauses playback when reached.
    func evaluate(now: Date, listen: ListenController) {
        guard case .minutes = preset, let deadline else { return }
        let left = deadline.timeIntervalSince(now)
        if left <= 0 {
            expireAndPause(listen: listen)
        } else {
            remainingSeconds = Int(left.rounded(.up))
        }
    }

    /// Checks whether playback crossed into a new chapter or finished while `endOfChapter` is armed.
    public func observePlayback(listen: ListenController) {
        guard isActive else { return }
        guard let current = listen.current else {
            cancel()
            return
        }
        guard preset == .endOfChapter else { return }
        if current.id != startTrackID || listen.currentChapterIndex != startChapter {
            expireAndPause(listen: listen)
        }
    }

    public func cancel() {
        ticker?.cancel()
        ticker = nil
        deadline = nil
        startChapter = nil
        startTrackID = nil
        preset = .off
        remainingSeconds = 0
    }

    private func expireAndPause(listen: ListenController) {
        cancel()
        if listen.current != nil, !listen.isPaused {
            listen.togglePause()
        }
    }
}
