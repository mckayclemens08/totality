import Foundation
import PDFKit

/// The current Listen sentence, with the word being spoken, for the home square.
public struct ListenLine: Equatable, Sendable {
    public let text: String
    /// The word Listen has reached, in `text`'s UTF-16 units.
    public let word: Range<Int>?
}

/// What the Reader's home square shows (issue 127): what's being read or heard now, where the person
/// is in it, the sentence Listen is saying, and two more recent items.
extension ReaderModel {
    static let homeMore = 2
    static let homeList = 5

    /// The front item is what Listen is playing.
    public var homeIsListening: Bool {
        guard let front = frontOfShelf, let current = listen.current else { return false }
        return current.id == front.id
    }

    /// Listen can start from the tile only on an item in the library. A Drive file opens first.
    public var homeCanListen: Bool {
        if homeIsListening { return true }
        guard case .item? = frontOfShelf else { return false }
        return true
    }

    /// Whether the tile offers Listen at all: anything but a folder. A Drive file opens, then plays.
    public var homeOffersListen: Bool {
        homeCanListen || frontOfShelf.map { !$0.isFolder } == true
    }

    /// The most recent after the front one: two under Listen's sentence, or a short list filling the
    /// square when nothing is playing, so the tile isn't left empty.
    public var homeMore: [ShelfEntry] {
        let front = frontOfShelf?.id
        let count = homeIsListening ? Self.homeMore : Self.homeList
        return Array(shelf.filter { $0.id != front }.prefix(count))
    }

    /// The sentence Listen is saying, as Read along marks it.
    public var homeListenLine: ListenLine? {
        guard homeIsListening, let track = listen.current, track.script.sentences.indices.contains(listen.sentence) else { return nil }
        let text = track.script.sentences[listen.sentence].text
        return ListenLine(text: text, word: Self.word(in: text, at: listen.spoken))
    }

    /// The word around `spoken`, counted in UTF-16 units.
    static func word(in text: String, at spoken: Int) -> Range<Int>? {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return nil }
        let space = UInt16(UInt8(ascii: " "))
        var start = min(max(spoken, 0), units.count - 1)
        while start > 0, units[start] == space { start -= 1 }
        var end = start
        while start > 0, units[start - 1] != space { start -= 1 }
        while end + 1 < units.count, units[end + 1] != space { end += 1 }
        return start..<(end + 1)
    }

    /// Where a place is, in words. Nil when there's nothing worth saying.
    public static func whereYouAre(_ place: ReadingPlace?) -> String? {
        switch place?.spot {
        case .pdf(let page)?: "Page \(page + 1)"
        case .book(_, let progress)?: progress > 0 ? "\(percent(progress)) through the chapter" : nil
        case .doc(let scroll, _)?: scroll > 0 ? "\(percent(scroll)) of the way down" : nil
        case nil: nil
        }
    }

    private static func percent(_ value: Double) -> String {
        "\(Int((min(max(value, 0), 1) * 100).rounded()))%"
    }

    /// Looks up where the person is in the front item. The tile calls it as the front changes.
    public func loadHomePlace() async {
        #if DEBUG
        if isHomeSample { return }
        #endif
        guard let entry = frontOfShelf, let item = entry.coverItem, let places else {
            if showingSavedCopy, homePlaceID == frontOfShelf?.id { return }
            homePlace = nil
            homePlaceID = nil
            homeReadingFraction = nil
            return
        }
        let place: ReadingPlace?
        if item.mime == "application/pdf" || BookPage.opens(item.mime) { place = await places.here(item.id) }
        else { place = await places.place(of: item.id) }
        guard !Task.isCancelled, frontOfShelf?.coverItem == item else { return }
        if place == nil, showingSavedCopy, homePlaceID == item.id { return }
        // Publish the page and progress together, after any local PDF read finishes.
        var detail = Self.whereYouAre(place)
        var progress: Double?
        switch place?.spot {
        case .book(_, let fraction)?, .doc(let fraction, _)?:
            progress = min(max(fraction, 0), 1)
        case .pdf(let page)?:
            guard item.mime == "application/pdf" else { break }
            let file: ReaderFile?
            switch entry {
            case .item: file = try? await vault.file(of: item.id)
            case .drive: file = await drive?.keptCopy(forShelf: item.id)
            }
            if let file {
                let pageCount = await Task.detached(priority: .utility) {
                    LargePDF(file)?.pageCount ?? 0
                }.value
                if pageCount > 0 {
                    let clamped = min(max(page + 1, 1), pageCount)
                    detail = "Page \(clamped) of \(pageCount)"
                    progress = Double(clamped) / Double(pageCount)
                }
            }
        case nil: break
        }
        guard !Task.isCancelled, frontOfShelf?.coverItem == item else { return }
        homePlaceID = item.id
        homePlace = detail
        homeReadingFraction = progress
    }

    /// Play on the tile: carries on, or starts Listen on the front item.
    public func playFromHome() async {
        if homeIsListening {
            if listen.isPaused { listen.togglePause() }
            return
        }
        guard case .item(let item)? = frontOfShelf else { return }
        await startListening(to: item.id)
    }
}

struct LibraryImportOutcome: Identifiable {
    let id: Int
    /// Kept so a failed file can be tried again.
    let url: URL
    let name: String
    let failure: String?
}

struct LibraryImportStep: Equatable, Sendable {
    let index: Int
    let total: Int
    let file: ImportProgress
}

extension ReaderModel {
    /// Reports every file to the folder that initiated the batch, keeping outcomes out of global alerts, and the
    /// whole batch to the progress box. `retried` hears of one that the box tried again.
    func importLibraryFiles(
        _ urls: [URL], into folder: UUID?,
        progress: @escaping @MainActor @Sendable (LibraryImportStep) -> Void,
        retried: @escaping @MainActor (LibraryImportOutcome) -> Void = { _ in },
        completed: @MainActor (LibraryImportOutcome) -> Void
    ) async {
        // One already on its way isn't started a second time, from the page or from the box.
        let urls = urls.filter { importingFiles.insert($0).inserted }
        defer { importingFiles.subtract(urls) }
        guard let first = urls.first else { return }
        let box = ImportBox(jobs: jobs, names: first.lastPathComponent, count: urls.count)
        var failed: [URL] = []
        for (index, url) in urls.enumerated() {
            await box.waitWhilePaused()
            if box.isStopped { break }
            let name = url.lastPathComponent
            let report: @Sendable (Double) -> LibraryImportStep = { fraction in
                LibraryImportStep(index: index, total: urls.count, file: ImportProgress(name: name, fraction: fraction))
            }
            progress(report(0))
            let failure: String?
            do {
                try await importLibraryFile(url, name: name, into: folder) { fraction in
                    Task { @MainActor in
                        progress(report(fraction))
                        box.share(fraction)
                    }
                }
                failure = nil
            } catch let error as ReaderError {
                failure = error.message
            } catch {
                failure = "The file couldn't be read."
            }
            if failure != nil { failed.append(url) }
            box.went(failure == nil)
            completed(LibraryImportOutcome(id: index, url: url, name: name, failure: failure))
        }
        let again = failed
        box.settle { [weak self] in
            Task { [weak self] in
                await self?.importLibraryFiles(again, into: folder, progress: { _ in }, retried: retried) { retried($0) }
            }
        }
        await load()
        if isSearching { await search() }
    }

    private func importLibraryFile(
        _ url: URL, name: String, into folder: UUID?, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= ReaderVault.maxFileBytes else { throw ReaderError.tooLarge }
        if let storageLeft, let left = await storageLeft(), size > left { throw ReaderError.storageFull }
        let item = try await vault.importFile(at: url, filename: name, folder: folder, progress: progress)
        if item.isArticle || item.mime == "application/pdf",
           let file = try? await vault.file(of: item.id),
           let title = await Self.embeddedTitle(in: file, item: item), title != item.title {
            // The file is already saved if the optional metadata update is interrupted.
            try? await vault.rename(item.id, to: title)
        }
    }

    private nonisolated static func embeddedTitle(in file: ReaderFile, item: ReaderItem) async -> String? {
        let title: String?
        if item.isArticle {
            guard let head = try? file.read(0..<min(file.count, 256 * 1024)) else { return nil }
            let article = HTMLText.read(head)
            title = article.title ?? article.document.sections.first?.blocks.first(where: \.isHeading)?.text
        } else {
            // Opening PDFKit metadata needs the whole PDF. Larger PDFs still use the range-based
            // renderer for covers, and keep the name supplied at import.
            guard file.count <= 8 * 1024 * 1024, let pdf = PDFSource.open(file)?.document, !pdf.isLocked else { return nil }
            title = pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        }
        let clean = title?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return clean.flatMap { $0.isEmpty ? nil : String($0.prefix(SafeXML.maxTitleLength)) }
    }
}
