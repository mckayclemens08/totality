import Foundation
import TotalityCore

extension ReaderModel {
    /// The mockup screens of one doc, for `-show reader -at NAME`.
    static let writingRoutes: Set<String> = ["doc", "m-doc", "outline", "writing", "cite", "versions", "export", "doc-marks"]
    static let writingSampleID = UUID(uuidString: "00000000-0000-0000-0000-000000000110")!

    #if DEBUG
    static let sampleBlock = SyncedBlockInfo(
        room: "!parking:sample.invalid", name: "In 3 docs",
        text: "Gate code and parking: lot opens at 5, code is in the pinned message.",
        state: .ready, canEdit: false, usedIn: [])

    static let writingSampleText = """
        For the [[Uintas trip]], December 26 to 29.
        #winter
        ## Shared
        - [x] Spare stove
        - [ ] Two ropes
        - [ ] First aid kit

        ```totality-synced
        \(sampleBlock.room)
        ```

        Weather is on [[Dawn hike]]. Ask @[Dana](totality:person/dana) about the bear can.[^1]
        """

    func addWritingSample() {
        let now = Date()
        func note(_ id: UUID, _ title: String, _ date: Date) -> ReaderItem {
            ReaderItem(id: id, kind: .note, title: title, mime: MarkdownText.mime, byteCount: 1_000,
                       createdAt: date, updatedAt: date, listenPosition: 0)
        }
        var added: [ReaderItem] = []
        if !items.contains(where: { $0.id == Self.writingSampleID }) { added.append(note(Self.writingSampleID, "Packing notes", now)) }
        // The two docs it links to, so the links lead somewhere.
        for title in ["Uintas trip", "Dawn hike"] where !items.contains(where: { $0.kind == .note && $0.title == title }) {
            added.append(note(UUID(), title, now.addingTimeInterval(-86_400)))
        }
        guard !added.isEmpty else { return }
        library = ReaderLibrary(items: library.items + added, folders: library.folders)
    }

    /// Answers only while one of those screens was asked for.
    func writingSample(_ id: UUID) -> (item: ReaderItem, text: String, photos: [NotePhoto])? {
        guard sampleWriting, id == Self.writingSampleID, let item = items.first(where: { $0.id == id }) else { return nil }
        return (item, Self.writingSampleText, [])
    }

    /// Made-up marks for `-show reader -at doc-marks`: a highlight, a note, and one whose words are gone.
    static func writingSampleMarks() -> [ReaderMarks.Version] {
        var marks = ReaderMarks(item: writingSampleID)
        for (words, kind, body) in [("Spare stove", ReaderMark.Kind.highlight, nil), ("bear can", .comment, "Dana has the big one."),
                                    ("four season tent", .highlight, nil)] {
            let text = words == "four season tent" ? words : writingSampleText
            if var mark = ReaderMark.held(kind, over: (text as NSString).range(of: words), in: text) {
                mark.body = body
                marks.add(mark, as: mark.id)
            }
        }
        return marks.shown
    }

    static func writingSampleVersions(now: Date = Date()) -> [DocVersion] {
        [("Dana", 1.0), ("You", 3.0)].map { author, days in
            DocVersion(id: UUID(), savedAt: now.addingTimeInterval(-86_400 * days), title: "Packing notes",
                       words: 40, byteCount: 300, author: author)
        }
    }

    static func writingSampleBacklinks() -> [WikiLinks.Backlink] {
        ["Uintas trip", "Dawn hike"].map { title in
            let item = ReaderItem(id: UUID(), kind: .note, title: title, mime: MarkdownText.mime, byteCount: 100,
                                  createdAt: Date(), updatedAt: Date(), listenPosition: 0)
            return WikiLinks.Backlink(item: item, snippet: "See Packing notes.", count: 1)
        }
    }
    #endif
}
