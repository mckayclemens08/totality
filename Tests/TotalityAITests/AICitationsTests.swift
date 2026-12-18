import Foundation
import Testing
import TotalityCore
@testable import TotalityAI

struct AICitationsTests {
    let sources = [
        AskSource(id: "doc1", title: "Launch checklist", detail: "Studio North · Doc", text: """
        # Design handoff

        Check the final layout on a phone.

        Export mobile proofs at 2× before launch. Save each screen separately.

        Add the exports to the review folder.
        """),
        AskSource(id: "doc2", title: "Copy review", detail: "Studio North · Doc", text: """
        - Get Mia's approval on the headline before launch.
        - Fix the typo in the footer.
        """),
    ]

    @Test func passagesKeepTheirHeadingAndSplitBullets() {
        let passages = AICitations.passages(sources)
        #expect(passages.count == 5)
        #expect(passages[1].heading == "Design handoff")
        #expect(passages[1].paragraph == 1)
        #expect(passages[3].text == "Get Mia's approval on the headline before launch.")
        #expect(passages[3].source == 1)
    }

    @Test func rankingFindsPassagesThatShareWords() {
        let best = AICitations.rank("When do the mobile proofs get exported?", in: AICitations.passages(sources))
        #expect(best.first?.text.hasPrefix("Export mobile proofs") == true)
        #expect(AICitations.rank("the and of", in: AICitations.passages(sources)).isEmpty)
    }

    @Test func onlyLinesBackedByTheirPassageAreKept() {
        let passages = AICitations.passages(sources)
        let best = [passages[1], passages[3]]
        let output = """
        - Export the mobile proofs at twice their display size. [1]
        - Get Mia’s approval on the headline. [2]
        - Order pizza for the team. [1]
        - No citation here.
        - Out of range. [9]
        """
        let lines = AICitations.lines(from: output, passages: best)
        #expect(lines.map(\.text) == ["Export the mobile proofs at twice their display size.", "Get Mia’s approval on the headline."])
        #expect(lines.map(\.passage.source) == [0, 1])
        #expect(CitedAnswer(lines: lines).citedSources == [0, 1])
    }

    @Test func theFallbackQuotesEachPassage() {
        let passages = AICitations.passages(sources)
        let lines = AICitations.extract([passages[1]])
        #expect(lines.first?.text == "Export mobile proofs at 2× before launch.")
        #expect(lines.first?.passage == passages[1])
    }
}

@Suite struct AICitationsReviewFixTests {
    @Test func aHeadingWithItsParagraphRightUnderneathKeepsBoth() {
        let passages = AICitations.passages([AskSource(id: "a", title: "Wiki", detail: "", text: "# Launch\nShip on Friday.")])
        #expect(passages.map(\.text) == ["Ship on Friday."])
        #expect(passages.first?.heading == "Launch")
    }

    @Test func formsOfAWordEndingInEMeet() {
        #expect(AICitations.stem("scheduled") == AICitations.stem("schedule"))
        #expect(AICitations.stem("updates") == AICitations.stem("update"))
        #expect(AICitations.stem("changed") == AICitations.stem("change"))
    }

    @Test func quotesDontStopAtADecimalPoint() {
        let passage = AskPassage(source: 0, paragraph: 0, heading: nil, text: "Ship version 2.5 on Friday. Then rest.")
        #expect(AICitations.extract([passage]).first?.text == "Ship version 2.5 on Friday.")
    }

    @Test func partsAreOnePassageEach() {
        let source = AskSource(id: "c", title: "#general", detail: "", text: "", parts: ["@mia: Plan A\n\nPlan B is cancelled", "@ana: ok"])
        #expect(AICitations.passages([source]).count == 2)
    }
}
