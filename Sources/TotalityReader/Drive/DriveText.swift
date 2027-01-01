import Foundation

/// A Drive file's text on its way back, changed only where the person changed it.
enum DriveText {
    /// Only Markdown keeps formatting. Everything else is plain text.
    static func isPlain(name: String, mime: String) -> Bool {
        let name = name.lowercased()
        return !(name.hasSuffix(".md") || name.hasSuffix(".markdown") || mime == "text/markdown")
    }

    /// The writing page ends every line with "\n". Lines nobody touched get their own endings back, byte for byte,
    /// and new or changed ones end as most of the file's do.
    static func data(_ edited: String, keeping original: Data) -> Data {
        // Bytes, since Swift reads "\r\n" as one character.
        var lines: [(words: ArraySlice<UInt8>, end: [UInt8])] = []
        let bytes = Array(original)
        var start = 0, at = 0
        while at < bytes.count {
            if bytes[at] == 10 || bytes[at] == 13 {
                let length = bytes[at] == 13 && at + 1 < bytes.count && bytes[at + 1] == 10 ? 2 : 1
                lines.append((bytes[start..<at], Array(bytes[at..<at + length])))
                at += length
                start = at
            } else {
                at += 1
            }
        }
        lines.append((bytes[start...], []))
        let new = Array(edited.utf8).split(separator: 10, omittingEmptySubsequences: false)
        let usual = Dictionary(grouping: lines.map(\.end).filter { !$0.isEmpty }, by: { $0 })
            .max { $0.value.count < $1.value.count }?.key ?? [10]
        var head = 0
        while head < min(lines.count, new.count), lines[head].words.elementsEqual(new[head]) { head += 1 }
        var tail = 0
        while tail < min(lines.count, new.count) - head,
              lines[lines.count - 1 - tail].words.elementsEqual(new[new.count - 1 - tail]) { tail += 1 }
        var result: [UInt8] = []
        for (index, words) in new.enumerated() {
            result += words
            guard index < new.count - 1 else { break }
            let own: [UInt8] = index < head ? lines[index].end
                : index >= new.count - tail ? lines[lines.count - new.count + index].end : []
            result += own.isEmpty ? usual : own
        }
        return Data(result)
    }
}
