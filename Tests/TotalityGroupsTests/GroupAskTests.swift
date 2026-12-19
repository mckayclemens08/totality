import Testing
import TotalityCore
@testable import TotalityGroups

struct GroupAskTests {
    private let guide = AskSourceOption(kind: .doc(room: "!guide"), title: "Brand guide", detail: "Studio North")
    private let copy = AskSourceOption(kind: .doc(room: "!copy"), title: "Copy review", detail: "Studio North")

    @Test func chatIsDefaultAndJustOnceClearsBeforeFollowUp() {
        var selection = AskSelection(picked: [guide])
        let first = selection.take()
        #expect(first == [guide])
        #expect(selection.picked == [guide])
        selection.once = true
        let next = selection.take()
        #expect(next == [guide])
        #expect(selection.picked.isEmpty)
    }

    @Test func missingSourcesRequireAnExplicitNewChoice() throws {
        let source = AskSource(id: copy.id, title: copy.title, detail: copy.detail, text: "Ready for review")
        try UnavailableAskSources.check([copy], opened: [source])
        #expect(throws: UnavailableAskSources(remaining: [copy])) {
            try UnavailableAskSources.check([guide, copy], opened: [source])
        }
        #expect(throws: UnavailableAskSources(remaining: [])) {
            try UnavailableAskSources.check([guide], opened: [])
        }
    }
}
