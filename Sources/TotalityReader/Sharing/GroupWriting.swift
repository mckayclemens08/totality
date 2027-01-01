import Foundation
import TotalityCore

extension GroupDocText {
    /// Your own writing as a group may have it: links to your private docs and books are plain words, and only
    /// the photos the words still show come along. What can't is counted, to say before anyone taps.
    static func ofWriting(title: String, text: String, photos: [NotePhoto], source: UUID? = nil) -> GroupDocText {
        let words = WikiLinks.unlinked(text)
        let shown = PhotoReferences.ids(in: words)
        let going = photos.filter { shown.contains($0.id) }
        var leftOut: [String] = []
        let missing = shown.count - Set(going.map(\.id)).count
        if missing > 0 { leftOut.append(missing == 1 ? "1 photo can’t come along." : "\(missing) photos can’t come along.") }
        let cited = words.matches(of: /\[@[^\]\n]+\]/).count
        if cited > 0 { leftOut.append(cited == 1 ? "1 citation stays as its key." : "\(cited) citations stay as their keys.") }
        var writing = GroupDocText(
            title: title, text: words,
            photos: going.map { GroupDocPhoto(id: $0.id, data: $0.data, isPNG: $0.isPNG) }, leftOut: leftOut
        )
        writing.source = source
        return writing
    }
}

extension WikiLinks {
    /// The words with every link to something private replaced by what it reads as. Code is left as written.
    static func unlinked(_ markdown: String) -> String {
        var fence: String?
        return markdown.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                return line
            }
            if let marker = trimmed.firstMatch(of: /^(`{3,}|~{3,})/) {
                fence = String(marker.1)
                return line
            }
            // Every other part is inside backticks.
            return line.components(separatedBy: "`").enumerated().map { index, part in
                guard index.isMultiple(of: 2) else { return part }
                return readable(part.replacingOccurrences(of: "![[", with: "[["))
                    .replacing(/\[([^\]\n]*)\]\(totality-(?:book|tag|conflict):[^)\n]*\)/) { String($0.1) }
            }.joined(separator: "`")
        }.joined(separator: "\n")
    }
}
