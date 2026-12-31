import Testing
import TotalityCore
@testable import TotalityReader

@MainActor
@Suite("Rights read fresh before sharing")
struct ShareRightsTests {
    @Test("No way to ask, or no answer, is never a yes")
    func noAnswer() async {
        #expect(await RightsCheck.ask(nil, atLeast: 50) == .cantSay)
        #expect(await RightsCheck.ask({ nil }, atLeast: 0) == .cantSay)
        #expect(RightsCheck.cantSay.refusal == "Can’t check right now. Try again.")
    }

    @Test("A fresh level decides")
    func level() async {
        #expect(await RightsCheck.ask({ 75 }, atLeast: 75) == .yes)
        #expect(await RightsCheck.ask({ 50 }, atLeast: 75) == .no)
        #expect(RightsCheck.yes.refusal == nil)
    }

    @Test("A doc goes to a group only as its owner's words, read from the room, and not at all with no room")
    func words() async {
        #expect(await SharedDocsModel.debugSample().freshOwnText("!sample-plan") == nil)
    }
}
