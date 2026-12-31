import Foundation
import Testing
@testable import TotalityReader

@Suite("Reader find, undo and retry")
@MainActor
struct ReaderFindTests {
    private func model(_ vault: ReaderVault) -> ReaderModel {
        ReaderModel(vault: vault, listen: ListenController(engine: FakeSpeechEngine()))
    }

    @Test("A folder's search covers only what's under it, folders by name too")
    func scoped() async throws {
        let vault = try newVault()
        let trip = try await vault.createFolder(title: "Uintas")
        let maps = try await vault.createFolder(title: "Uinta maps", in: trip.id)
        let inside = try await vault.createNote(title: "Uinta packing", folder: maps.id)
        let outside = try await vault.createNote(title: "Uinta budget")
        let model = model(vault)
        await model.load()
        model.query = "Uinta"
        await model.search()

        let everywhere = ReaderFind(library: model.library, scope: nil)
        #expect(Set(everywhere.hits(model.hits).map(\.id)).isSuperset(of: [inside.id, outside.id]))
        let scoped = ReaderFind(library: model.library, scope: trip.id)
        let found = scoped.hits(model.hits).map(\.id)
        #expect(found.contains(inside.id))
        #expect(!found.contains(outside.id))
        #expect(scoped.folders("Uinta").map(\.id) == [maps.id])
    }

    @Test("A deleted item leaves the search, and Undo brings it back")
    func deleteAndUndo() async throws {
        let vault = try newVault()
        let note = try await vault.createNote(title: "Lochan walk")
        let model = model(vault)
        await model.load()
        await model.delete(note)
        #expect(model.recentlyDeleted?.id == note.id)
        model.query = "Lochan"
        await model.search()
        #expect(model.hits.isEmpty)
        await model.restore(note)
        await model.search()
        #expect(model.hits.map(\.id) == [note.id])
    }

    @Test("Recent searches are newest first, each once, five at most")
    func recent() {
        var recent: [String] = []
        for words in ["a", "b", "c", "d", "e", "f", " B ", "  "] {
            recent = ReaderFind.remembering(words, in: recent)
        }
        #expect(recent == ["B", "f", "e", "d", "c"])
    }

    @Test("A failed import can be tried again with the same file")
    func retry() async throws {
        let model = model(try newVault())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).md")
        defer { try? FileManager.default.removeItem(at: file) }
        var outcomes: [LibraryImportOutcome] = []
        await model.importLibraryFiles([file], into: nil) { _ in } completed: { outcomes.append($0) }
        #expect(outcomes.first?.failure != nil)
        try Data("# Back".utf8).write(to: file)
        await model.importLibraryFiles([outcomes[0].url], into: nil) { _ in } completed: { outcomes.append($0) }
        #expect(outcomes.last?.failure == nil)
    }
}
