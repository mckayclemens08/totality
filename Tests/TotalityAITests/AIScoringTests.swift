import Foundation
import Testing
@testable import TotalityAI

@Suite("Scoring the two models")
struct AIScoringTests {
    @Test func aHundredDifferentQuestionsWithStepsAskHas() {
        #expect(AIScoring.questions.count == 100)
        #expect(Set(AIScoring.questions.map(\.text)).count == 100)
        #expect(AIScoring.questions.allSatisfy { $0.tools.allSatisfy(AIPlanner.tools.contains) })
    }

    @Test func oursIsTheDefaultAndTheSwitchIsKept() throws {
        let defaults = try #require(UserDefaults(suiteName: "engine-\(UUID().uuidString)"))
        #expect(AIEngineChoice.chosen(defaults) == .ours)
        AIEngineChoice.apple.choose(defaults)
        #expect(AIEngineChoice.chosen(defaults) == .apple)
    }

    @Test func onlyTheRightStepsScoreAndOnlyTheNumbersAreKept() async throws {
        let right = try await AIScoring.score(plan: { _, user in
            let question = AIScoring.questions.first { user.hasSuffix("Request: \($0.text)") }
            let steps = (question?.tools ?? []).map { "{\"tool\":\"\($0)\",\"args\":[]}" }.joined(separator: ",")
            return "Here you go:\n```json\n[\(steps)]\n```"
        })
        // A request holding a password is screened before either model sees it, so none of these may.
        #expect(right == 100)
        let silent = try await AIScoring.score(plan: { _, _ in "[]" })
        #expect(silent == AIScoring.questions.count { $0.tools.isEmpty })
        #expect(try await AIScoring.score(plan: { _, _ in throw AppleModelMissing() }) == 0)

        let defaults = try #require(UserDefaults(suiteName: "scores-\(UUID().uuidString)"))
        AIScores(ours: right, apple: nil).save(defaults)
        #expect(AIScores.saved(defaults) == AIScores(ours: 100, apple: nil))
    }
}
