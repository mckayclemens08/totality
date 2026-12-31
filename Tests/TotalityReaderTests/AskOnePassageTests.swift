import Foundation
import Testing
@testable import TotalityReader

@MainActor
struct AskOnePassageTests {
    private func note() async throws -> (ReaderModel, ReaderItem) {
        let model = ReaderModel(vault: try newVault(), listen: ListenController(engine: FakeSpeechEngine()))
        await model.load()
        let item = try #require(await model.newNote())
        #expect(await model.saveNote(item.id, title: "Ridge", body: "The whole plan, start to finish."))
        return (model, try #require(model.items.first { $0.id == item.id }))
    }

    @Test func pickedWordsAreReadOnceByTheirOwnAsk() async throws {
        let (model, item) = try await note()
        let id = model.keepPassage("the north ridge", of: item)
        let other = model.keepPassage("the south col", of: item)
        #expect(ReaderModel.isPassage(id) && id != other)
        #expect(UUID(uuidString: id) == nil, "a passage is never looked up as a whole file")

        let taken = model.takePassage(id)
        #expect(taken?.item == item.id)
        #expect(taken?.text.hasSuffix("the north ridge") == true)
        #expect(taken?.text.contains("south") == false)
        #expect(model.takePassage(id) == nil)
        #expect(!ReaderModel.isPassage(item.id.uuidString))
    }

    @Test func aLaterQuestionAboutTheFileDoesNotSeeThePassage() async throws {
        let (model, item) = try await note()
        let before = try await model.askExcerpt(of: item)
        _ = model.keepPassage("only these picked words", of: item)
        let after = try await model.askExcerpt(of: item)
        #expect(after == before)
    }
}
