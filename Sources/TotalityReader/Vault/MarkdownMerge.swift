import Foundation

/// Merges offline or concurrent Markdown edits inline into a single note (like Obsidian Sync / Google Docs),
/// avoiding duplicate `(conflict copy)` files when two devices edit the same note.
enum MarkdownMerge {
    /// Merges `local` and `remote` using their common `base` snapshot so insertions and deletions from
    /// different parts of the note combine cleanly. When both sides edited the same region differently,
    /// both versions of that hunk are kept inline without conflict markers.
    static func threeWay(base: String, local: String, remote: String) -> String {
        let baseLines = lines(of: base)
        let localLines = lines(of: local)
        let remoteLines = lines(of: remote)

        if localLines == remoteLines { return localLines.joined(separator: "\n") }
        if localLines == baseLines { return remoteLines.joined(separator: "\n") }
        if remoteLines == baseLines { return localLines.joined(separator: "\n") }

        let localOps = align(from: baseLines, to: localLines)
        let remoteOps = align(from: baseLines, to: remoteLines)
        var out: [String] = []

        for slot in 0...baseLines.count {
            let li = localOps.inserts[slot]
            let ri = remoteOps.inserts[slot]
            if li == ri {
                out.append(contentsOf: li)
            } else if li.isEmpty {
                out.append(contentsOf: ri)
            } else if ri.isEmpty {
                out.append(contentsOf: li)
            } else {
                appendUnique(ri, onto: &out)
                appendUnique(li, onto: &out)
            }
            if slot < baseLines.count {
                let lk = localOps.kept[slot]
                let rk = remoteOps.kept[slot]
                if lk && rk {
                    out.append(baseLines[slot])
                }
            }
        }
        return out.joined(separator: "\n")
    }

    /// Merges two divergent versions when no common base snapshot exists (sync conflict resolution).
    /// Preserves shared structure in place and combines unique additions/edits from both devices cleanly.
    static func twoWay(
        olderTitle: String,
        olderBody: String,
        newerTitle: String,
        newerBody: String
    ) -> (title: String, body: String) {
        let trimmedNew = newerTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOld = olderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = !trimmedNew.isEmpty && trimmedNew != "Untitled" ? newerTitle : (trimmedOld.isEmpty ? newerTitle : olderTitle)

        let olderLines = lines(of: olderBody)
        let newerLines = lines(of: newerBody)

        if olderLines.isEmpty { return (title, newerLines.joined(separator: "\n")) }
        if newerLines.isEmpty { return (title, olderLines.joined(separator: "\n")) }
        if olderLines == newerLines { return (title, newerLines.joined(separator: "\n")) }

        let aligned = align(from: olderLines, to: newerLines)
        var out: [String] = []
        var pendingOld: [String] = []

        func flushPending(against additions: [String]) {
            if pendingOld.isEmpty {
                out.append(contentsOf: additions)
                return
            }
            if additions.isEmpty {
                out.append(contentsOf: pendingOld)
                pendingOld.removeAll()
                return
            }
            appendUnique(pendingOld, onto: &out)
            appendUnique(additions, onto: &out)
            pendingOld.removeAll()
        }

        for slot in 0...olderLines.count {
            let added = aligned.inserts[slot]
            if !added.isEmpty {
                flushPending(against: added)
            }
            if slot < olderLines.count {
                if aligned.kept[slot] {
                    flushPending(against: [])
                    out.append(olderLines[slot])
                } else {
                    pendingOld.append(olderLines[slot])
                }
            }
        }
        flushPending(against: [])
        return (title, out.joined(separator: "\n"))
    }

    private struct Alignment {
        var kept: [Bool]
        var inserts: [[String]]
    }

    /// Aligns `target` onto `base` using longest-common-subsequence matching via `CollectionDifference`.
    private static func align(from base: [String], to target: [String]) -> Alignment {
        let diff = target.difference(from: base)
        var kept = Array(repeating: true, count: base.count)
        for change in diff.removals {
            if case .remove(let offset, _, _) = change {
                kept[offset] = false
            }
        }

        var targetMatched = Array(repeating: false, count: target.count)
        // Walk both arrays using kept base elements to identify matched positions in target.
        var insertedAtTarget: Set<Int> = []
        for change in diff.insertions {
            if case .insert(let offset, _, _) = change {
                insertedAtTarget.insert(offset)
            }
        }
        for i in 0..<target.count {
            targetMatched[i] = !insertedAtTarget.contains(i)
        }

        var inserts = Array(repeating: [String](), count: base.count + 1)
        var baseIdx = 0
        var targetIdx = 0

        while targetIdx < target.count {
            while baseIdx < base.count && !kept[baseIdx] {
                baseIdx += 1
            }
            if targetMatched[targetIdx] {
                baseIdx += 1
                targetIdx += 1
            } else {
                inserts[baseIdx].append(target[targetIdx])
                targetIdx += 1
            }
        }
        return Alignment(kept: kept, inserts: inserts)
    }

    private static func lines(of text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    private static func appendUnique(_ additions: [String], onto out: inout [String]) {
        for line in additions {
            if line.isEmpty {
                if out.last != "" { out.append("") }
            } else if !out.suffix(additions.count + 4).contains(line) {
                out.append(line)
            }
        }
    }
}
