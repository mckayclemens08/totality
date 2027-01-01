import Foundation
import Testing
@testable import TotalityReader

@Suite("Reader selection, two versions, adding files and reading ahead")
@MainActor
struct ReaderLibraryRestTests {
    private func model(_ vault: ReaderVault) -> ReaderModel {
        ReaderModel(vault: vault, listen: ListenController(engine: FakeSpeechEngine()))
    }

    @Test("Deleting what's selected takes only that, and one Undo brings it all back")
    func deleteSelection() async throws {
        let vault = try newVault()
        let first = try await vault.createNote(title: "One")
        let second = try await vault.createNote(title: "Two")
        let kept = try await vault.createNote(title: "Three")
        let model = model(vault)
        await model.load()
        await model.delete([first, second])
        #expect(model.items.map(\.id) == [kept.id])
        let shown = try #require(model.recentlyDeleted)
        #expect(Set(model.deletedBatch(with: shown).map(\.id)) == [first.id, second.id])
        await model.undoDelete(shown)
        #expect(Set(model.items.map(\.id)) == [first.id, second.id, kept.id])
        #expect(model.recentlyDeleted == nil)
    }

    @Test("A later single delete undoes only itself")
    func singleAfterBatch() async throws {
        let vault = try newVault()
        let first = try await vault.createNote(title: "One")
        let second = try await vault.createNote(title: "Two")
        let third = try await vault.createNote(title: "Three")
        let model = model(vault)
        await model.load()
        await model.delete([first, second])
        await model.delete(third)
        await model.undoDelete(third)
        #expect(model.items.map(\.id) == [third.id])
    }

    @Test("The last three reads are unsealed ahead, and a change since is never served stale")
    func readAhead() async throws {
        let vault = try newVault()
        var ids: [UUID] = []
        for name in ["a", "b", "c", "d"] {
            ids.append(try await vault.createNote(title: name, body: name).id)
        }
        for (index, id) in ids.enumerated() {
            try await vault.markOpened(id, at: Date(timeIntervalSince1970: Double(1_000 + index)))
        }
        let model = model(vault)
        await model.load()
        #expect(model.lastReads == [ids[3], ids[2], ids[1]])
        await vault.prewarm(model.lastReads)
        #expect(await vault.warmIDs == Set(model.lastReads))
        _ = try await vault.saveNote(ids[3], title: "d", body: "changed", mime: MarkdownText.mime)
        #expect(try await vault.body(of: ids[3]) == Data("changed".utf8))
        await vault.close()
        #expect(await vault.warmIDs.isEmpty)
    }

    @Test("Two versions names each side by where it was edited")
    func versionNames() {
        let here = ReaderConflict(original: UUID(), copyIsOfflineEdit: true, offlineDevice: ReaderConflict.thisDevice,
                                  copyEditedAt: Date(), originalEditedAt: Date())
        let away = ReaderConflict(original: UUID(), copyIsOfflineEdit: true, offlineDevice: UUID(),
                                  copyEditedAt: Date(), originalEditedAt: Date())
        #expect(ConflictReviewSheet.names(here).offline == "This iPhone")
        #expect(ConflictReviewSheet.names(away).offline == "Other device")
        #expect(ConflictReviewSheet.summary(title: "scan.pdf", conflict: here) == "scan.pdf changed on this iPhone and on another.")
    }

    @Test("Adding files shows how many there are and how far it has got")
    func importProgress() {
        let url = URL(fileURLWithPath: "/a")
        let done = [LibraryImportOutcome(id: 0, url: url, name: "a", failure: nil),
                    LibraryImportOutcome(id: 1, url: url, name: "b", failure: "The file is damaged")]
        let step = LibraryImportStep(index: 2, total: 4, file: ImportProgress(name: "c", fraction: 0.5))
        #expect(ImportPage.total(outcomes: done, step: step, isRunning: true) == 4)
        #expect(ImportPage.fraction(outcomes: done, step: step, isRunning: true) == 0.625)
        #expect(ImportPage.total(outcomes: done, step: nil, isRunning: false) == 2)
        #expect(ImportPage.fraction(outcomes: done, step: nil, isRunning: false) == 0.5)
    }

    @Test("Listen is offered for words, not for folders, pictures or sound")
    func listenable() {
        func item(_ kind: ReaderItem.Kind, _ mime: String?) -> ReaderItem {
            ReaderItem(id: UUID(), kind: kind, title: "t", mime: mime, byteCount: 0, createdAt: Date(), updatedAt: Date(), listenPosition: 0)
        }
        #expect(item(.note, nil).canListen)
        #expect(item(.file, "application/pdf").canListen)
        #expect(!item(.file, "image/png").canListen)
        #expect(!item(.file, "audio/mpeg").canListen)
        #expect(!item(.folder, nil).canListen)
    }
}
