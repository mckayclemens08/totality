import Foundation

/// Puts two people's changes to one paragraph together, word by word. Every device, and the website's
/// `mergeWords`, must get the same answer from the same three texts, so the two are kept step for step alike.
enum WordMerge {
    /// A word, or a run of spaces, as its bytes: letters that only look alike are different, as on the website.
    private typealias Word = [UInt8]

    /// One change: the words `from..<to` of the base became `words`.
    private struct Edit {
        var from: Int
        var to: Int
        var words: [Word]
        var isInsertion: Bool { from == to }
    }

    /// `mine` and `theirs` both started from `base`. Changes to different words all stay. `theirs` came later:
    /// where both rewrote the same words, it stands, unless it only took words away.
    static func merge(base: String, mine: String, theirs: String) -> String {
        if same(mine, base) || same(mine, theirs) { return theirs }
        if same(theirs, base) { return mine }
        let b = words(base)
        let m = edits(b, words(mine)), t = edits(b, words(theirs))
        var out: [Word] = []
        // The last change put in, so words added right after it aren't said twice.
        var tail: [Word] = []
        var at = 0, i = 0, j = 0
        while i < m.count || j < t.count {
            if i < m.count, j < t.count, meet(m[i], t[j]) {
                let from = min(m[i].from, t[j].from)
                var to = max(m[i].to, t[j].to)
                let firstMine = i, firstTheirs = j
                i += 1
                j += 1
                while true {
                    if i < m.count, m[i].from < to { to = max(to, m[i].to); i += 1 }
                    else if j < t.count, t[j].from < to { to = max(to, t[j].to); j += 1 }
                    else { break }
                }
                if at < from { tail = [] }
                out += b[at..<from]
                let settled = settle(b, from, to, Array(m[firstMine..<i]), Array(t[firstTheirs..<j]))
                out += settled
                tail = settled
                at = to
            } else {
                let mineFirst = j >= t.count || (i < m.count && comesFirst(m[i], t[j]))
                let edit = mineFirst ? m[i] : t[j]
                if mineFirst { i += 1 } else { j += 1 }
                if at < edit.from { tail = [] }
                out += b[at..<edit.from]
                var words = edit.words
                if edit.isInsertion {
                    // The other person may have added these too, as part of rewriting the words beside them.
                    let other = mineFirst ? (j < t.count ? t[j] : nil) : (i < m.count ? m[i] : nil)
                    let own = mineFirst ? (i < m.count ? m[i] : nil) : (j < t.count ? t[j] : nil)
                    if let other, other.from == edit.from, own.map({ $0.from >= other.to }) ?? true {
                        words = droppingEnd(words, saidBy: other.words)
                    }
                    words = droppingStart(words, saidBy: tail)
                }
                out += words
                tail = words
                at = edit.to
            }
        }
        out += b[at...]
        return String(decoding: out.joined(), as: UTF8.self)
    }

    /// Both changed the same words, or both added at the same place.
    private static func meet(_ a: Edit, _ b: Edit) -> Bool {
        if a.isInsertion, b.isInsertion { return a.from == b.from }
        if a.isInsertion { return b.from < a.from && a.from < b.to }
        if b.isInsertion { return a.from < b.from && b.from < a.to }
        return max(a.from, b.from) < min(a.to, b.to)
    }

    /// Words added in front of a word go before what became of that word.
    private static func comesFirst(_ a: Edit, _ b: Edit) -> Bool {
        a.from != b.from ? a.from < b.from : a.isInsertion
    }

    private static func settle(_ base: [Word], _ from: Int, _ to: Int, _ mine: [Edit], _ theirs: [Edit]) -> [Word] {
        let m = apply(mine, to: base, from, to), t = apply(theirs, to: base, from, to)
        if m == t { return t }
        if from == to {
            // The same words added twice, as when a change arrives again, are added once.
            if contains(m, t) { return m }
            if contains(t, m) { return t }
            return joined(m, t)
        }
        if theirs.allSatisfy(\.words.isEmpty) {
            // Nobody's new words go because someone else took the old ones away.
            guard mine.allSatisfy(\.words.isEmpty) else { return m }
            // Both only took words away: whatever either of them took is gone.
            let gone = mine + theirs
            return (from..<to).filter { k in !gone.contains { $0.from <= k && k < $0.to } }.map { base[$0] }
        }
        return t
    }

    /// Words added in front of a change, without the ones that change ends up saying too. The space between
    /// them goes along.
    private static func droppingEnd(_ words: [Word], saidBy next: [Word]) -> [Word] {
        let count = overlap(words, next)
        if count > 0 { return Array(words.dropLast(count)) }
        guard let last = words.last, isSpace(last[0]) else { return words }
        let core = Array(words.dropLast()), said = overlap(core, next)
        return said > 0 ? Array(core.dropLast(said)) : words
    }

    /// The same for words added right after a change.
    private static func droppingStart(_ words: [Word], saidBy previous: [Word]) -> [Word] {
        let count = overlap(previous, words)
        if count > 0 { return Array(words.dropFirst(count)) }
        guard let first = words.first, isSpace(first[0]) else { return words }
        let core = Array(words.dropFirst()), said = overlap(previous, core)
        return said > 0 ? Array(core.dropFirst(said)) : words
    }

    private static func apply(_ edits: [Edit], to base: [Word], _ from: Int, _ to: Int) -> [Word] {
        var out: [Word] = []
        var at = from
        for edit in edits {
            out += base[at..<edit.from]
            out += edit.words
            at = edit.to
        }
        return out + base[at..<to]
    }

    /// How many words `first` ends with that `second` starts with.
    private static func overlap(_ first: [Word], _ second: [Word]) -> Int {
        var count = min(first.count, second.count)
        while count > 0, !first.suffix(count).elementsEqual(second.prefix(count)) { count -= 1 }
        return count
    }

    private static func contains(_ all: [Word], _ run: [Word]) -> Bool {
        guard all.count >= run.count else { return false }
        return (0...(all.count - run.count)).contains { Array(all[$0..<($0 + run.count)]) == run }
    }

    /// Two runs of words, with a space between them when neither brought one.
    private static func joined(_ first: [Word], _ second: [Word]) -> [Word] {
        guard let last = first.last, let next = second.first, !isSpace(last[0]), !isSpace(next[0]) else { return first + second }
        return first + [[32]] + second
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 }

    /// Runs of spaces and runs of anything else, in order.
    private static func words(_ text: String) -> [Word] {
        var out: [Word] = []
        for byte in text.utf8 {
            if let first = out.last?.first, isSpace(first) == isSpace(byte) {
                out[out.count - 1].append(byte)
            } else {
                out.append([byte])
            }
        }
        return out
    }

    /// What turns `a` into `b`, in order: everything between the words they share.
    private static func edits(_ a: [Word], _ b: [Word]) -> [Edit] {
        var pairs: [(Int, Int)] = []
        match(a, 0, a.count, b, 0, b.count, &pairs)
        pairs.append((a.count, b.count))
        var out: [Edit] = []
        var fromA = 0, fromB = 0
        for (i, j) in pairs {
            if fromA < i || fromB < j { out.append(Edit(from: fromA, to: i, words: Array(b[fromB..<j]))) }
            fromA = i + 1
            fromB = j + 1
        }
        return out
    }

    /// Adds the words two stretches share, in order. What they start and end with alike is set aside first, so
    /// a long paragraph costs no more than the part that changed. Too big to compare word by word, it's split
    /// at the words that appear once on each side. With none it's compared whole up to a larger limit.
    private static func match(_ a: [Word], _ a0: Int, _ a1: Int, _ b: [Word], _ b0: Int, _ b1: Int, _ pairs: inout [(Int, Int)]) {
        var startA = a0, startB = b0, endA = a1, endB = b1
        while startA < endA, startB < endB, a[startA] == b[startB] {
            pairs.append((startA, startB))
            startA += 1
            startB += 1
        }
        var alike = 0
        while endA > startA, endB > startB, a[endA - 1] == b[endB - 1] { endA -= 1; endB -= 1; alike += 1 }
        let rows = endA - startA, columns = endB - startB
        if rows > 0, columns > 0 {
            if rows * columns <= 1_000_000 {
                longest(a, startA, rows, b, startB, columns, &pairs)
            } else {
                var i = startA, j = startB
                let split = anchors(a, startA, endA, b, startB, endB)
                for (p, q) in split {
                    match(a, i, p, b, j, q, &pairs)
                    pairs.append((p, q))
                    i = p + 1
                    j = q + 1
                }
                if !split.isEmpty {
                    match(a, i, endA, b, j, endB, &pairs)
                } else if rows * columns <= 9_000_000 {
                    longest(a, startA, rows, b, startB, columns, &pairs)
                }
            }
        }
        for k in 0..<alike { pairs.append((endA + k, endB + k)) }
    }

    /// The longest run of words both have, counted from the end.
    private static func longest(_ a: [Word], _ startA: Int, _ rows: Int, _ b: [Word], _ startB: Int, _ columns: Int, _ pairs: inout [(Int, Int)]) {
        let width = columns + 1
        var best = [Int32](repeating: 0, count: (rows + 1) * width)
        for i in stride(from: rows - 1, through: 0, by: -1) {
            for j in stride(from: columns - 1, through: 0, by: -1) {
                best[i * width + j] = a[startA + i] == b[startB + j]
                    ? best[(i + 1) * width + j + 1] + 1
                    : max(best[(i + 1) * width + j], best[i * width + j + 1])
            }
        }
        var i = 0, j = 0
        while i < rows, j < columns {
            if a[startA + i] == b[startB + j] {
                pairs.append((startA + i, startB + j))
                i += 1
                j += 1
            } else if best[(i + 1) * width + j] >= best[i * width + j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
    }

    /// The words found once on each side, as many as stand in the same order on both.
    private static func anchors(_ a: [Word], _ a0: Int, _ a1: Int, _ b: [Word], _ b0: Int, _ b1: Int) -> [(Int, Int)] {
        func once(_ words: [Word], _ from: Int, _ to: Int) -> [Word: Int] {
            var place: [Word: Int] = [:]
            for i in from..<to { place[words[i]] = place[words[i]] == nil ? i : -1 }
            return place
        }
        let inA = once(a, a0, a1), inB = once(b, b0, b1)
        var found: [(Int, Int)] = []
        for i in a0..<a1 where inA[a[i]] == i { if let j = inB[a[i]], j >= 0 { found.append((i, j)) } }
        // The longest rising run of places: `ends[n]` is the pair a run of n + 1 ends with.
        var ends: [Int] = [], before = [Int](repeating: -1, count: found.count)
        for k in found.indices {
            var low = 0, high = ends.count
            while low < high {
                let middle = (low + high) / 2
                if found[ends[middle]].1 < found[k].1 { low = middle + 1 } else { high = middle }
            }
            before[k] = low > 0 ? ends[low - 1] : -1
            if low == ends.count { ends.append(k) } else { ends[low] = k }
        }
        var out: [(Int, Int)] = []
        var k = ends.last ?? -1
        while k >= 0 { out.append(found[k]); k = before[k] }
        return out.reversed()
    }
}
