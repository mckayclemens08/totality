import Foundation

/// Read-along live-text coordination and revision-aware reading checkpoints.
extension ReaderModel {
    /// Returns the `ListenScript` matching `liveText` and `omitHeadings`, preferring the vault's
    /// full skip-aware script when `liveText` matches what's saved and falling back to a live build
    /// for unsaved note edits or mismatched heading-skipping settings.
    public func readAlongScript(
        of id: UUID,
        liveText: String,
        headings: Set<String>,
        omitHeadings: Bool
    ) async -> ListenScript {
        let defaultsOmit = !UserDefaults.standard.bool(forKey: ListenSkips.readHeadingsKey)
        if defaultsOmit == omitHeadings,
           let vaultText = try? await text(of: id),
           vaultText == liveText,
           let vaultScript = await readAlongScript(of: id),
           ReadAlongPage.scriptMatches(vaultScript, text: liveText) {
            return vaultScript
        }
        if defaultsOmit == omitHeadings,
           let current = listen.current,
           current.id == id,
           ReadAlongPage.scriptMatches(current.script, text: liveText) {
            return current.script
        }
        let sortedHeadings = headings.sorted()
        return await Task.detached(priority: .userInitiated) {
            let skipping = omitHeadings ? ListenSkips.headings(in: liveText, titles: sortedHeadings) : []
            return ListenScript(text: liveText, skipping: skipping)
        }.value
    }

    /// Starts or jumps Listen from a tap in `ReadAlongView`, honoring unsaved live edits whose
    /// `script` hasn't finished saving to the vault yet.
    public func listenFromReadAlong(to id: UUID, title: String, from offset: Int, on script: ListenScript) async {
        if listen.current?.id == id, listen.current?.script.fingerprint == script.fingerprint {
            listen.jump(to: script.index(at: offset))
            return
        }
        if let vaultText = try? await text(of: id), ReadAlongPage.scriptMatches(script, text: vaultText) {
            await listen(to: id, from: offset, on: script)
            return
        }
        guard let track = ListenTrack(id: id, title: title, script: script, startOffset: offset) else {
            notice = "There's nothing to read aloud here yet."
            return
        }
        listen.play(track)
    }

    /// Records a reading place along with a content-addressed passage anchor.
    public func remember(_ spot: ReadingPlace.Spot, listen: Int? = nil, anchor: ReadingAnchor?, for id: UUID) {
        guard let places else { return }
        // An anchor quotes the page. For someone else's file only how far in is kept.
        let anchor = borrowed.contains(id) ? nil : anchor
        Task { try? await places.remember(spot, listen: listen, anchor: anchor, for: id) }
    }

    /// Persists the visual reading position of `FileReader` with a revision-aware passage anchor.
    public func rememberFilePlace(
        itemID: UUID,
        document: ReadableDocument,
        listenText: String?,
        offset: Int,
        fraction: Double
    ) {
        let plain = document.plainText
        let clampedFraction = min(max(fraction, 0), 1)
        let clampedOffset = min(max(offset, 0), plain.utf16.count)
        let anchor = ReadingAnchor.capture(in: plain, offset: clampedOffset, fraction: clampedFraction)
        let listenOffset: Int? = if let listenText, !listenText.isEmpty {
            listenText == plain
                ? clampedOffset
                : Int((clampedFraction * Double(listenText.utf16.count)).rounded())
        } else {
            nil
        }
        remember(.doc(scroll: clampedFraction, cursor: clampedOffset), listen: listenOffset, anchor: anchor, for: itemID)
    }

    /// Persists a book chapter/progress checkpoint along with an anchor in the book's text.
    public func rememberBookPlace(
        itemID: UUID,
        chapter: String,
        progress: Double,
        listenOffset: Int?,
        spineIndex: Int? = nil,
        bookText: String
    ) {
        let clamped = min(max(progress, 0), 1)
        let anchor = ReadingAnchor.capture(in: bookText, offset: listenOffset, fraction: clamped)
        guard let places else { return }
        let safeAnchor = borrowed.contains(itemID) ? nil : anchor
        Task {
            try? await places.remember(.book(chapter: chapter, progress: clamped), listen: listenOffset,
                                       anchor: safeAnchor, spineIndex: spineIndex, for: itemID)
        }
    }

    /// Resolves where `FileReader` should open, migrating any legacy checkpoint on the fly.
    public func fileOpening(
        for item: ReaderItem,
        document: ReadableDocument,
        listenText: String?
    ) async -> ReadingAnchor.ResolvedPlace? {
        let plain = document.plainText
        let total = plain.utf16.count
        guard total > 0, let opening = await opening(of: item) else { return nil }
        switch opening {
        case .listen(let listenOffset):
            let mapped: Int
            if let listenText, !listenText.isEmpty, listenText != plain {
                let ratio = Double(min(max(listenOffset, 0), listenText.utf16.count)) / Double(listenText.utf16.count)
                mapped = Int((ratio * Double(total)).rounded())
            } else {
                mapped = min(max(listenOffset, 0), total)
            }
            return ReadingAnchor.ResolvedPlace(
                offset: mapped,
                fraction: Double(mapped) / Double(total),
                strategy: .exactRevision
            )
        case .spot(let spot):
            let saved: ReadingPlace?
            if BookPage.opens(item.mime) { saved = await places?.here(item.id) }
            else { saved = await places?.place(of: item.id) }
            if let saved {
                if case .book(let chapterPath, let progress) = spot,
                   saved.anchor == nil,
                   let range = Self.sectionUTF16Range(of: chapterPath, in: document) {
                    let clampedProgress = min(max(progress, 0), 1)
                    let offset = range.lowerBound + Int((clampedProgress * Double(range.count)).rounded())
                    let clamped = min(max(offset, 0), total)
                    return ReadingAnchor.ResolvedPlace(
                        offset: clamped,
                        fraction: Double(clamped) / Double(total),
                        strategy: .fallback
                    )
                }
                if saved.anchor == nil, let places {
                    Task { _ = try? await places.migrate(item.id, text: plain) }
                }
                return saved.resolve(in: plain)
            }
            return ReadingPlace(spot: spot, at: .distantPast).resolve(in: plain)
        }
    }

    /// UTF-16 range of the section matching `source` inside `document.plainText`.
    static func sectionUTF16Range(of source: String, in document: ReadableDocument) -> Range<Int>? {
        var cursor = 0
        for section in document.sections {
            let sectionText = section.blocks.map(\.text).joined(separator: "\n")
            let length = sectionText.utf16.count
            if section.source == source {
                return cursor..<(cursor + length)
            }
            if !section.blocks.isEmpty {
                cursor += length + 1
            }
        }
        return nil
    }
}
