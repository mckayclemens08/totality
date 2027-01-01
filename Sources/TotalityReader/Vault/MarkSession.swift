import Foundation

/// What was done to a file's marks since it was opened, so each step can be taken back.
struct MarkUndo {
    private struct Step {
        var current: UUID
        /// The version that was replaced, or nil for a new mark.
        var previous: ReaderMarks.Version?
    }

    private var steps: [Step] = []

    var isEmpty: Bool { steps.isEmpty }

    mutating func added(_ revision: UUID) { steps.append(Step(current: revision)) }

    mutating func replaced(_ old: ReaderMarks.Version, with revision: UUID) {
        steps.append(Step(current: revision, previous: old))
    }

    /// The change that takes the last step back. Goes to `ReaderMarks`.
    mutating func undo() -> (@Sendable (inout ReaderMarks) -> Void)? {
        guard let step = steps.popLast() else { return nil }
        let new = UUID()
        guard let old = step.previous else {
            return { _ = $0.replace(step.current, erased: true, as: new) }
        }
        // Earlier steps know the mark by the version that's coming back under a new name.
        for index in steps.indices where steps[index].current == old.revision { steps[index].current = new }
        return { _ = $0.replace(step.current, with: old.mark, erased: false, as: new) }
    }
}

extension [ReaderMarks.Version] {
    /// Replies to a comment, oldest first.
    func replies(to mark: UUID) -> [ReaderMarks.Version] { filter { $0.mark.parent == mark } }

    /// What the marks page lists: everything but replies, which sit under their comment. A reply whose
    /// comment was erased is still listed.
    var listed: [ReaderMarks.Version] {
        let there = Set(map(\.mark.id))
        return filter { version in version.mark.parent.map { !there.contains($0) } ?? true }
    }
}

extension String {
    var readerQuote: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

extension ReaderMarks.Version {
    /// The first line in the marks list.
    var title: String {
        if let body = mark.body, !body.isEmpty { return body }
        if mark.kind == .ink { return "Drawing, page \((mark.spots.first?.page ?? 0) + 1)" }
        return mark.passage.isEmpty ? mark.kind.rawValue.capitalized : mark.passage.readerQuote
    }

    /// The second line. `text` is the doc or book as it reads now, for marks held to words.
    func detail(replies: Int, text: String?, who: String? = nil) -> String {
        var parts = [who ?? "You · just me"]
        if replies > 0 { parts.append(replies == 1 ? "1 reply" : "\(replies) replies") }
        if let anchor = mark.anchor, let text, anchor.locate(in: text) == nil {
            parts.append("These words are gone")
        } else if let page = mark.spots.first?.page, mark.kind != .ink {
            parts.append("page \(page + 1)")
        }
        return parts.joined(separator: " · ")
    }
}
