import Foundation

/// One document or chat the person chose for Ask to read, already opened on this phone.
public struct AskSource: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    /// Where it lives, like "Studio North · Doc".
    public let detail: String
    public let text: String
    /// When set, each entry is one passage as it stands, such as one chat message each.
    public let parts: [String]?

    public init(id: String, title: String, detail: String, text: String, parts: [String]? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.text = text
        self.parts = parts
    }
}

/// A paragraph of a source, as Ask cites it.
public struct AskPassage: Sendable, Equatable, Hashable {
    /// Index into the sources Ask was given.
    public let source: Int
    /// Index of the paragraph within that source, from 0.
    public let paragraph: Int
    /// The nearest heading above it, if any.
    public let heading: String?
    public let text: String

    public init(source: Int, paragraph: Int, heading: String?, text: String) {
        self.source = source
        self.paragraph = paragraph
        self.heading = heading
        self.text = text
    }
}

/// An answer in which every line points at the passage it came from.
public struct CitedAnswer: Sendable, Equatable {
    public struct Line: Sendable, Equatable, Identifiable {
        public let id: Int
        public let text: String
        public let passage: AskPassage

        public init(id: Int, text: String, passage: AskPassage) {
            self.id = id
            self.text = text
            self.passage = passage
        }
    }

    public let lines: [Line]

    public init(lines: [Line]) { self.lines = lines }

    /// The sources actually cited, in the order first cited.
    public var citedSources: [Int] {
        var seen: [Int] = []
        for line in lines where !seen.contains(line.passage.source) { seen.append(line.passage.source) }
        return seen
    }
}

public enum AskProgress: Sendable, Equatable {
    case starting
    /// Reading source `index` (from 1) of `count`.
    case reading(index: Int, count: Int, title: String)
}

public enum SourceAnsweringError: Error, Equatable, Sendable {
    /// The on-device model isn't installed or couldn't load, with what to do about it.
    case unavailable(String)
    /// Nothing in the chosen sources speaks to the question.
    case nothingFound
    case failed(String)
}

/// Answers a question from sources the person chose, on this phone. Supplied by Ask and wired by the app,
/// so a module never imports Ask.
@MainActor
public protocol SourceAnswering: AnyObject {
    func answer(_ question: String, from sources: [AskSource],
                progress: @escaping @MainActor (AskProgress) -> Void) async throws -> CitedAnswer
}
